// The "switchboard": one provider connection per channel, shared by the TV and the DVR.
// Each tuned channel runs one ffmpeg that turns the IPTV stream into Apple-TV-friendly HLS.
import fs from 'node:fs';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { DIRS, getSettings } from './store.js';
import { getChannel } from './iptv.js';

const tuners = new Map(); // channelId -> tuner
const ROOT = path.join(DIRS.cache, 'live');
fs.rmSync(ROOT, { recursive: true, force: true });
fs.mkdirSync(ROOT, { recursive: true });

const VIEW_IDLE_MS = 45_000;
const PREVIEW_IDLE_MS = 15_000;
// Many IPTV providers turn away ffmpeg's default name, so streams are opened as VLC unless you set your own.
const DEFAULT_UA = 'VLC/3.0.21 LibVLC/3.0.21';

export class TunerBusyError extends Error {}

function videoArgs(mode) {
  if (mode === 'vaapi') {
    return ['-vaapi_device', '/dev/dri/renderD128', '-vf', 'format=nv12,hwupload', '-c:v', 'h264_vaapi', '-b:v', '6M'];
  }
  if (mode === 'cpu') return ['-c:v', 'libx264', '-preset', 'veryfast', '-crf', '21', '-g', '48'];
  return ['-c:v', 'copy'];
}

export function inputArgs(url, userAgent) {
  const a = ['-hide_banner', '-loglevel', 'error', '-fflags', '+genpts+discardcorrupt'];
  if (/^https?:/i.test(url)) a.push('-reconnect', '1', '-reconnect_streamed', '1', '-reconnect_on_network_error', '1', '-reconnect_delay_max', '5');
  a.push('-user_agent', userAgent || DEFAULT_UA);
  a.push('-i', url);
  return a;
}

function startTuner(ch, keep = null) {
  const cfg = getSettings().iptv;
  const dir = path.join(ROOT, ch.id);
  if (!keep) {
    fs.rmSync(dir, { recursive: true, force: true });
    fs.mkdirSync(dir, { recursive: true });
  }
  const args = [
    ...inputArgs(ch.url, cfg.userAgent),
    '-map', '0:v:0?', '-map', '0:a:0?',
    ...videoArgs(cfg.videoMode),
    '-c:a', 'aac', '-b:a', '192k', '-ac', '2',
    '-f', 'hls', '-hls_time', '4', '-hls_list_size', '15',
    '-hls_flags', 'delete_segments+independent_segments+omit_endlist' + (keep ? '+append_list' : ''),
    '-hls_segment_filename', path.join(dir, 'seg%06d.ts'),
    path.join(dir, 'index.m3u8'),
  ];
  const proc = spawn('ffmpeg', args, { stdio: ['ignore', 'ignore', 'pipe'] });
  const t = keep || { channelId: ch.id, name: ch.name, dir, holders: new Set(), lastView: 0, lastPreview: 0, started: Date.now(), error: '', restarts: 0 };
  t.proc = proc;
  t.stopping = false;
  proc.stderr.on('data', (d) => { t.error = String(d).slice(-500); });
  proc.on('exit', (code) => {
    if (t.proc !== proc || t.stopping) return;
    // The provider dropped the stream. If something is recording, reconnect instead of giving up.
    if (t.holders.size > 0 && t.restarts < 50) {
      t.restarts++;
      console.warn(`Tuner ${ch.name} dropped, reconnecting (${t.restarts})`);
      setTimeout(() => { if (tuners.get(ch.id) === t && !t.stopping) startTuner(ch, t); }, 3000);
      return;
    }
    if (tuners.get(ch.id) === t) tuners.delete(ch.id);
    if (code && code !== 255) console.warn(`Tuner ${ch.name} stopped (${code}): ${t.error}`);
  });
  tuners.set(ch.id, t);
  return t;
}

function stopTuner(t) {
  t.stopping = true;
  tuners.delete(t.channelId);
  try { t.proc.kill('SIGTERM'); } catch {}
  setTimeout(() => fs.rmSync(t.dir, { recursive: true, force: true }), 3000);
}

const watched = (t) => Date.now() - t.lastView < VIEW_IDLE_MS;
function inUse(t) {
  return t.holders.size > 0 || watched(t) || Date.now() - t.lastPreview < PREVIEW_IDLE_MS;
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

export async function waitForPlaylist(t, ms = 20000) {
  const file = path.join(t.dir, 'index.m3u8');
  const until = Date.now() + ms;
  while (Date.now() < until) {
    if (t.proc.exitCode !== null && t.holders.size === 0) throw new Error('Channel would not start: ' + (t.error || 'stream ended'));
    try {
      if (fs.readFileSync(file, 'utf8').includes('.ts')) return file;
    } catch {}
    await new Promise((r) => setTimeout(r, 300));
  }
  throw new Error('Channel took too long to start');
}

export function tunerDir(channelId) { return tuners.get(channelId)?.dir; }

export function touch(channelId, preview = false) {
  const t = tuners.get(channelId);
  if (!t) return;
  if (preview) t.lastPreview = Date.now(); else t.lastView = Date.now();
}

export function list() {
  return [...tuners.values()].map((t) => ({ channelId: t.channelId, name: t.name, recording: [...t.holders].length, since: t.started }));
}

setInterval(() => {
  for (const t of tuners.values()) if (!inUse(t)) stopTuner(t);
}, 10_000);
