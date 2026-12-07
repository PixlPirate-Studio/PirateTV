// Instant streaming: plays a torrent while it loads, starting with the part you're watching.
// Pieces go in the /cache folder and get cleaned up after you stop watching.
import fs from 'node:fs';
import path from 'node:path';
import WebTorrent from 'webtorrent';
import { DIRS, getSettings } from './store.js';

const ROOT = path.join(DIRS.cache, 'torrents');
fs.mkdirSync(ROOT, { recursive: true });
const client = new WebTorrent({ maxConns: 80 });
client.on('error', (e) => console.warn('Torrent engine:', e.message));
const lastUse = new Map(); // infoHash -> ms

const DEFAULT_TRACKERS = [
  'udp://tracker.opentrackr.org:1337/announce',
  'udp://open.stealth.si:80/announce',
  'udp://tracker.torrent.eu.org:451/announce',
  'udp://exodus.desync.com:6969/announce',
  'udp://open.demonii.com:1337/announce',
];

const VIDEO = /\.(mkv|mp4|m4v|avi|mov|webm|ts|wmv)$/i;

export function magnetFor(infoHash, sources = [], name = '') {
  const tr = [...new Set([...sources.filter((s) => s.startsWith('tracker:')).map((s) => s.slice(8)), ...DEFAULT_TRACKERS])];
  return `magnet:?xt=urn:btih:${infoHash}${name ? `&dn=${encodeURIComponent(name)}` : ''}${tr.map((t) => `&tr=${encodeURIComponent(t)}`).join('')}`;
}

function getTorrent(infoHash, sources) {
  return new Promise((resolve, reject) => {
    const existing = client.torrents.find((t) => t.infoHash === infoHash);
    const ready = (t) => (t.ready ? resolve(t) : t.once('ready', () => resolve(t)));
    if (existing) return ready(existing);
    let t;
    try {
      t = client.add(magnetFor(infoHash, sources), { path: path.join(ROOT, infoHash), deselect: true });
    } catch (e) { return reject(e); }
    // A torrent's later problems are logged, never allowed to stop the server.
    t.on('error', (e) => console.warn('Torrent', infoHash, e.message));
    t.on('warning', () => {});
    const timer = setTimeout(() => {
      reject(new Error('Could not find anyone sharing this torrent'));
      try { remove(t); } catch {}
    }, 120000);
    t.once('ready', () => { clearTimeout(timer); resolve(t); });
    t.once('error', (e) => { clearTimeout(timer); reject(e); });
  });
}

function pickFile(t, fileIdx, filename) {
  if (fileIdx != null && t.files[fileIdx]) return { file: t.files[fileIdx], idx: Number(fileIdx) };
  if (filename) {
    const i = t.files.findIndex((f) => f.name === filename);
    if (i >= 0) return { file: t.files[i], idx: i };
  }
  let best = -1;
  t.files.forEach((f, i) => { if (VIDEO.test(f.name) && (best < 0 || f.length > t.files[best].length)) best = i; });
  if (best < 0) throw new Error('No video file in this torrent');
  return { file: t.files[best], idx: best };
}

// Prepares a torrent and tells the caller which file to stream.
export async function prepare(infoHash, { fileIdx = null, sources = [], filename = '' } = {}) {
  const t = await getTorrent(infoHash, sources);
  const { file, idx } = pickFile(t, fileIdx, filename);
  t.files.forEach((f, i) => (i === idx ? f.select() : f.deselect()));
  lastUse.set(infoHash, Date.now());
  return { infoHash, fileIdx: idx, name: file.name, size: file.length, mp4: /\.(mp4|m4v|mov)$/i.test(file.name) };
}

// Sends the requested byte range; the engine fetches those pieces first.
export async function serve(req, res, infoHash, fileIdx) {
  const t = client.torrents.find((x) => x.infoHash === infoHash) || await getTorrent(infoHash, []);
  const file = t.files[Number(fileIdx)];
  if (!file) return res.status(404).end();
  lastUse.set(infoHash, Date.now());
  const size = file.length;
  let start = 0, end = size - 1;
  const m = /bytes=(\d*)-(\d*)/.exec(req.headers.range || '');
  if (m) {
    start = m[1] ? Number(m[1]) : size - Number(m[2]);
    end = m[1] && m[2] ? Math.min(Number(m[2]), size - 1) : size - 1;
    res.status(206).setHeader('Content-Range', `bytes ${start}-${end}/${size}`);
  }
  res.setHeader('Accept-Ranges', 'bytes');
  res.setHeader('Content-Length', end - start + 1);
  res.setHeader('Content-Type', /\.mp4|\.m4v$/i.test(file.name) ? 'video/mp4' : /\.mkv$/i.test(file.name) ? 'video/x-matroska' : 'application/octet-stream');
  if (req.method === 'HEAD') return res.end();
  let stream;
  try { stream = file.createReadStream({ start, end }); } catch (e) { return res.destroy(e); }
  const keepAlive = setInterval(() => lastUse.set(infoHash, Date.now()), 15000);
  const done = () => { clearInterval(keepAlive); stream.destroy(); };
  res.on('close', done);
  stream.on('error', done);
  stream.pipe(res);
}

export function status() {
  return client.torrents.map((t) => ({
    infoHash: t.infoHash, name: t.name, progress: Math.round(t.progress * 1000) / 10,
    downloadMbps: Math.round((t.downloadSpeed * 8) / 1e5) / 10, peers: t.numPeers,
    idleSec: Math.round((Date.now() - (lastUse.get(t.infoHash) || 0)) / 1000),
  }));
}

function remove(t) {
  lastUse.delete(t.infoHash);
  const dir = path.join(ROOT, t.infoHash);
  t.destroy({ destroyStore: true }, () => fs.rmSync(dir, { recursive: true, force: true }));
}

function dirSize(dir) {
  let total = 0;
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    total += e.isDirectory() ? dirSize(p) : fs.statSync(p).size;
  }
  return total;
}

// Clean-up: drop torrents nobody is watching, and keep the cache under its size limit.
setInterval(() => {
  const { idleMinutes = 10, cacheGB = 20 } = getSettings().torrent;
  for (const t of [...client.torrents]) {
    if (Date.now() - (lastUse.get(t.infoHash) || 0) > idleMinutes * 60000) remove(t);
  }
  try {
    if (dirSize(ROOT) > cacheGB * 1e9) {
      const oldest = [...client.torrents].sort((a, b) => (lastUse.get(a.infoHash) || 0) - (lastUse.get(b.infoHash) || 0))[0];
      if (oldest) remove(oldest);
    }
  } catch {}
  // Leftover folders from before a restart.
  for (const name of fs.readdirSync(ROOT)) {
    if (!client.torrents.some((t) => t.infoHash === name)) fs.rmSync(path.join(ROOT, name), { recursive: true, force: true });
  }
}, 60_000);
