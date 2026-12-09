// The "switchboard": one provider connection per channel, shared by the TV and the DVR.
// Each tuned channel runs one ffmpeg that turns the IPTV stream into Apple-TV-friendly HLS.
import fs from 'node:fs';
import path from 'node:path';
import { spawn, execFile } from 'node:child_process';
import { DIRS, getSettings } from './store.js';
import { getChannel, sources } from './iptv.js';

const tuners = new Map(); // channelId -> tuner
const ROOT = path.join(DIRS.cache, 'live');
fs.rmSync(ROOT, { recursive: true, force: true });
fs.mkdirSync(ROOT, { recursive: true });

const VIEW_IDLE_MS = 45_000;
const PREVIEW_IDLE_MS = 15_000;
// Many IPTV providers turn away ffmpeg's default name, so streams are opened as VLC unless you set your own.
const DEFAULT_UA = 'VLC/3.0.21 LibVLC/3.0.21';

export class TunerBusyError extends Error {}

const GPU = '/dev/dri/renderD128';
export const hasGpu = () => fs.existsSync(GPU);

// How to handle a channel's video:
//  copy  = pass it through untouched (lightest; only works when it's already H.264)
//  vaapi = convert to H.264 with the AMD graphics chip
//  cpu   = convert to H.264 with the processor (fallback)
//  hevc  = HEVC passed through untouched, in the newer kind of pieces the Apple TV can play HEVC from
//          (converting HEVC to H.264 live is too slow for the processor, so those channels just spun)
// Converting also smooths out old interlaced TV pictures.
export function videoArgs(how) {
  if (how === 'vaapi') return ['-vaapi_device', GPU, '-vf', 'yadif=deint=1,format=nv12,hwupload', '-c:v', 'h264_vaapi', '-b:v', '6M', '-maxrate', '8M', '-bufsize', '12M', '-g', '50'];
  if (how === 'cpu') return ['-vf', 'yadif=deint=1', '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '21', '-g', '50'];
  if (how === 'hevc') return ['-c:v', 'copy', '-tag:v', 'hvc1'];
  return ['-c:v', 'copy'];
}

// What video each channel sends (H.264, MPEG-2, HEVC…), worked out once and remembered.
// Each channel's video format, remembered on disk so channels start fast after the server restarts.
const CODECS_FILE = path.join(DIRS.cache, 'channel-formats.json');
const codecs = new Map(Object.entries((() => { try { return JSON.parse(fs.readFileSync(CODECS_FILE, 'utf8')); } catch { return {}; } })()));
let codecsSave = null;
function rememberCodec(id, codec) {
  codecs.set(id, codec);
  saveExtra();
}
function saveExtra() {
  clearTimeout(codecsSave);
  codecsSave = setTimeout(() => {
    try { fs.writeFileSync(CODECS_FILE, JSON.stringify(Object.fromEntries(codecs))); } catch {}
    try { fs.writeFileSync(UA_FILE, JSON.stringify(Object.fromEntries(uas))); } catch {}
  }, 1000);
}
export const codecOf = (id) => codecs.get(id);

// A quick look at a new channel's video format before tuning it, so it starts in the right mode
// the first time (instead of starting, checking the first piece and starting over).
const APPLE_UA = 'AppleCoreMedia/1.0.0.22J357 (Apple TV; U; CPU OS 18_0 like Mac OS X; en_us)';
// The name iPlayTV uses for these (a desktop web browser on Linux).
const BROWSER_UA = 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';
const UA_FILE = path.join(DIRS.cache, 'channel-players.json');
// channelId -> the player name the provider accepted
const uas = new Map(Object.entries((() => { try { return JSON.parse(fs.readFileSync(UA_FILE, 'utf8')); } catch { return {}; } })()));
const badUa = new Map(); // channelId -> player names that stalled
export const uaFor = (ch) => (uas.has(ch.id) ? uas.get(ch.id) : getSettings().iptv.userAgent || DEFAULT_UA);
function probeOnce(url, ua, ms) {
  return new Promise((resolve) => {
    execFile('ffprobe', ['-v', 'error', ...(ua ? ['-user_agent', ua] : []), '-analyzeduration', '2000000', '-probesize', '2000000',
      '-select_streams', 'v:0', '-show_entries', 'stream=codec_name', '-of', 'default=nw=1:nk=1', url],
    { timeout: ms }, (err, out) => resolve(err ? '' : String(out).trim().split('\n')[0]));
  });
}
// Some providers only answer certain players (a stream that plays at once in iPlayTV can stall
// forever for "VLC"), so a new channel is checked as VLC, then as the Apple TV's own player,
// then as ffmpeg itself. Whichever works is remembered for that channel.
async function probeSource(ch, url = ch.url) {
  const mine = getSettings().iptv.userAgent || DEFAULT_UA;
  const bad = badUa.get(ch.id) || new Set();
  const all = [...new Set([mine, BROWSER_UA, APPLE_UA, ''])];
  for (const ua of [...all.filter((u) => !bad.has(u)), ...all.filter((u) => bad.has(u))]) {
    const c = await probeOnce(url, ua, 6000);
    if (c) {
      uas.set(ch.id, ua); saveExtra(); // remembered, so this check runs only once per channel
      return c;
    }
  }
  return /hevc|h265|x265/i.test(ch.url) ? 'hevc' : '';
}

const cpuOnly = new Set(); // channels where the graphics chip couldn't convert
// Reads the video format from a piece the server already downloaded, so it never opens a second
// connection to the provider (plans with one connection would refuse it).
function probeLocal(file) {
  return new Promise((resolve) => {
    execFile('ffprobe', ['-v', 'error', '-select_streams', 'v:0', '-show_entries', 'stream=codec_name', '-of', 'default=nw=1:nk=1', file], { timeout: 10000 }, (err, out) => {
      resolve(err ? '' : String(out).trim().split('\n')[0]);
    });
  });
}

function decide(ch, codec) {
  const mode = getSettings().iptv.videoMode;
  const convert = hasGpu() && !cpuOnly.has(ch.id) ? 'vaapi' : 'cpu';
  if (mode === 'vaapi' || mode === 'cpu') return mode === 'vaapi' && cpuOnly.has(ch.id) ? 'cpu' : mode;
  // Automatic: H.264 (or unknown) passes straight through; anything else gets converted so it shows on the TV.
  if (!codec || codec === 'h264') return 'copy';
  if (codec === 'hevc') return 'hevc';
  return convert;
}

export function inputArgs(url, userAgent) {
  const a = ['-hide_banner', '-loglevel', 'error', '-fflags', '+genpts+discardcorrupt'];
  if (/^https?:/i.test(url)) a.push('-reconnect', '1', '-reconnect_streamed', '1', '-reconnect_on_network_error', '1', '-reconnect_delay_max', '5');
  if (userAgent !== '') a.push('-user_agent', userAgent || DEFAULT_UA);
  a.push('-analyzeduration', '3000000', '-probesize', '3000000');
  a.push('-i', url);
  return a;
}

// When a channel's link is a list of qualities, ffmpeg opens and downloads *every* quality at
// once before it starts (slow, and some providers stall it). Other players just pick one, so this
// picks the best one first and hands ffmpeg only that.
async function pickVariant(url, ua) {
  if (!/^https?:/i.test(url) || !/\.m3u8?(\?|$)/i.test(url)) return url;
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 6000);
  try {
    const r = await fetch(url, { headers: ua ? { 'User-Agent': ua } : {}, redirect: 'follow', signal: ctrl.signal });
    if (!r.ok) return url;
    const text = await r.text();
    if (!/#EXT-X-STREAM-INF/.test(text)) return r.url || url;
    const lines = text.split(/\r?\n/);
    let best = null;
    for (let i = 0; i < lines.length; i++) {
      if (!lines[i].startsWith('#EXT-X-STREAM-INF')) continue;
      const uri = lines.slice(i + 1).find((l) => l.trim() && !l.startsWith('#'));
      if (!uri) continue;
      const res = (lines[i].match(/RESOLUTION=(\d+)x(\d+)/) || []).slice(1).map(Number);
      const score = (res[0] || 0) * (res[1] || 0) * 1e6 + Number((lines[i].match(/[^-]BANDWIDTH=(\d+)/) || [])[1] || 0);
      if (!best || score > best.score) best = { score, uri: uri.trim() };
    }
    // Separate sound tracks (EXT-X-MEDIA) would be lost by picking one quality, so keep the full list then.
    if (!best || /#EXT-X-MEDIA:.*TYPE=AUDIO.*URI=/.test(text)) return url;
    return new URL(best.uri, r.url || url).href;
  } catch { return url; } finally { clearTimeout(timer); }
}

function startTuner(ch, keep = null) {
  const dir = path.join(ROOT, ch.id);
  if (!keep) {
    fs.rmSync(dir, { recursive: true, force: true });
    fs.mkdirSync(dir, { recursive: true });
  }
  const t = keep || { channelId: ch.id, name: ch.name, dir, holders: new Set(), lastView: 0, lastPreview: 0, started: Date.now(), error: '', restarts: 0, proc: null };
  t.stopping = false;
  tuners.set(ch.id, t);
  // The quick format check opens its own connection first, so it's skipped for Xtream logins
  // (they usually allow one connection at a time); those are checked from the first piece instead.
  const src = sources().find((x) => x.id === (ch.source || 'main'));
  (async () => {
    t.input = await pickVariant(ch.url, uaFor(ch));
    if (!keep && (!codecs.has(ch.id) || !uas.has(ch.id)) && /^https?:/i.test(ch.url) && src?.type !== 'xtream') {
      const c = await probeSource(ch, t.input);
      if (c) rememberCodec(ch.id, c);
    }
    launch(ch, t, !!keep);
  })().catch(() => launch(ch, t, !!keep));
  return t;
}

// Starts ffmpeg for the channel. The first time a channel is tuned, it starts by passing the video
// through, checks the first piece, and switches to converting if the TV couldn't show that format.
function launch(ch, t, append) {
  const cfg = getSettings().iptv;
  if (t.stopping || tuners.get(ch.id) !== t) return;
  const codec = codecs.get(ch.id);
  const how = decide(ch, codec);
  t.video = { codec: codec || 'checking', how };
  t.decided = codec !== undefined || how !== 'copy';
  t.switching = false;
  t.failed = false;
  if (!append && codec) console.log(`Tuning ${ch.name}: video is ${codec} → ${how === 'copy' || how === 'hevc' ? 'passing through' : `converting with ${how === 'vaapi' ? 'AMD graphics' : 'the CPU'}`}`);
  const dir = t.dir;
  const args = [
    ...inputArgs(t.input || ch.url, uaFor(ch)),
    '-map', '0:v:0?', '-map', '0:a:0?',
    ...videoArgs(how),
    '-c:a', 'aac', '-b:a', '192k', '-ac', '2',
    // Keeps the last 2 hours (1800 four-second pieces), so you can pause and rewind live TV.
    '-f', 'hls', '-hls_time', '4', '-hls_list_size', '1800',
    '-hls_flags', 'delete_segments+independent_segments+omit_endlist' + (append ? '+append_list' : ''),
    ...(how === 'hevc' ? ['-hls_segment_type', 'fmp4', '-hls_fmp4_init_filename', 'init.mp4'] : []),
    '-hls_segment_filename', path.join(dir, how === 'hevc' ? 'seg%06d.m4s' : 'seg%06d.ts'),
    path.join(dir, 'index.m3u8'),
  ];
  const proc = spawn('ffmpeg', args, { stdio: ['ignore', 'ignore', 'pipe'] });
  const began = Date.now();
  t.proc = proc;
  proc.stderr.on('data', (d) => { t.error = String(d).slice(-500); });
  if (!t.decided) checkFormat(ch, t, proc);
  proc.on('exit', (code) => {
    if (t.proc !== proc || t.stopping || t.switching) return;
    // The graphics chip couldn't handle this channel: try again with the processor.
    if (how === 'vaapi' && code && Date.now() - began < 10000) {
      console.warn(`AMD graphics couldn't convert ${ch.name} (${t.error.trim().split('\n').pop()}); using the CPU instead`);
      cpuOnly.add(ch.id);
      setTimeout(() => launch(ch, t, false), 1500); // give the provider a moment to free the connection
      return;
    }
    // The provider dropped the stream. If something is recording, reconnect instead of giving up.
    if (t.holders.size > 0 && t.restarts < 50) {
      t.restarts++;
      console.warn(`Tuner ${ch.name} dropped, reconnecting (${t.restarts})`);
      setTimeout(() => { if (tuners.get(ch.id) === t && !t.stopping) startTuner(ch, t); }, 3000);
      return;
    }
    if (tuners.get(ch.id) === t) tuners.delete(ch.id);
    t.failed = true;
    if (code && code !== 255) console.warn(`Tuner ${ch.name} stopped (${code}): ${t.error}`);
  });
}

// Looks at the first downloaded piece. If the video isn't H.264, restart the channel with conversion.
async function checkFormat(ch, t, proc) {
  const first = path.join(t.dir, 'seg000000.ts');
  const until = Date.now() + 25000;
  while (Date.now() < until && t.proc === proc && !fs.existsSync(first)) await new Promise((r) => setTimeout(r, 300));
  if (t.proc !== proc || t.stopping || !fs.existsSync(first)) return;
  await new Promise((r) => setTimeout(r, 300)); // let the piece finish writing
  const codec = await probeLocal(first);
  rememberCodec(ch.id, codec || 'h264');
  const how = decide(ch, codec);
  if (how === 'copy') {
    console.log(`Tuning ${ch.name}: video is ${codec || 'unknown'} → passing through`);
    t.video = { codec: codec || 'unknown', how };
    t.decided = true;
    return;
  }
  console.log(`Tuning ${ch.name}: video is ${codec} → ${how === 'hevc' ? 'passing HEVC through' : `converting with ${how === 'vaapi' ? 'AMD graphics' : 'the CPU'}`}`);
  t.switching = true;
  try { proc.kill('SIGTERM'); } catch {}
  await new Promise((r) => setTimeout(r, 1500)); // let the provider free the connection first
  if (t.stopping || tuners.get(ch.id) !== t) return;
  for (const f of fs.readdirSync(t.dir)) fs.rmSync(path.join(t.dir, f), { force: true });
  launch(ch, t, false);
}

function stopTuner(t) {
  t.stopping = true;
  tuners.delete(t.channelId);
  try { t.proc?.kill('SIGTERM'); } catch {}
  setTimeout(() => fs.rmSync(t.dir, { recursive: true, force: true }), 3000);
}

const watched = (t) => Date.now() - t.lastView < VIEW_IDLE_MS;
// A channel that's still starting up counts as in use. (Previews were being switched off after
// 15 seconds while a slow channel was still starting, so they never appeared.)
const starting = (t) => !t.ready && Date.now() - t.started < 60_000;
function inUse(t) {
  return t.holders.size > 0 || watched(t) || starting(t) || Date.now() - t.lastPreview < PREVIEW_IDLE_MS;
}

// Gets a running tuner for a channel. holder is 'view' (full screen), 'preview' (the small muted
// previews in the banner and guide) or 'rec:<id>' (a recording).
// Who wins when there aren't enough lines: recordings, then what you're watching, then previews.
export function acquire(channelId, holder) {
  const ch = getChannel(channelId);
  if (!ch) throw new Error('Channel not found');
  let t = tuners.get(channelId);
  if (!t) {
    const max = Math.max(1, Number(getSettings().iptv.maxConnections) || 1);
    if (tuners.size >= max) {
      const free = [...tuners.values()].filter((x) => x.holders.size === 0);
      const previewOnly = free.filter((x) => !watched(x));
      const victim = holder === 'preview' ? previewOnly[0] : (previewOnly[0] || free[0]);
      if (!victim) {
        throw new TunerBusyError(holder === 'preview'
          ? 'No free connection for a preview'
          : 'All your IPTV connections are busy recording');
      }
      stopTuner(victim);
    }
    t = startTuner(ch);
  }
  if (holder === 'view') t.lastView = Date.now();
  else if (holder === 'preview') t.lastPreview = Date.now();
  else t.holders.add(holder);
  return t;
}

export function release(channelId, holder) {
  const t = tuners.get(channelId);
  if (t) t.holders.delete(holder);
}

export async function waitForPlaylist(t, ms = 30000) {
  const file = path.join(t.dir, 'index.m3u8');
  const until = Date.now() + ms;
  while (Date.now() < until) {
    if (t.failed && t.holders.size === 0) {
      const err = t.error || 'stream ended';
      if (/does not contain any stream|Invalid data found/i.test(err)) {
        throw new Error("The provider sent no picture or sound. Usually that means your IPTV connection is still in use (another device, or a recording), or this channel is down right now.");
      }
      throw new Error('Channel would not start: ' + err);
    }
    try {
      if (t.decided && /\.(ts|m4s)\b/.test(fs.readFileSync(file, 'utf8'))) {
        if (!t.ready) { t.ready = true; t.lastPreview = Math.max(t.lastPreview, Date.now()); }
        return file;
      }
    } catch {}
    await new Promise((r) => setTimeout(r, 300));
  }
  // Next time, try the other player names first.
  const failedUa = uaFor({ id: t.channelId });
  if (!badUa.has(t.channelId)) badUa.set(t.channelId, new Set());
  badUa.get(t.channelId).add(failedUa);
  if (uas.has(t.channelId)) { uas.delete(t.channelId); saveExtra(); }
  const why = (t.error || '').trim().split('\n').pop();
  throw new Error('Channel took too long to start' + (why ? ` (${why})` : " (the provider didn't send any video in time)"));
}

/** Stops a channel's tuner (frees the provider connection). */
export function drop(channelId) { const t = tuners.get(channelId); if (t) stopTuner(t); }

/** Works out a channel's format (and which player name it answers) without tuning it. */
const learning = new Set();
export function learn(ch) {
  if (codecs.has(ch.id) && uas.has(ch.id)) return;
  if (learning.has(ch.id) || tuners.has(ch.id)) return;
  learning.add(ch.id);
  pickVariant(ch.url, uaFor(ch)).then((u) => probeSource(ch, u)).then((c) => { if (c) rememberCodec(ch.id, c); })
    .catch(() => {}).finally(() => learning.delete(ch.id));
}

export function tunerDir(channelId) { return tuners.get(channelId)?.dir; }

// The app calls this while live TV is paused, so the channel (and your rewind buffer) stays on.
export function keepAlive(channelId) { touch(channelId); }

export function touch(channelId, preview = false) {
  const t = tuners.get(channelId);
  if (!t) return;
  if (preview) t.lastPreview = Date.now(); else t.lastView = Date.now();
}

export function list() {
  return [...tuners.values()].map((t) => ({ channelId: t.channelId, name: t.name, recording: [...t.holders].length, since: t.started, video: t.video || null }));
}

setInterval(() => {
  for (const t of tuners.values()) if (!inUse(t)) stopTuner(t);
}, 10_000);
