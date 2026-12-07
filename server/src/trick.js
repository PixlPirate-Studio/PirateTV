// Scrubbing thumbnails. Apple's player shows a little picture above the progress bar while you
// fast-forward or rewind, but only if the video comes with a special "I-frame" playlist: a tiny
// video with one still picture every few seconds.
//
// PirateTV builds that from the thumbnails Jellyfin already makes (Dashboard › Scheduled Tasks ›
// "Generate Trickplay Images"). If a title doesn't have them yet, PirateTV makes its own pictures
// in the background, so they're there next time you watch it.
import fs from 'node:fs';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { DIRS } from './store.js';
import * as jelly from './jellyfin.js';

const DIR = path.join(DIRS.cache, 'trick');
fs.mkdirSync(DIR, { recursive: true });
const jobs = new Map(); // item id -> Promise
let ownJobs = 0;        // pictures PirateTV is making itself (one at a time; they read the whole video)
const failed = new Set();

const folder = (id) => path.join(DIR, id.replace(/[^\w-]/g, ''));
const ready = (id) => fs.existsSync(path.join(folder(id), 'iframes.m3u8'));

function run(args, opts = {}) {
  return new Promise((resolve, reject) => {
    const p = spawn('ffmpeg', ['-hide_banner', '-v', 'error', '-y', ...args], { cwd: opts.cwd });
    let err = '';
    p.stderr.on('data', (d) => { err += d; });
    p.on('close', (code) => (code === 0 ? resolve() : reject(new Error(err.trim().split('\n').pop() || `ffmpeg ${code}`))));
  });
}

