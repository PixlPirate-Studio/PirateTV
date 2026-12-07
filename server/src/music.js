// Music straight from your music folder (/music in the container) — no Jellyfin.
// Reads each song's tags and cover art with ffprobe/ffmpeg and remembers them, so later scans are quick.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { execFile, spawn } from 'node:child_process';
import { DIRS, cacheFile, readJson, writeJson } from './store.js';

export const MUSIC_DIR = process.env.MUSIC_DIR || '/music';
const AUDIO = /\.(mp3|m4a|aac|flac|ogg|opus|wav|alac|aiff?|wma)$/i;
const PLAYS_DIRECT = /\.(mp3|m4a|aac|wav)$/i; // the Apple TV plays these as they are
const ART_DIR = path.join(DIRS.config, 'cache', 'art');
const CONVERTED = path.join(DIRS.cache, 'music');
fs.mkdirSync(ART_DIR, { recursive: true });
fs.mkdirSync(CONVERTED, { recursive: true });

const hash = (s) => crypto.createHash('sha1').update(s).digest('hex').slice(0, 16);
let tracks = readJson(cacheFile('music.json'), {}); // path -> track
let scanning = false;
let lastScan = 0;

function probe(file) {
  return new Promise((resolve) => {
    execFile('ffprobe', ['-v', 'error', '-show_entries', 'format=duration:format_tags:stream=codec_type', '-of', 'json', file], { timeout: 20000, maxBuffer: 4 * 1024 * 1024 }, (err, out) => {
      if (err) return resolve(null);
      try { resolve(JSON.parse(out)); } catch { resolve(null); }
    });
  });
}

function tag(tags, ...names) {
  for (const n of names) {
    const k = Object.keys(tags).find((x) => x.toLowerCase() === n);
    if (k && String(tags[k]).trim()) return String(tags[k]).trim();
  }
  return '';
}

async function readTrack(file, stat) {
  const info = await probe(file);
  const tags = info?.format?.tags || {};
  const rel = path.relative(MUSIC_DIR, file);
  const parts = rel.split(path.sep);
  // Fall back to folder names (Artist/Album/Song) when a file has no tags.
  const folderArtist = parts.length >= 3 ? parts[parts.length - 3] : 'Unknown Artist';
  const folderAlbum = parts.length >= 2 ? parts[parts.length - 2] : 'Unknown Album';
  const artist = tag(tags, 'artist') || folderArtist;
  const albumArtist = tag(tags, 'album_artist', 'albumartist', 'album artist') || artist;
  const album = tag(tags, 'album') || folderAlbum;
  const num = (v) => parseInt(String(v).split('/')[0], 10) || null;
  return {
    id: hash(rel),
    path: file,
    mtime: stat.mtimeMs,
    title: tag(tags, 'title') || path.basename(file).replace(/\.[^.]+$/, '').replace(/^\d+[\s.-]+/, ''),
    artist,
    albumArtist,
    album,
    albumId: hash(albumArtist.toLowerCase() + '|' + album.toLowerCase()),
    track: num(tag(tags, 'track')),
    disc: num(tag(tags, 'disc')) || 1,
    year: parseInt(tag(tags, 'date', 'year'), 10) || null,
    genre: tag(tags, 'genre') || null,
    duration: Number(info?.format?.duration) || 0,
    hasArt: (info?.streams || []).some((s) => s.codec_type === 'video'),
  };
}

function walk(dir, out = []) {
  let entries = [];
  try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch { return out; }
  for (const e of entries) {
    if (e.name.startsWith('.')) continue;
    const p = path.join(dir, e.name);
    if (e.isDirectory()) walk(p, out);
    else if (AUDIO.test(e.name)) out.push(p);
  }
  return out;
}

export async function scan() {
  if (scanning || !fs.existsSync(MUSIC_DIR)) return;
  scanning = true;
  try {
    const files = walk(MUSIC_DIR);
    const next = {};
    const todo = [];
    for (const f of files) {
      let st;
      try { st = fs.statSync(f); } catch { continue; }
      const old = tracks[f];
      if (old && old.mtime === st.mtimeMs) next[f] = old;
      else todo.push([f, st]);
    }
    // Read new or changed songs, a few at a time.
    let i = 0;
    await Promise.all(Array.from({ length: 4 }, async () => {
      while (i < todo.length) {
        const [f, st] = todo[i++];
        const t = await readTrack(f, st);
        if (t) next[f] = t;
        if (i % 200 === 0) { tracks = { ...tracks, ...next }; }
      }
    }));
    tracks = next;
    writeJson(cacheFile('music.json'), tracks);
    lastScan = Date.now();
    if (todo.length) console.log(`Music: ${Object.keys(tracks).length} songs (${todo.length} new or changed)`);
  } finally {
    scanning = false;
  }
}

export function startAutoScan() {
  scan();
  setInterval(scan, 6 * 3600e3);
}

export function status() { return { songs: Object.keys(tracks).length, scanning, lastScan, folder: MUSIC_DIR, found: fs.existsSync(MUSIC_DIR) }; }

// ---- shaping for the app -------------------------------------------------

