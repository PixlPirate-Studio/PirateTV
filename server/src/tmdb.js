// TMDB (themoviedb.org): the full story on people and on titles you don't have yet — biography,
// every credit, photos, trailers, cast. Free key: themoviedb.org › Settings › API.
// Works with the short "API Key" or the long "API Read Access Token".
import { getSettings } from './store.js';

const API = 'https://api.themoviedb.org/3';
const IMG = 'https://image.tmdb.org/t/p/';
const cache = new Map();

export function configured() { return !!getSettings().tmdb?.apiKey; }

async function get(path, params = {}) {
  const key = getSettings().tmdb?.apiKey || '';
  if (!key) throw new Error('Add a TMDB key on the server web page (Settings › TMDB)');
  const q = new URLSearchParams({ language: 'en-US', ...params });
  const bearer = key.length > 60;
  if (!bearer) q.set('api_key', key);
  const url = `${API}${path}?${q}`;
  const hit = cache.get(url);
  if (hit && Date.now() - hit.at < 12 * 3600e3) return hit.value;
  const r = await fetch(url, { headers: bearer ? { Authorization: `Bearer ${key}` } : {} });
  if (r.status === 401) throw new Error('TMDB refused the key — check it on the server web page');
  if (!r.ok) throw new Error(`TMDB said ${r.status}`);
  const value = await r.json();
  cache.set(url, { at: Date.now(), value });
  if (cache.size > 2000) cache.delete(cache.keys().next().value);
  return value;
}

let genreNames = null;
async function genres() {
  if (genreNames) return genreNames;
  const [m, t] = await Promise.all([get('/genre/movie/list').catch(() => ({ genres: [] })), get('/genre/tv/list').catch(() => ({ genres: [] }))]);
  genreNames = new Map([...m.genres, ...t.genres].map((g) => [g.id, g.name]));
  return genreNames;
}

const img = (p, size) => (p ? `${IMG}${size}${p}` : null);
const year = (d) => (d ? Number(String(d).slice(0, 4)) || null : null);

/** A TMDB movie/show as a PirateTV item. */
export function toItem(x, kind, names = new Map()) {
  const type = kind === 'tv' || kind === 'series' ? 'series' : 'movie';
  return {
    id: `${type === 'movie' ? 'movie' : 'tv'}:${x.id}`, source: 'tmdb', type,
    title: x.title || x.name, year: year(x.release_date || x.first_air_date), overview: x.overview || '',
    poster: img(x.poster_path, 'w500'), backdrop: img(x.backdrop_path, 'w1280'), thumb: img(x.backdrop_path, 'w780'),
    score: x.vote_count > 0 ? Math.round(x.vote_average * 10) / 10 : null,
    genres: (x.genres ? x.genres.map((g) => g.name) : (x.genre_ids || []).map((g) => names.get(g)).filter(Boolean)),
    providerIds: { tmdb: String(x.id), imdb: x.external_ids?.imdb_id || x.imdb_id || null, tvdb: x.external_ids?.tvdb_id ? String(x.external_ids.tvdb_id) : null },
  };
}

/**
 * A person's full career. `inLibrary(list)` swaps in your own copies of titles you have
 * (so they play), given [{ type, tmdb }].
 */
export async function person(tmdbId, inLibrary = async () => new Map()) {
  const [p, names] = await Promise.all([get(`/person/${tmdbId}`, { append_to_response: 'combined_credits,images' }), genres()]);
  const credits = new Map(); // "movie:123" -> { x, kind, roles: [] }
  const add = (x, role) => {
    if (x.media_type === 'tv' && (x.genre_ids || []).some((g) => g === 10767 || g === 10763)) return; // talk shows and news
    const key = `${x.media_type}:${x.id}`;
    const e = credits.get(key) || { x, kind: x.media_type, roles: [] };
    if (role && !e.roles.includes(role)) e.roles.push(role);
    credits.set(key, e);
  };
  for (const c of p.combined_credits?.cast || []) add(c, c.character ? `as ${c.character}` : 'Actor');
  for (const c of p.combined_credits?.crew || []) add(c, c.job);
  const list = [...credits.values()];
  const mine = await inLibrary(list.map((e) => ({ type: e.kind === 'tv' ? 'series' : 'movie', tmdb: String(e.x.id) })));
  const toCredit = (e) => {
    const own = mine.get(`${e.kind === 'tv' ? 'series' : 'movie'}:${e.x.id}`);
    return { ...(own || toItem(e.x, e.kind, names)), role: e.roles.slice(0, 2).join(', ') || null, inLibrary: !!own };
  };
  const date = (e) => e.x.release_date || e.x.first_air_date || '';
  const filmography = list.filter((e) => date(e)).sort((a, b) => date(b).localeCompare(date(a))).map(toCredit);
  const knownFor = [...list].filter((e) => e.x.poster_path).sort((a, b) => (b.x.vote_count || 0) - (a.x.vote_count || 0)).slice(0, 16).map(toCredit);
  const jobs = new Set();
  if ((p.combined_credits?.cast || []).length) jobs.add('Actor');
  for (const c of p.combined_credits?.crew || []) jobs.add(c.job === 'Executive Producer' ? 'Producer' : c.job);
  const main = p.known_for_department === 'Directing' ? 'Director' : p.known_for_department === 'Writing' ? 'Writer' : p.known_for_department === 'Acting' ? 'Actor' : null;
  const departments = [...new Set([main, ...['Actor', 'Director', 'Producer', 'Writer', 'Screenplay', 'Creator'].filter((j) => jobs.has(j))].filter(Boolean))].slice(0, 3);
  const years = filmography.map((i) => i.year).filter(Boolean);
  return {
    id: `tmdb:${tmdbId}`, name: p.name, overview: p.biography || '',
    photo: img(p.profile_path, 'h632'), born: p.birthday || null, died: p.deathday || null, birthplace: p.place_of_birth || null,
    departments, credits: filmography.length, since: years.length ? Math.min(...years) : null,
    knownFor, items: filmography, inLibraryCount: filmography.filter((i) => i.inLibrary).length,
    photos: (p.images?.profiles || []).slice(0, 30).map((x) => img(x.file_path, 'h632')),
  };
}

