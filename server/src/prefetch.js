// Loads add-on videos ahead on the server, so pausing lets a video build up (like in Kodi) and
// jumping around doesn't wait on the website.
//  - Single video files (MP4…): the whole file is downloaded in the background while you watch.
//    Parts already downloaded are sent from the server's disk; the rest still comes from the site.
//  - Playlists (HLS): every piece is fetched ahead, a few at a time.
// Kept for 6 hours, at most a few videos at once.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { DIRS } from './store.js';

const DIR = path.join(DIRS.cache, 'prefetch');
const KEEP_MS = 6 * 3600e3;
const MAX_FILES = 4;
const MAX_FILE_BYTES = 8 * 1024 ** 3; // 8 GB: bigger files aren't downloaded ahead
fs.rmSync(DIR, { recursive: true, force: true });
fs.mkdirSync(DIR, { recursive: true });

const files = new Map(); // key -> { path, bytes, total, done, failed, type, used, ctrl }
const keyOf = (url) => crypto.createHash('sha1').update(url).digest('hex');

function tidy() {
  const now = Date.now();
  const list = [...files.entries()].sort((a, b) => b[1].used - a[1].used);
  list.forEach(([k, f], i) => {
    if (i >= MAX_FILES || now - f.used > KEEP_MS) {
      f.ctrl?.abort();
      fs.rm(f.path, { force: true }, () => {});
      files.delete(k);
    }
  });
}
setInterval(tidy, 10 * 60e3).unref();

/** Starts downloading the whole file in the background (once). */
export function startFile(url, headers) {
  const k = keyOf(url);
  const have = files.get(k);
  if (have) { have.used = Date.now(); return have; }
  const f = { path: path.join(DIR, k), bytes: 0, total: 0, done: false, failed: false, type: '', used: Date.now(), ctrl: new AbortController() };
  files.set(k, f);
  tidy();
  (async () => {
    const h = { ...headers };
    delete h.Range; delete h.range;
    const r = await fetch(url, { headers: h, redirect: 'follow', signal: f.ctrl.signal });
    if (r.status !== 200 || !r.body) throw new Error(`site answered ${r.status}`);
    f.total = Number(r.headers.get('content-length')) || 0;
    if (!f.total || f.total > MAX_FILE_BYTES) throw new Error('size unknown or too big to load ahead');
    f.type = r.headers.get('content-type') || 'video/mp4';
    const out = fs.createWriteStream(f.path);
    for await (const chunk of r.body) {
      if (!out.write(chunk)) await new Promise((ok) => out.once('drain', ok));
      f.bytes += chunk.length;
    }
    await new Promise((ok) => out.end(ok));
    f.done = f.bytes >= f.total;
  })().catch(() => { f.failed = true; });
  return f;
}

/**
 * Answers a request from the downloaded part, if it covers what's asked.
 * Returns false when the request has to go to the site instead.
 */
export function serveFile(url, req, res) {
  const f = files.get(keyOf(url));
  if (!f || f.failed || !f.total) return false;
  f.used = Date.now();
  let start = 0;
  let end = f.total - 1;
  const m = /bytes=(\d*)-(\d*)/.exec(req.headers.range || '');
  if (m) {
    if (m[1] === '' && m[2]) { start = Math.max(0, f.total - Number(m[2])); } // last N bytes
    else { start = Number(m[1] || 0); if (m[2]) end = Math.min(Number(m[2]), f.total - 1); }
  }
  if (start >= f.total) return false;
  // Only what's already on disk. An open-ended request gets what's there (the player asks again).
  const ready = f.bytes - 1;
  if (start > ready) return false;
  if (end > ready) {
    if (m && m[2]) return false; // asked for a definite range that isn't fully here yet
    end = ready;
    if (end - start < 512 * 1024 && !f.done) return false; // too little ready: let the site send it
  }
  res.status(m ? 206 : 200);
  res.setHeader('Content-Type', f.type || 'video/mp4');
  res.setHeader('Accept-Ranges', 'bytes');
  res.setHeader('Content-Length', end - start + 1);
  if (m) res.setHeader('Content-Range', `bytes ${start}-${end}/${f.total}`);
  if (req.method === 'HEAD') { res.end(); return true; }
  fs.createReadStream(f.path, { start, end }).on('error', () => res.destroy()).pipe(res);
  return true;
}

// ---- playlist pieces ----------------------------------------------------------
const pieces = new Map(); // url -> { at, buf } or { at, pending: Promise }
let pieceBytes = 0;
const MAX_PIECE_BYTES = 1.5 * 1024 ** 3;

function dropOldPieces() {
  const now = Date.now();
  for (const [u, p] of pieces) {
    if (now - p.at > KEEP_MS || pieceBytes > MAX_PIECE_BYTES) {
      if (p.buf) pieceBytes -= p.buf.length;
      pieces.delete(u);
    }
  }
}

/** A playlist piece, from what was loaded ahead (or fetched now). */
export async function piece(url, headers, fetcher) {
  const hit = pieces.get(url);
  if (hit?.buf) { hit.at = Date.now(); return hit.buf; }
  if (hit?.pending) { const b = await hit.pending.catch(() => null); if (b) return b; }
  return fetcher(url, headers);
}

/** Loads a playlist's pieces ahead, two at a time, in order. */
export function aheadPieces(urls, headers, fetcher) {
  let i = 0;
  const next = async () => {
    while (i < urls.length) {
      const u = urls[i++];
      if (pieces.has(u)) continue;
      const pending = fetcher(u, headers);
      pieces.set(u, { at: Date.now(), pending });
      try {
        const buf = await pending;
        pieces.set(u, { at: Date.now(), buf });
        pieceBytes += buf.length;
        dropOldPieces();
      } catch { pieces.delete(u); }
    }
  };
  next(); next();
}
