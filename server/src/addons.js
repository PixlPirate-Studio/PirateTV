// Stremio-style add-ons. An add-on is just a web address that answers with lists of titles and streams.
import { getSettings, saveSettings } from './store.js';
import * as tmdb from './tmdb.js';

const manifests = new Map(); // url -> manifest

function addonBase(url) {
  return String(url).trim().replace(/^stremio:\/\//i, 'https://').replace(/\/manifest\.json.*$/i, '').replace(/\/+$/, '');
}

// Cinemeta is Stremio's own movie and show directory (popular lists, search, episode lists, all by
// IMDb number). Stream add-ons like Torrentio and Comet don't have lists or search of their own,
// so PirateTV always includes Cinemeta to find titles for them to play.
const CINEMETA = 'https://v3-cinemeta.strem.io';
export const isCinemeta = (b) => /cinemeta/i.test(b);
function addonUrls() {
  const list = getSettings().addons.map(addonBase);
  return list.some(isCinemeta) ? list : [CINEMETA, ...list];
}
const nameOf = (b, m) => (isCinemeta(b) ? 'Movies & Shows' : m.name || b);

async function getJson(url, timeout = 15000) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), timeout);
  try {
    const r = await fetch(url, { signal: ctrl.signal });
    if (!r.ok) throw new Error(`${r.status}`);
    return await r.json();
  } finally { clearTimeout(timer); }
}

async function manifest(b) {
  if (!manifests.has(b)) manifests.set(b, await getJson(`${b}/manifest.json`));
  return manifests.get(b);
}

export async function list() {
  const out = [];
  for (const url of getSettings().addons) {
    const b = addonBase(url);
    try {
      const m = await manifest(b);
      out.push({ url: b, name: m.name, description: m.description || '', logo: m.logo || '', catalogs: (m.catalogs || []).length, types: m.types || [], ok: true });
    } catch (e) {
      out.push({ url: b, name: b, ok: false, error: e.message });
    }
  }
  return out;
}

export async function install(url) {
  const b = addonBase(url);
  const m = await getJson(`${b}/manifest.json`);
  manifests.set(b, m);
  const addons = getSettings().addons.filter((a) => addonBase(a) !== b);
  saveSettings({ addons: [...addons, b] });
  return { url: b, name: m.name };
}

export function uninstall(url) {
  const b = addonBase(url);
  manifests.delete(b);
  saveSettings({ addons: getSettings().addons.filter((a) => addonBase(a) !== b) });
}

function provides(m, resource, type) {
  return (m.resources || []).some((r) => (typeof r === 'string' ? r === resource : r.name === resource && (!r.types || r.types.includes(type))))
    && (!type || (m.types || []).includes(type) || (m.resources || []).some((r) => typeof r === 'object' && r.types?.includes(type)));
}

export function normalizeMeta(m, addonUrl) {
  return {
    id: m.id,
    source: 'addon',
    addon: addonUrl,
    type: m.type === 'series' ? 'series' : m.type === 'movie' ? 'movie' : m.type,
    title: m.name,
    overview: m.description || '',
    year: m.releaseInfo ? parseInt(m.releaseInfo, 10) || null : (m.year || null),
    score: m.imdbRating ? Number(m.imdbRating) : null,
    genres: m.genres || m.genre || [],
    runtimeMin: m.runtime ? parseInt(m.runtime, 10) || null : null,
    poster: m.poster || null,
    backdrop: m.background || null,
    thumb: m.background || m.poster || null,
    logo: m.logo || null,
    trailerYt: m.trailerStreams?.[0]?.ytId || (m.trailers || []).find((t) => !t.type || t.type === 'Trailer')?.source || null,
    hasTrailer: !!(m.trailerStreams?.length || m.trailers?.length),
    providerIds: { imdb: /^tt\d+/.test(m.imdb_id || m.id) ? (m.imdb_id || m.id).split(':')[0] : null, tmdb: m.moviedb_id ? String(m.moviedb_id) : null, tvdb: m.tvdb_id ? String(m.tvdb_id) : null },
  };
}

// One row per add-on catalog, for the home screen.
// Add-on rows come from websites that can be slow, so keep them for 20 minutes and refresh
// in the background (Home never waits on them once they've loaded once).
// Home shows a few rows per add-on; the Add-ons tab shows every row (opts.max), kept separately.
const rowCaches = new Map(); // max -> { at, key, value, pending }
export async function rows(opts = {}) {
  const max = opts.max || 6;
  const key = JSON.stringify(addonUrls());
  if (!rowCaches.has(max)) rowCaches.set(max, { at: 0, key: '', value: null, pending: null });
  const c = rowCaches.get(max);
  const fetchRows = () => {
    if (!c.pending) {
      c.pending = buildRows({ max }).then((value) => { Object.assign(c, { at: Date.now(), key, value, pending: null }); return value; })
        .catch((e) => { c.pending = null; throw e; });
    }
    return c.pending;
  };
  if (!c.value || c.key !== key) return fetchRows();
  if (Date.now() - c.at > 20 * 60e3) fetchRows().catch(() => {});
  return c.value;
}