/** Details for a title you might not have: everything the details page needs. */
export async function detail(kind, id) {
  const tv = kind === 'tv';
  const x = await get(`/${tv ? 'tv' : 'movie'}/${id}`, { append_to_response: `${tv ? 'aggregate_credits,content_ratings' : 'credits,release_dates'},videos,external_ids,recommendations` });
  const item = toItem(x, tv ? 'tv' : 'movie');
  item.tagline = x.tagline || null;
  item.runtimeMin = tv ? (x.episode_run_time?.[0] || null) : x.runtime || null;
  item.childCount = tv ? x.number_of_seasons : null;
  item.rating = tv
    ? x.content_ratings?.results?.find((r) => r.iso_3166_1 === 'US')?.rating || null
    : x.release_dates?.results?.find((r) => r.iso_3166_1 === 'US')?.release_dates?.find((d) => d.certification)?.certification || null;
  const vids = (x.videos?.results || []).filter((v) => v.site === 'YouTube');
  const trailer = vids.find((v) => v.type === 'Trailer' && v.official) || vids.find((v) => v.type === 'Trailer') || vids.find((v) => v.type === 'Teaser');
  item.hasTrailer = !!trailer;
  item.trailerYt = trailer?.key || null;
  const credits = tv ? x.aggregate_credits : x.credits;
  const cast = (credits?.cast || []).slice(0, 20).map((c) => ({ id: `tmdb:${c.id}`, name: c.name, role: c.character || c.roles?.[0]?.character || '', photo: img(c.profile_path, 'w300') }));
  const crewJobs = tv ? null : ['Director', 'Screenplay', 'Writer', 'Story', 'Novel'];
  const crewSrc = tv ? (x.created_by || []).map((c) => ({ ...c, job: 'Creator' })) : (credits?.crew || []).filter((c) => crewJobs.includes(c.job));
  const seen = new Set();
  const crew = crewSrc.filter((c) => (seen.has(c.id) ? false : seen.add(c.id))).slice(0, 12)
    .map((c) => ({ id: `tmdb:${c.id}`, name: c.name, role: c.job === 'Screenplay' || c.job === 'Story' || c.job === 'Novel' ? 'Writer' : c.job, photo: img(c.profile_path, 'w300') }));
  const names = await genres();
  return {
    item, cast, crew,
    directors: crew.filter((c) => c.role === 'Director').map((c) => c.name),
    studios: (x.production_companies || x.networks || []).map((s) => s.name),
    similar: (x.recommendations?.results || []).slice(0, 16).map((r) => toItem(r, tv ? 'tv' : 'movie', names)),
    seasons: [],
  };
}

/**
 * What people who watched this also watched (TMDB's recommendations, then its "similar"),
 * best first, as [{ type: "movie" | "series", tmdb: "123" }].
 */
export async function recommendations(type, id) {
  const kind = type === 'series' ? 'tv' : 'movie';
  const pages = await Promise.all([
    get(`/${kind}/${id}/recommendations`, { page: 1 }).catch(() => ({ results: [] })),
    get(`/${kind}/${id}/recommendations`, { page: 2 }).catch(() => ({ results: [] })),
    get(`/${kind}/${id}/similar`, { page: 1 }).catch(() => ({ results: [] })),
  ]);
  const seen = new Set();
  const out = [];
  for (const x of pages.flatMap((p) => p.results || [])) {
    if (seen.has(x.id)) continue;
    seen.add(x.id);
    out.push({ type, tmdb: String(x.id) });
  }
  return out;
}

// Movies coming to theaters soon (for the poster frame's "Coming Soon" posters).
export async function upcoming() {
  const names = await genres();
  const r = await get('/movie/upcoming', { region: 'US' });
  return (r.results || []).filter((x) => x.poster_path).map((x) => ({ ...toItem(x, 'movie', names), poster: img(x.poster_path, 'w780'), backdrop: img(x.backdrop_path, 'w1280'), release: x.release_date || null }));
}

/** TMDB's id for an IMDb id (tt…), for movies or shows. */
export async function findByImdb(imdb, kind = 'movie') {
  const r = await get(`/find/${imdb}`, { external_source: 'imdb_id' });
  const hit = (kind === 'movie' ? r.movie_results : r.tv_results)?.[0] || r.movie_results?.[0] || r.tv_results?.[0]
    || (r.tv_episode_results?.[0] && { id: r.tv_episode_results[0].show_id });
  return hit?.id ? String(hit.id) : null;
}

/** A show's next episode to air (TMDB), or null. */
export async function nextEpisode(tvId) {
  const r = await get(`/tv/${tvId}`);
  const n = r.next_episode_to_air;
  if (!n?.air_date) return null;
  return { date: n.air_date, season: n.season_number, episode: n.episode_number, title: n.name || null, still: img(n.still_path, 'w780') };
}
