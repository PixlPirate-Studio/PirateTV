// Prerolls: short clips (a fun intro, a theater-style "feature presentation") that can play
// before movies. Upload them on the web page or paste a link (YouTube and most video sites work).
// They live in /config/prerolls. Anything that isn't already an MP4 the Apple TV can play is
// converted once, when it's added.
import fs from 'node:fs';
import path from 'node:path';
import { execFile, spawn } from 'node:child_process';
import { pipeline } from 'node:stream/promises';
import { DIRS, getSettings } from './store.js';

const DIR = path.join(DIRS.config, 'prerolls');
fs.mkdirSync(DIR, { recursive: true });
const busy = new Map(); // file name -> what's happening ("Downloading…", "Converting…", or an error)
let last = '';

// Which genres and what time of year each preroll is for. Empty = any.
// { "Spooky Intro.mp4": { genres: ["Horror"], from: "10-01", to: "10-31" } }
const RULES_FILE = path.join(DIR, 'rules.json');
let rules = {};
try { rules = JSON.parse(fs.readFileSync(RULES_FILE, 'utf8')); } catch {}
const saveRules = () => fs.writeFileSync(RULES_FILE, JSON.stringify(rules, null, 2));
const MMDD = /^(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/;

export function setRules(name, { genres = [], from = '', to = '' } = {}) {
  if (!filePath(name)) throw new Error('Preroll not found');
  const g = (Array.isArray(genres) ? genres : String(genres).split(',')).map((x) => String(x).trim()).filter(Boolean);
  if ((from || to) && !(MMDD.test(from) && MMDD.test(to))) throw new Error('Dates need to look like 12-01 (month-day)');
  if (!g.length && !from) delete rules[name];
  else rules[name] = { genres: g, from: from || '', to: to || '' };
  saveRules();
  return rules[name] || {};
}

// Is today inside a month-day window? Windows can wrap the new year (12-20 to 01-05).
function inWindow(from, to, now = new Date()) {
  if (!from || !to) return true;
  const today = `${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;
  return from <= to ? today >= from && today <= to : today >= from || today <= to;
}

const PLAYABLE = /\.(mp4|m4v|mov)$/i;
const cleanName = (s) => String(s || 'preroll').replace(/\.[^.]+$/, '').replace(/[^\w .-]+/g, '').trim().slice(0, 80) || 'preroll';
function freeName(base, ext) {
  let n = `${base}${ext}`, i = 2;
  while (fs.existsSync(path.join(DIR, n)) || busy.has(n)) n = `${base} ${i++}${ext}`;
  return n;
}

export function list() {
  const files = fs.readdirSync(DIR).filter((f) => PLAYABLE.test(f) && !f.includes('.part'));
  const out = files.map((f) => {
    const st = fs.statSync(path.join(DIR, f));
    return { name: f, size: st.size, added: st.mtimeMs, status: busy.get(f) || 'ready', rules: rules[f] || null };
  });
  for (const [name, status] of busy) if (!files.includes(name)) out.push({ name, size: 0, added: Date.now(), status });
  return out.sort((a, b) => b.added - a.added);
}

// Makes sure a file is an MP4 with H.264 or HEVC video and AAC sound, converting it if not.
function probe(file) {
  return new Promise((resolve) => {
    execFile('ffprobe', ['-v', 'error', '-show_entries', 'stream=codec_type,codec_name', '-of', 'json', file], (err, out) => {
      try { resolve(JSON.parse(out).streams || []); } catch { resolve([]); }
    });
  });
}
async function makePlayable(src, finalName) {
  const streams = await probe(src);
  const v = streams.find((s) => s.codec_type === 'video')?.codec_name;
  const a = streams.find((s) => s.codec_type === 'audio')?.codec_name;
  if (!v) throw new Error("That file doesn't have any video in it.");
  const vOk = ['h264', 'hevc'].includes(v), aOk = !a || ['aac', 'ac3', 'eac3'].includes(a);
  const out = path.join(DIR, finalName);
  const tmp = out + '.part.mp4';
  const args = ['-y', '-v', 'error', '-i', src, '-map', '0:v:0', '-map', '0:a:0?',
    ...(vOk ? ['-c:v', 'copy'] : ['-c:v', 'libx264', '-preset', 'veryfast', '-crf', '20', '-pix_fmt', 'yuv420p']),
    ...(v === 'hevc' ? ['-tag:v', 'hvc1'] : []),
    ...(aOk ? ['-c:a', 'copy'] : ['-c:a', 'aac', '-b:a', '192k']),
    '-movflags', '+faststart', tmp];
  await new Promise((resolve, reject) => {
    const p = spawn('ffmpeg', args);
    let err = '';
    p.stderr.on('data', (d) => { err += d; });
    p.on('close', (code) => (code === 0 ? resolve() : reject(new Error('Could not convert it: ' + err.trim().split('\n').pop()))));
  });
  fs.renameSync(tmp, out);
}

async function finish(src, name, removeSrc) {
  busy.set(name, 'Converting…');
  try {
    await makePlayable(src, name);
    busy.delete(name);
  } catch (e) {
    busy.set(name, 'Failed: ' + e.message);
    setTimeout(() => busy.delete(name), 10 * 60e3);
  } finally {
    if (removeSrc) fs.rmSync(src, { force: true });
  }
}

// Upload: the web page sends the file straight in the request body.
export async function upload(req, original) {
  const ext = path.extname(String(original || '')) || '.mp4';
  const name = freeName(cleanName(original), '.mp4');
  const tmp = path.join(DIR, `${name}.part-up${ext}`);
  busy.set(name, 'Uploading…');
  try {
    await pipeline(req, fs.createWriteStream(tmp));
  } catch (e) {
    busy.delete(name);
    fs.rmSync(tmp, { force: true });
    throw new Error('The upload stopped partway: ' + e.message);
  }
  finish(tmp, name, true); // converting carries on in the background
  return { name };
}

// From a link: yt-dlp handles YouTube and most video sites; plain .mp4 links work too.
export function fromLink(url, title) {
  if (!/^https?:\/\//i.test(String(url || ''))) throw new Error('Paste a full link starting with http');
  const name = freeName(cleanName(title || 'Preroll'), '.mp4');
  const tmpBase = path.join(DIR, `${name}.part-dl`);
  busy.set(name, 'Downloading…');
  const args = ['--no-warnings', '--no-playlist', '--no-progress', '--js-runtimes', `node:${process.execPath}`,
    '-f', 'bv*[height<=1080][vcodec^=avc1]+ba[ext=m4a]/b[ext=mp4]/bv*[height<=1080]+ba/b',
    '--merge-output-format', 'mp4', '-o', `${tmpBase}.%(ext)s`, url];
  execFile('yt-dlp', args, { timeout: 10 * 60e3, maxBuffer: 8 * 1024 * 1024 }, (err, _o, stderr) => {
    const made = fs.readdirSync(DIR).find((f) => f.startsWith(`${name}.part-dl.`) && !f.endsWith('.part'));
    if (err || !made) {
      for (const f of fs.readdirSync(DIR)) if (f.startsWith(`${name}.part-dl.`)) fs.rmSync(path.join(DIR, f), { force: true });
      const why = String(stderr || err?.message || 'unknown problem').trim().split('\n').pop().replace(/^ERROR:\s*/, '');
      busy.set(name, 'Failed: ' + why.slice(0, 160));
      setTimeout(() => busy.delete(name), 10 * 60e3);
      return;
    }
    finish(path.join(DIR, made), name, true);
  });
  return { name };
}

export function rename(name, to) {
  const from = filePath(name);
  if (!from) throw new Error('Preroll not found');
  const next = freeName(cleanName(to), path.extname(name));
  fs.renameSync(from, path.join(DIR, next));
  if (rules[name]) { rules[next] = rules[name]; delete rules[name]; saveRules(); }
  return { name: next };
}

export function remove(name) {
  const p = filePath(name);
  if (p) fs.rmSync(p, { force: true });
  busy.delete(name);
  if (rules[name]) { delete rules[name]; saveRules(); }
}

export function filePath(name) {
  const n = path.basename(String(name || ''));
  if (!PLAYABLE.test(n) || n.includes('.part')) return null;
  const p = path.join(DIR, n);
  return fs.existsSync(p) ? p : null;
}

// Picks a preroll for something about to play, or nothing.
// mode: off | movies (Jellyfin and add-on movies) | everything (movies and episodes; never live TV or music)
export function pick(type, genres = []) {
  const mode = getSettings().prerolls?.mode || 'off';
  if (mode === 'off') return null;
  if (mode === 'movies' && type !== 'movie') return null;
  if (mode === 'everything' && !['movie', 'episode'].includes(type)) return null;
  const ready = list().filter((p) => p.status === 'ready');
  if (!ready.length) return null;
  // Prerolls made for this genre or this time of year win; otherwise any preroll without rules.
  const want = new Set(genres.map((g) => g.toLowerCase()));
  const fits = (p) => {
    const r = p.rules;
    if (!r) return false;
    const genreOk = !r.genres?.length || r.genres.some((g) => want.has(g.toLowerCase()));
    return genreOk && inWindow(r.from, r.to);
  };
  const special = ready.filter(fits);
  const pool = special.length ? special : ready.filter((p) => !p.rules);
  if (!pool.length) return null;
  // Shuffle without playing the same one twice in a row.
  const choices = pool.length > 1 ? pool.filter((p) => p.name !== last) : pool;
  const p = choices[Math.floor(Math.random() * choices.length)];
  last = p.name;
  return { url: `/api/prerolls/file/${encodeURIComponent(p.name)}`, name: p.name.replace(/\.[^.]+$/, '') };
}

// Leftovers from an upload or download that was cut off when the server stopped.
for (const f of fs.readdirSync(DIR)) if (f.includes('.part')) fs.rmSync(path.join(DIR, f), { force: true });