function albumsMap() {
  const m = new Map();
  for (const t of Object.values(tracks)) {
    let a = m.get(t.albumId);
    if (!a) { a = { id: t.albumId, title: t.album, artist: t.albumArtist, year: t.year, genre: t.genre, added: 0, tracks: [], artFrom: null, folder: path.dirname(t.path) }; m.set(t.albumId, a); }
    a.tracks.push(t);
    a.added = Math.max(a.added, t.mtime);
    if (!a.year && t.year) a.year = t.year;
    if (!a.artFrom && t.hasArt) a.artFrom = t.path;
  }
  return m;
}

const asAlbum = (a) => ({
  id: a.id, source: 'music', type: 'album', title: a.title, artist: a.artist, overview: a.artist,
  year: a.year, genres: a.genre ? [a.genre] : [], poster: `/api/music/art/${a.id}`, thumb: `/api/music/art/${a.id}`,
});

const asTrack = (t) => ({
  id: t.id, source: 'music', type: 'track', title: t.title, artist: t.artist, overview: `${t.artist} · ${t.album}`,
  episode: t.track, season: t.disc, runtimeMin: t.duration ? Math.max(1, Math.round(t.duration / 60)) : null,
  poster: `/api/music/art/${t.albumId}`, thumb: `/api/music/art/${t.albumId}`,
});

const artistName = (a) => a.artist || 'Unknown Artist';
export const artistId = (name) => 'ar' + hash('artist:' + String(name).toLowerCase());
const sortable = (s) => String(s || '').replace(/^(the|a|an)\s+/i, '');

/** Every artist (by album artist), each with the cover of one of their albums. */
function artistList({ sort = 'SortName', genre = '' } = {}) {
  const m = new Map();
  for (const a of albumsMap().values()) {
    if (genre && (a.genre || '').toLowerCase() !== genre.toLowerCase()) continue;
    const name = artistName(a);
    const id = artistId(name);
    let x = m.get(id);
    if (!x) { x = { id, name, albums: 0, added: 0, cover: a.id }; m.set(id, x); }
    x.albums += 1;
    if (a.added > x.added) { x.added = a.added; x.cover = a.id; }
  }
  const list = [...m.values()];
  if (sort === 'DateCreated') list.sort((a, b) => b.added - a.added);
  else if (sort === 'Random') list.sort(() => Math.random() - 0.5);
  else list.sort((a, b) => sortable(a.name).localeCompare(sortable(b.name)));
  return list;
}
export function artists({ sort = 'SortName', start = 0, limit = 60, genre = '' } = {}) {
  return artistList({ sort, genre }).slice(start, start + limit).map((x) => ({
    id: x.id, source: 'music', type: 'artist', title: x.name, overview: x.albums === 1 ? '1 album' : `${x.albums} albums`,
    poster: `/api/music/art/${x.cover}`, thumb: `/api/music/art/${x.cover}`,
  }));
}
export function artistLetters({ genre = '' } = {}) {
  const out = {};
  artistList({ genre }).forEach((x, i) => {
    const c = sortable(x.name).charAt(0).toUpperCase();
    const k = /[A-Z]/.test(c) ? c : '#';
    if (out[k] == null) out[k] = i;
  });
  return out;
}

export function albums({ sort = 'SortName', start = 0, limit = 60, genre = '', artist = '' } = {}) {
  let list = [...albumsMap().values()];
  if (artist) {
    list = list.filter((a) => artistId(artistName(a)) === artist);
    // An artist's albums: newest first unless you pick another order.
    if (sort === 'SortName') list.sort((a, b) => (b.year || 0) - (a.year || 0) || a.title.localeCompare(b.title));
  }
  if (genre) list = list.filter((a) => (a.genre || '').toLowerCase() === genre.toLowerCase());
  if (sort === 'DateCreated') list.sort((a, b) => b.added - a.added);
  else if (sort === 'PremiereDate') list.sort((a, b) => (b.year || 0) - (a.year || 0));
  else if (sort === 'Random') list.sort(() => Math.random() - 0.5);
  else if (!artist) list.sort((a, b) => a.artist.localeCompare(b.artist) || a.title.localeCompare(b.title));
  return list.slice(start, start + limit).map(asAlbum);
}

export function recentAlbums(limit = 24) { return albums({ sort: 'DateCreated', limit }); }

export function album(id) {
  const a = albumsMap().get(id);
  if (!a) throw new Error('Album not found');
  const list = a.tracks.sort((x, y) => (x.disc - y.disc) || ((x.track || 999) - (y.track || 999)) || x.title.localeCompare(y.title));
  warmLoudness(list.map((t) => t.id)); // so every song in it starts at an even volume
  return { item: asAlbum(a), tracks: list.map(asTrack), seasons: [], similar: [] };
}

export function genres() {
  return [...new Set(Object.values(tracks).map((t) => t.genre).filter(Boolean))].sort();
}