// ffmpeg writes a one-picture-per-piece video; marking the playlist "I-frames only" turns it
// into the scrubbing track Apple's player looks for.
async function encode(inputArgs, filter, frames, interval, dir) {
  const tmp = path.join(dir, 'work');
  fs.mkdirSync(tmp, { recursive: true });
  await run([...inputArgs, '-vf', `${filter},scale=320:-2,format=yuv420p,setpts=N*${interval}/TB`, ...(frames ? ['-frames:v', String(frames)] : []),
    '-fps_mode', 'passthrough', '-an', '-c:v', 'libx264', '-preset', 'veryfast', '-profile:v', 'main', '-crf', '30', '-g', '1', '-keyint_min', '1', '-x264-params', 'scenecut=0',
    '-f', 'hls', '-hls_time', String(interval), '-hls_playlist_type', 'vod', '-hls_segment_type', 'fmp4', '-hls_flags', 'single_file',
    '-hls_fmp4_init_filename', 'init.mp4', 'iframes.m3u8'], { cwd: tmp });
  let text = fs.readFileSync(path.join(tmp, 'iframes.m3u8'), 'utf8');
  if (!text.includes('#EXTINF')) throw new Error('No pictures came out');
  text = text.replace('#EXT-X-PLAYLIST-TYPE:VOD', '#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-I-FRAMES-ONLY');
  fs.renameSync(path.join(tmp, 'iframes.m4s'), path.join(dir, 'iframes.m4s'));
  fs.writeFileSync(path.join(dir, 'iframes.m3u8'), text);
  const size = fs.statSync(path.join(dir, 'iframes.m4s')).size;
  const count = (text.match(/#EXTINF/g) || []).length;
  fs.writeFileSync(path.join(dir, 'info.json'), JSON.stringify({ bandwidth: Math.max(8000, Math.round((size * 8) / Math.max(1, count * interval))), width: 320, height: 180 }));
  fs.rmSync(tmp, { recursive: true, force: true });
}

// From Jellyfin's trickplay sheets (grids of small pictures).
async function fromJellyfin(id, mediaSourceId) {
  const u = await jelly.userId();
  const item = await jelly.jf(`/Users/${u}/Items/${id}?Fields=Trickplay`);
  const bySource = item.Trickplay?.[mediaSourceId] || Object.values(item.Trickplay || {})[0];
  if (!bySource) return false;
  const widths = Object.keys(bySource).map(Number).sort((a, b) => a - b);
  const w = widths.find((x) => x >= 300) || widths.at(-1);
  const t = bySource[w];
  if (!t?.ThumbnailCount) return false;
  const dir = folder(id);
  const sheets = path.join(dir, 'sheets');
  fs.mkdirSync(sheets, { recursive: true });
  const perSheet = t.TileWidth * t.TileHeight;
  const sheetCount = Math.ceil(t.ThumbnailCount / perSheet);
  const { url, auth } = jelly.connection();
  for (let i = 0; i < sheetCount; i++) {
    const r = await fetch(`${url}/Videos/${id}/Trickplay/${w}/${i}.jpg?MediaSourceId=${mediaSourceId || ''}`, { headers: { Authorization: auth } });
    if (!r.ok) throw new Error(`Jellyfin said ${r.status} for a thumbnail sheet`);
    fs.writeFileSync(path.join(sheets, `${i}.jpg`), Buffer.from(await r.arrayBuffer()));
  }
  const interval = Math.max(1, Math.round((t.Interval || 10000) / 1000));
  await encode(['-framerate', '0.001', '-start_number', '0', '-i', path.join(sheets, '%d.jpg')], `untile=${t.TileWidth}x${t.TileHeight}`, t.ThumbnailCount, interval, dir);
  fs.rmSync(sheets, { recursive: true, force: true });
  return true;
}

// Our own pictures: ffmpeg reads only the video's keyframes and keeps one every 10 seconds.
async function ourOwn(id, mediaSourceId) {
  const { url, auth } = jelly.connection();
  const src = `${url}/Videos/${id}/stream?static=true&MediaSourceId=${mediaSourceId || ''}`;
  await encode(['-headers', `Authorization: ${auth}\r\n`, '-skip_frame', 'nokey', '-i', src, '-map', '0:v:0'], 'fps=1/10', 0, 10, folder(id));
}

/** Starts making the scrubbing track for a title (if it isn't made yet). */
export function prepare(id, mediaSourceId) {
  if (!id || ready(id) || jobs.has(id) || failed.has(id)) return jobs.get(id) || Promise.resolve(ready(id));
  const job = (async () => {
    try {
      if (await fromJellyfin(id, mediaSourceId)) return true;
      if (ownJobs >= 1) return false; // one at a time; it'll be tried again next time
      ownJobs++;
      try { await ourOwn(id, mediaSourceId); return true; } finally { ownJobs--; }
    } catch (e) {
      console.warn(`Scrubbing thumbnails for ${id}: ${e.message}`);
      failed.add(id);
      setTimeout(() => failed.delete(id), 6 * 3600e3);
      fs.rmSync(path.join(folder(id), 'work'), { recursive: true, force: true });
      return false;
    } finally { jobs.delete(id); }
  })();
  jobs.set(id, job);
  return job;
}

/** The line to add to a video's main playlist, once the track is ready (waits a few seconds if it's being made). */
export async function masterLine(id, mediaSourceId, wait = 6000) {
  if (!ready(id)) {
    const job = prepare(id, mediaSourceId);
    await Promise.race([job, new Promise((r) => setTimeout(r, wait))]);
  }
  if (!ready(id)) return '';
  let info = { bandwidth: 20000, width: 320, height: 180 };
  try { info = JSON.parse(fs.readFileSync(path.join(folder(id), 'info.json'), 'utf8')); } catch {}
  return `#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=${info.bandwidth},RESOLUTION=${info.width}x${info.height},CODECS="avc1.4d401f",URI="/api/trick/${id}/iframes.m3u8"`;
}

export function file(id, name) {
  if (!['iframes.m3u8', 'iframes.m4s'].includes(name)) return null;
  const p = path.join(folder(id), name);
  if (!fs.existsSync(p)) return null;
  fs.utimesSync(folder(id), new Date(), new Date()); // recently used
  return p;
}

// Tidy up: thumbnails for things not watched in 60 days are removed.
setInterval(() => {
  try {
    for (const d of fs.readdirSync(DIR)) {
      const p = path.join(DIR, d);
      if (Date.now() - fs.statSync(p).mtimeMs > 60 * 86400e3) fs.rmSync(p, { recursive: true, force: true });
    }
  } catch {}
}, 12 * 3600e3).unref();

// Getting ahead: thumbnails are made in the background (one title at a time) for what you're
// likely to watch next — Continue Watching, Next Up and recently added — so scrubbing pictures are
// already there the first time you play them.
async function warmUp() {
  if (!jelly.configured()) return;
  try {
    const u = await jelly.userId();
    const q = 'Fields=MediaSources&EnableImages=false';
    const lists = await Promise.all([
      jelly.jf(`/Users/${u}/Items/Resume?Limit=20&MediaTypes=Video&${q}`).then((r) => r.Items || []).catch(() => []),
      jelly.jf(`/Shows/NextUp?UserId=${u}&Limit=20&${q}`).then((r) => r.Items || []).catch(() => []),
      jelly.jf(`/Users/${u}/Items?SortBy=DateCreated&SortOrder=Descending&IncludeItemTypes=Movie,Episode&Recursive=true&Limit=25&${q}`).then((r) => r.Items || []).catch(() => []),
    ]);
    const seen = new Set();
    for (const it of lists.flat()) {
      if (!it?.Id || seen.has(it.Id) || ready(it.Id)) continue;
      seen.add(it.Id);
      await prepare(it.Id, it.MediaSources?.[0]?.Id || '');
    }
  } catch (e) { console.warn('Scrubbing thumbnails (getting ahead):', e.message); }
}
setTimeout(warmUp, 2 * 60e3).unref();
setInterval(warmUp, 3 * 3600e3).unref();
