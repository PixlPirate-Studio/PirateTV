// Ratings for the details page: IMDb, Rotten Tomatoes and Metacritic.
// With a free OMDb key (omdbapi.com › API Key) you get all three; without one, PirateTV shows
// what Jellyfin already knows (its audience score and, if set up, the critics' score).
import fs from 'node:fs';
import { getSettings, cacheFile } from './store.js';

const FILE = cacheFile('ratings.json');
let cache = {};
try { cache = JSON.parse(fs.readFileSync(FILE, 'utf8')); } catch {}
let saveTimer = null;
const save = () => { clearTimeout(saveTimer); saveTimer = setTimeout(() => fs.writeFile(FILE, JSON.stringify(cache), () => {}), 2000); };

async function omdb(imdb) {
  const key = getSettings().omdb?.apiKey;
  if (!key || !imdb) return null;
  const hit = cache[imdb];
  if (hit && Date.now() - hit.at < 30 * 86400e3) return hit.value;
  try {
    const ctrl = new AbortController();
    const t = setTimeout(() => ctrl.abort(), 6000);
    const r = await fetch(`https://www.omdbapi.com/?i=${encodeURIComponent(imdb)}&apikey=${encodeURIComponent(key)}`, { signal: ctrl.signal });
    clearTimeout(t);
    const j = await r.json();
    if (j.Response === 'False') return null;
    const get = (src) => (j.Ratings || []).find((x) => x.Source === src)?.Value || null;
    const value = {
      imdb: j.imdbRating && j.imdbRating !== 'N/A' ? j.imdbRating : null,
      imdbVotes: j.imdbVotes && j.imdbVotes !== 'N/A' ? j.imdbVotes : null,
      rottenTomatoes: get('Rotten Tomatoes'),
      metacritic: get('Metacritic')?.split('/')[0] || null,
      awards: j.Awards && j.Awards !== 'N/A' ? j.Awards : null,
    };
    cache[imdb] = { at: Date.now(), value };
    save();
    return value;
  } catch { return null; }
}

/** { imdb: "7.8", rottenTomatoes: "93%", metacritic: "74", audience: 7.5, awards } — whatever is known. */
export async function forItem(item) {
  const o = await omdb(item.providerIds?.imdb);
  const out = { ...(o || {}) };
  if (!out.imdb && item.score) out.audience = Math.round(item.score * 10) / 10;
  if (!out.rottenTomatoes && item.critic) out.rottenTomatoes = `${item.critic}%`;
  return Object.keys(out).length ? out : null;
}

/** IMDb rating and vote count from the cache (filled in slowly in the background). */
export function imdbScore(imdb) {
  const v = imdb && cache[imdb]?.value;
  if (!v?.imdb) return null;
  return { rating: Number(v.imdb), votes: Number(String(v.imdbVotes || '0').replace(/,/g, '')) };
}

// Looks up IMDb scores for your library a little at a time (OMDb's free plan allows 1,000 a day).
let budget = { day: '', used: 0 };
export async function fillInBackground(imdbIds) {
  if (!getSettings().omdb?.apiKey) return;
  const today = new Date().toISOString().slice(0, 10);
  if (budget.day !== today) budget = { day: today, used: 0 };
  for (const id of imdbIds) {
    if (budget.used >= 800) return;
    const hit = cache[id];
    if (hit && Date.now() - hit.at < 30 * 86400e3) continue;
    budget.used++;
    await omdb(id);
    await new Promise((r) => setTimeout(r, 250));
  }
}