// "Netflix" → "Netflix Movies" / "Netflix Shows", so a movie list and a show list aren't both just "Netflix".
function rowTitle(b, m, c) {
  const kind = c.type === 'series' ? 'Shows' : c.type === 'movie' ? 'Movies' : '';
  if (isCinemeta(b)) return `${c.name || 'Popular'} ${kind}`;
  const name = c.name || m.name;
  return kind && !/movie|film|show|series|tv\b/i.test(name) ? `${name} ${kind}` : name;
}

async function buildRows({ max = 6 } = {}) {
  const out = [];
  await Promise.all(addonUrls().map(async (url, ai) => {
    const b = addonBase(url);
    let m;
    try { m = await manifest(b); } catch { return; }
    let cats = (m.catalogs || []).filter((c) => !(c.extra || []).some((e) => e.isRequired) && !(c.extraRequired || []).length);
    // From the built-in Cinemeta, Home gets just its Popular Movies and Popular Shows.
    if (b === CINEMETA && max <= 6) cats = cats.filter((c) => c.id === 'top');
    // Home shows a few lists per add-on: take movies and shows evenly (many add-ons list all their
    // show catalogs first, which used to push the movie ones off the end).
    const pick = (() => {
      if (cats.length <= max) return cats;
      const byType = { movie: cats.filter((c) => c.type === 'movie'), series: cats.filter((c) => c.type === 'series') };
      const others = cats.filter((c) => c.type !== 'movie' && c.type !== 'series');
      const chosen = new Set();
      for (let i = 0; chosen.size < max && i < cats.length; i++) {
        for (const list of [byType.movie, byType.series, others]) if (list[i] && chosen.size < max) chosen.add(list[i]);
      }
      return cats.filter((c) => chosen.has(c)); // keep the add-on's own order
    })();
    await Promise.all(pick.map(async (c, ci) => {
      try {
        const r = await getJson(`${b}/catalog/${c.type}/${encodeURIComponent(c.id)}.json`);
        const items = (r.metas || []).slice(0, 30).map((x) => normalizeMeta(x, b));
        if (items.length) out.push({ order: ai * 100 + ci, row: { id: `addon:${b}:${c.type}:${c.id}`, title: rowTitle(b, m, c), subtitle: nameOf(b, m), style: 'poster', items } });
      } catch {}
    }));
  }));
  // Keep the add-ons, and their rows, in their usual order.
  return out.sort((x, y) => x.order - y.order).map((x) => x.row);
}

// Results grouped by add-on, in the order you added them: [{ name, items }].
// Only add-ons with a search catalog can answer (stream-only add-ons like Torrentio don't search).
// The same search within 10 minutes gives the same answer (add-ons can be slow or patchy).
const searchCache = new Map(); // key -> { at, value }
export async function searchGroups(q) {
  const key = JSON.stringify([addonUrls(), q.toLowerCase()]);
  const hit = searchCache.get(key);
  if (hit && Date.now() - hit.at < 10 * 60e3) return hit.value;
  const value = await searchGroupsFresh(q);
  if (value.length) {
    searchCache.set(key, { at: Date.now(), value });
    if (searchCache.size > 200) searchCache.delete(searchCache.keys().next().value);
  }
  return value;
}

async function searchGroupsFresh(q) {
  const groups = await Promise.all(addonUrls().map(async (url) => {
    const b = addonBase(url);
    let m;
    try { m = await manifest(b); } catch { return null; }
    const cats = (m.catalogs || []).filter((c) => (c.extra || []).some((e) => e.name === 'search') || (c.extraSupported || []).includes('search'));
    if (!cats.length) return null;
    const lists = await Promise.all(cats.map(async (c) => {
      try {
        const r = await getJson(`${b}/catalog/${c.type}/${encodeURIComponent(c.id)}/search=${encodeURIComponent(q)}.json`, 10000);
        return (r.metas || []).slice(0, 20).map((x) => normalizeMeta(x, b));
      } catch { return []; }
    }));
    const seen = new Set();
    const items = lists.flat().filter((r) => (seen.has(r.type + r.id) ? false : seen.add(r.type + r.id)));
    return items.length ? { id: b, name: nameOf(b, m), items } : null;
  }));
  return groups.filter(Boolean);
}

