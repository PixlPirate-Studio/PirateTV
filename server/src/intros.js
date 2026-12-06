// Skip Intro / Credits / Recap times from IntroDB, a free community database (no key or account needed).
// Used when Jellyfin and the file's own chapters don't already have them.
const cache = new Map(); // key -> { at, segments }
const DAY = 24 * 3600e3;

function seg(type, s) {
  if (!s || s.end_sec == null || s.start_sec == null || !(s.end_sec > s.start_sec)) return null;
  return { type, start: Number(s.start_sec), end: Number(s.end_sec), source: 'introdb' };
}

// ids: { imdb, season, episode, isMovie }
export async function lookup(ids) {
  if (!ids?.imdb || !/^tt\d+$/.test(ids.imdb)) return [];
  const q = new URLSearchParams({ imdb_id: ids.imdb });
  if (ids.isMovie) q.set('is_movie', 'true');
  else {
    if (ids.season == null || ids.episode == null) return [];
    q.set('season', ids.season);
    q.set('episode', ids.episode);
  }
  const key = q.toString();
  const hit = cache.get(key);
  if (hit && Date.now() - hit.at < DAY) return hit.segments;
  try {
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), 6000);
    const r = await fetch(`https://api.introdb.app/segments?${key}`, { signal: ctrl.signal, headers: { 'User-Agent': 'PirateTV' } });
    clearTimeout(timer);
    if (!r.ok) { cache.set(key, { at: Date.now(), segments: [] }); return []; }
    const d = await r.json();
    const segments = [seg('recap', d.recap), seg('intro', d.intro), seg('outro', d.outro)].filter(Boolean);
    cache.set(key, { at: Date.now(), segments });
    return segments;
  } catch {
    return [];
  }
}

// Add-on episode ids look like "tt0903747:1:2".
export function idsFromAddonId(id, type) {
  const [imdb, s, e] = String(id).split(':');
  if (!/^tt\d+$/.test(imdb)) return null;
  if (s != null && e != null) return { imdb, season: Number(s), episode: Number(e) };
  return { imdb, isMovie: type === 'movie' };
}