export function search(q) {
  const n = q.toLowerCase();
  const found = [];
  for (const a of albumsMap().values()) {
    if (a.title.toLowerCase().includes(n) || a.artist.toLowerCase().includes(n)) found.push(asAlbum(a));
  }
  for (const t of Object.values(tracks)) {
    if (found.length > 60) break;
    if (t.title.toLowerCase().includes(n)) found.push(asTrack(t));
  }
  return found.slice(0, 60);
}

function trackById(id) { return Object.values(tracks).find((t) => t.id === id); }

// ---- playing and pictures -------------------------------------------------

const converting = new Map();
// Songs the Apple TV can't play as-is (like FLAC) get converted once to AAC and kept in the cache.
async function playableFile(t) {
  if (PLAYS_DIRECT.test(t.path)) return t.path;
  const out = path.join(CONVERTED, `${t.id}.m4a`);
  if (fs.existsSync(out)) return out;
  if (!converting.has(t.id)) {
    converting.set(t.id, new Promise((resolve, reject) => {
      const tmp = out + '.part.m4a';
      const p = spawn('ffmpeg', ['-hide_banner', '-loglevel', 'error', '-y', '-i', t.path, '-map', '0:a:0', '-c:a', 'aac', '-b:a', '320k', '-movflags', '+faststart', tmp]);
      p.on('exit', (code) => {
        converting.delete(t.id);
        if (code === 0) { fs.renameSync(tmp, out); resolve(out); } else reject(new Error('Could not convert this song'));
      });
    }));
  }
  return converting.get(t.id);
}

export function track(id) { return trackById(id); }

// ---- even volume (like Apple Music's Sound Check) ---------------------------
// Most songs are mastered very loud. Each song is measured once (its loudness in LUFS) and the
// Apple TV turns it down to a common level, so nothing sounds boosted and songs match each other.
const TARGET_LUFS = -16;
let loud = readJson(cacheFile('loudness.json'), {}); // track id -> LUFS
let loudSave = null;
const measuring = new Map();
function measure(t) {
  if (loud[t.id] != null) return Promise.resolve(loud[t.id]);
  if (!measuring.has(t.id)) {
    measuring.set(t.id, new Promise((resolve) => {
      execFile('ffmpeg', ['-hide_banner', '-nostats', '-i', t.path, '-map', '0:a:0', '-af', 'ebur128=framelog=quiet', '-f', 'null', '-'], { timeout: 60000, maxBuffer: 8 * 1024 * 1024 }, (err, out, errOut) => {
        measuring.delete(t.id);
        const m = String(errOut || '').match(/I:\s+(-?[\d.]+) LUFS/g);
        const v = m ? parseFloat(m[m.length - 1].replace(/[^\d.-]/g, '')) : NaN;
        if (Number.isFinite(v) && v > -70) {
          loud[t.id] = v;
          clearTimeout(loudSave);
          loudSave = setTimeout(() => writeJson(cacheFile('loudness.json'), loud), 2000);
          resolve(v);
        } else resolve(null);
      });
    }));
  }
  return measuring.get(t.id);
}
/** How loud to play a song on the Apple TV (1 = as is). Only ever turns songs down. */
async function volumeFor(t) {
  const wait = new Promise((r) => setTimeout(() => r(null), 5000));
  const lufs = await Promise.race([measure(t), wait]);
  if (lufs == null) return null;
  return Math.max(0.1, Math.min(1, Math.pow(10, (TARGET_LUFS - lufs) / 20)));
}
/** Measure songs ahead of time (the next ones in an album or queue). */
export function warmLoudness(ids = []) {
  (async () => { for (const id of ids.slice(0, 30)) { const t = trackById(id); if (t) await measure(t); } })().catch(() => {});
}

export async function playInfo(id) {
  const t = trackById(id);
  if (!t) throw new Error('Song not found');
  const volume = await volumeFor(t).catch(() => null);
  return { url: `/api/music/track/${id}/stream`, isAudio: true, title: t.title, volume, loudness: loud[t.id] ?? null };
}

export async function stream(req, res, id) {
  const t = trackById(id);
  if (!t) return res.status(404).end();
  const file = await playableFile(t);
  res.sendFile(file);
}

export async function art(req, res, albumId) {
  const out = path.join(ART_DIR, `${albumId}.jpg`);
  if (fs.existsSync(out)) return res.sendFile(out);
  const a = albumsMap().get(albumId);
  if (!a) return res.status(404).end();
  // A cover image in the album folder wins; otherwise pull the picture embedded in a song.
  const cover = ['cover.jpg', 'folder.jpg', 'front.jpg', 'cover.png', 'folder.png', 'albumart.jpg'].map((n) => path.join(a.folder, n)).find((p) => fs.existsSync(p));
  const src = cover || a.artFrom;
  if (!src) return res.status(404).end();
  await new Promise((resolve) => {
    const args = cover ? ['-y', '-i', src, '-vf', 'scale=800:-1', out] : ['-y', '-i', src, '-an', '-frames:v', '1', '-vf', 'scale=800:-1', out];
    const p = spawn('ffmpeg', ['-hide_banner', '-loglevel', 'error', ...args]);
    p.on('exit', resolve);
  });
  if (fs.existsSync(out)) res.sendFile(out); else res.status(404).end();
}