export async function search(q) {
  const seen = new Set();
  return (await searchGroups(q)).flatMap((g) => g.items).filter((r) => (seen.has(r.type + r.id) ? false : seen.add(r.type + r.id)));
}

export async function meta(type, id) {
  for (const url of addonUrls()) {
    const b = addonBase(url);
    let m;
    try { m = await manifest(b); } catch { continue; }
    if (!provides(m, 'meta', type)) continue;
    if (m.idPrefixes && !m.idPrefixes.some((p) => id.startsWith(p))) continue;
    try {
      const r = await getJson(`${b}/meta/${type}/${encodeURIComponent(id)}.json`);
      if (!r.meta) continue;
      const item = normalizeMeta(r.meta, b);
      const seasons = {};
      for (const v of r.meta.videos || []) {
        const s = v.season ?? 1;
        (seasons[s] ||= []).push({ id: v.id, source: 'addon', type: 'episode', title: v.title || v.name || `Episode ${v.episode}`, season: s, episode: v.episode ?? null, overview: v.overview || v.description || '', thumb: v.thumbnail || null, released: v.released || null });
      }
      return {
        item,
        seasons: Object.keys(seasons).map(Number).sort((a, b2) => (a === 0 ? 1 : b2 === 0 ? -1 : a - b2)).map((n) => ({ id: `${id}:s${n}`, number: n, title: n === 0 ? 'Specials' : `Season ${n}`, episodes: seasons[n].sort((a, b2) => (a.episode || 0) - (b2.episode || 0)) })),
      };
    } catch {}
  }
  throw new Error('No add-on had details for this title');
}

// Stream add-ons (Torrentio, Comet…) mostly only know IMDb numbers (tt…). A title found through
// another add-on may have a different kind of id (like tmdb:123), so look up its IMDb number too.
const imdbCache = new Map();
async function imdbIdFor(type, baseId) {
  if (/^tt\d+$/.test(baseId)) return baseId;
  if (imdbCache.has(baseId)) return imdbCache.get(baseId);
  let imdb = null;
  try { imdb = (await meta(type === 'movie' ? 'movie' : 'series', baseId)).item.providerIds?.imdb || null; } catch {}
  const t = /^tmdb:(\d+)$/.exec(baseId);
  if (!imdb && t && tmdb.configured()) {
    try { imdb = (await tmdb.detail(type === 'movie' ? 'movie' : 'tv', t[1])).providerIds?.imdb || null; } catch {}
  }
  imdbCache.set(baseId, imdb);
  return imdb;
}

// The same movie or episode written with an IMDb number, if it has another kind of id.
async function imdbVersion(type, id) {
  const ep = type === 'movie' ? null : /^(.+):(\d+):(\d+)$/.exec(id);
  const baseId = ep ? ep[1] : id;
  if (/^tt\d+$/.test(baseId)) return null; // already IMDb
  const imdb = await imdbIdFor(type, baseId);
  return imdb ? (ep ? `${imdb}:${ep[2]}:${ep[3]}` : imdb) : null;
}

// Gathers every stream the add-ons offer for a movie or episode.
export async function streams(type, id) {
  const out = [];
  const alt = await imdbVersion(type, id).catch(() => null);
  const ids = alt ? [alt, id] : [id];
  await Promise.all(addonUrls().map(async (url, ai) => {
    const b = addonBase(url);
    let m;
    try { m = await manifest(b); } catch { return; }
    if (!provides(m, 'stream', type)) return;
    // Ask with each form of the id the add-on understands, until one gives streams.
    const usable = ids.filter((x) => !m.idPrefixes || m.idPrefixes.some((p) => x.startsWith(p)));
    for (const sid of usable) {
    try {
      const r = await getJson(`${b}/stream/${type}/${encodeURIComponent(sid)}.json`, 25000);
      if (!(r.streams || []).length) continue;
      for (const s of r.streams || []) {
        const label = [s.name, s.title || s.description].filter(Boolean).join(' — ');
        if (s.url) out.push({ addon: m.name, label, kind: 'url', url: s.url, headers: s.behaviorHints?.proxyHeaders?.request || null });
        else if (s.infoHash) out.push({ addon: m.name, label, kind: 'torrent', infoHash: s.infoHash.toLowerCase(), fileIdx: s.fileIdx ?? null, sources: s.sources || [], filename: s.behaviorHints?.filename || '' });
      }
      return;
    } catch {}
    }
  }));
  return out;
}
