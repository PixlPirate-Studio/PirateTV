// Song lyrics. A .lrc file next to the song wins (same name, .lrc); otherwise PirateTV asks
// LRCLIB (lrclib.net, free, no account) for time-synced lyrics. Answers are saved in /config/lyrics.
import fs from 'node:fs';
import path from 'node:path';
import { DIRS } from './store.js';

const DIR = path.join(DIRS.config, 'lyrics');
fs.mkdirSync(DIR, { recursive: true });

// "[01:23.45] line" → { time: 83.45, text: "line" }
export function parseLrc(text) {
  const lines = [];
  for (const raw of String(text || '').split(/\r?\n/)) {
    const stamps = [...raw.matchAll(/\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]/g)];
    if (!stamps.length) continue;
    const words = raw.replace(/\[[^\]]*\]/g, '').trim();
    for (const m of stamps) {
      const t = Number(m[1]) * 60 + Number(m[2]) + (m[3] ? Number(`0.${m[3]}`) : 0);
      lines.push({ time: Math.round(t * 100) / 100, text: words });
    }
  }
  return lines.sort((a, b) => a.time - b.time);
}

/** { synced: [{time, text}] | null, plain: "..." | null, source } */
export async function forTrack(t) {
  if (!t) throw new Error('Song not found');
  const cacheFile = path.join(DIR, `${t.id}.json`);
  try { return JSON.parse(fs.readFileSync(cacheFile, 'utf8')); } catch {}

  let out = null;
  const lrc = t.path.replace(/\.[^.]+$/, '.lrc');
  if (fs.existsSync(lrc)) {
    const text = fs.readFileSync(lrc, 'utf8');
    const synced = parseLrc(text);
    out = { synced: synced.length ? synced : null, plain: synced.length ? null : text, source: 'file' };
  } else {
    const q = new URLSearchParams({ artist_name: t.artist || t.albumArtist || '', track_name: t.title || '', album_name: t.album || '' });
    if (t.duration) q.set('duration', String(Math.round(t.duration)));
    const get = async (url) => {
      const ctrl = new AbortController();
      const timer = setTimeout(() => ctrl.abort(), 8000);
      try {
        const r = await fetch(url, { signal: ctrl.signal, headers: { 'User-Agent': 'PirateTV (github.com/PixlPirate-Studio/PirateTV)' } });
        return r.ok ? r.json() : null;
      } catch { return null; } finally { clearTimeout(timer); }
    };
    let hit = await get(`https://lrclib.net/api/get?${q}`);
    if (!hit) {
      // Close enough: search by artist and title.
      const list = await get(`https://lrclib.net/api/search?${new URLSearchParams({ artist_name: q.get('artist_name'), track_name: q.get('track_name') })}`);
      hit = Array.isArray(list) ? list.find((x) => x.syncedLyrics) || list[0] : null;
    }
    if (hit) out = { synced: hit.syncedLyrics ? parseLrc(hit.syncedLyrics) : null, plain: hit.plainLyrics || null, instrumental: !!hit.instrumental, source: 'lrclib' };
  }
  out = out || { synced: null, plain: null, source: null };
  if (out.synced || out.plain || out.instrumental) fs.writeFileSync(cacheFile, JSON.stringify(out));
  return out;
}
