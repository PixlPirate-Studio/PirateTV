// Trailers from YouTube. YouTube refuses its video addresses to anything but yt-dlp itself,
// so yt-dlp downloads the trailer into the cache (HD video + sound, ready for the Apple TV),
// and the app plays that file. Trailers are kept for a week, then cleaned up.
import fs from 'node:fs';
import path from 'node:path';
import { execFile } from 'node:child_process';
import { DIRS } from './store.js';

const DIR = path.join(DIRS.cache, 'trailers');
fs.mkdirSync(DIR, { recursive: true });
const working = new Map(); // video id -> Promise<file>
const KEEP_DAYS = 7;
const MAX_BYTES = 4e9;

export function videoId(urlOrId) {
  const s = String(urlOrId || '');
  if (/^[\w-]{11}$/.test(s)) return s;
  const m = /(?:v=|youtu\.be\/|embed\/|shorts\/)([\w-]{11})/.exec(s);
  return m ? m[1] : null;
}

function download(id) {
  const out = path.join(DIR, `${id}.mp4`);
  if (fs.existsSync(out)) {
    fs.utimesSync(out, new Date(), new Date()); // mark as recently used
    return Promise.resolve(out);
  }
  if (working.has(id)) return working.get(id);
  const job = new Promise((resolve, reject) => {
    const args = [
      '--no-warnings', '--no-playlist', '--no-progress',
      // YouTube now makes yt-dlp solve a JavaScript puzzle; it borrows the server's Node.js for that.
      '--js-runtimes', `node:${process.execPath}`,
      // H.264 video up to 1080p + AAC sound, which the Apple TV plays directly.
      '-f', 'bv*[height<=1080][vcodec^=avc1]+ba[ext=m4a]/b[ext=mp4]/bv*[height<=1080]+ba/b',
      '--merge-output-format', 'mp4',
      '--postprocessor-args', 'Merger+ffmpeg_o:-movflags +faststart',
      '-o', path.join(DIR, `${id}.part-dl.%(ext)s`),
      `https://www.youtube.com/watch?v=${id}`,
    ];
    execFile('yt-dlp', args, { timeout: 180000, maxBuffer: 8 * 1024 * 1024 }, (err, _out, stderr) => {
      working.delete(id);
      const made = fs.readdirSync(DIR).find((f) => f.startsWith(`${id}.part-dl.`) && f.endsWith('.mp4'));
      if (!err && made) {
        fs.renameSync(path.join(DIR, made), out);
        return resolve(out);
      }
      for (const f of fs.readdirSync(DIR)) if (f.startsWith(`${id}.part-dl.`)) fs.rmSync(path.join(DIR, f), { force: true });
      const lines = String(stderr || err?.message || '').trim().split('\n');
      const why = (lines.filter((l) => /ERROR/.test(l)).pop() || lines.pop() || 'unknown problem').replace(/^ERROR:\s*(\[[^\]]+\]\s*)?/, '');
      console.warn(`Trailer ${id} failed: ${why}`);
      if (/sign in|bot/i.test(why)) return reject(new Error("YouTube is blocking the server right now (it asked to confirm it's not a bot). This often happens when the server's internet goes through a VPN."));
      if (/unavailable|private|removed/i.test(why)) return reject(new Error('This trailer is no longer on YouTube.'));
      reject(new Error('Could not get the trailer from YouTube: ' + why.slice(0, 160)));
    });
  });
  working.set(id, job);
  return job;
}

export async function playYouTube(urlOrId) {
  const id = videoId(urlOrId);
  if (!id) throw new Error('No trailer for this one');
  await download(id);
  return { url: `/api/trailers/${id}.mp4`, trailer: true };
}

export function filePath(name) {
  if (!/^[\w-]{11}\.mp4$/.test(name)) return null;
  const p = path.join(DIR, name);
  return fs.existsSync(p) ? p : null;
}

// Clean-up: old trailers go first, and the folder stays under 4 GB.
setInterval(() => {
  try {
    const files = fs.readdirSync(DIR).filter((f) => !f.includes('.part-dl.')).map((f) => {
      const p = path.join(DIR, f);
      const st = fs.statSync(p);
      return { p, size: st.size, used: st.mtimeMs };
    }).sort((a, b) => a.used - b.used);
    let total = files.reduce((n, f) => n + f.size, 0);
    for (const f of files) {
      if (Date.now() - f.used > KEEP_DAYS * 86400e3 || total > MAX_BYTES) {
        fs.rmSync(f.p, { force: true });
        total -= f.size;
      }
    }
  } catch {}
}, 3600e3);
