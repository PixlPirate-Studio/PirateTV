// Jellyfin bridge: your movies, shows, music and watch progress come from Jellyfin.
// The Apple TV only talks to PirateTV; the Jellyfin key stays on the server.
import crypto from 'node:crypto';
import { Readable } from 'node:stream';
import { getSettings, saveSettings, getState, saveState, base } from './store.js';
import * as subs from './subtitles.js';
import * as intros from './intros.js';
import * as ratings from './ratings.js';
import * as trakt from './trakt.js';
import * as tmdb from './tmdb.js';
import * as profiles from './profiles.js';

const DEVICE_ID = 'piratetv-' + crypto.createHash('sha1').update('piratetv').digest('hex').slice(0, 8);

function cfg() { return getSettings().jellyfin; }
export function configured() { const c = cfg(); return !!(c.url && c.apiKey); }
// For other parts of PirateTV that talk to Jellyfin directly (like ffmpeg reading a video).
export function connection() { return { url: base(cfg().url), auth: authHeader() }; }

function authHeader() {
  return `MediaBrowser Client="PirateTV", Device="PirateTV Server", DeviceId="${DEVICE_ID}", Version="0.1.0", Token="${cfg().apiKey}"`;
}

export async function jf(pathAndQuery, opts = {}) {
  let res;
  // Jellyfin answers 503 ("not ready") while it's starting up or updating, and sometimes when it's
  // very busy (a library scan). Wait a moment and ask again before giving up.
  for (let attempt = 0; attempt < 4; attempt++) {
    res = await fetch(base(cfg().url) + pathAndQuery, {
      ...opts,
      headers: { Authorization: authHeader(), 'Content-Type': 'application/json', ...(opts.headers || {}) },
    });
    if (![502, 503, 504].includes(res.status)) break;
    await new Promise((r) => setTimeout(r, 1500 * (attempt + 1)));
  }
  if (res.status === 503) throw new Error("Jellyfin isn't ready (it's starting up, updating or very busy). Give it a minute and try again.");
  if (!res.ok) throw new Error(`Jellyfin said ${res.status} for ${pathAndQuery.split('?')[0]}`);
  const type = res.headers.get('content-type') || '';
  return type.includes('json') ? res.json() : res.text();
}

// Picks the Jellyfin user: the saved one, else the first administrator.
let cachedUser = '';
export async function userId() {
  // A profile watching (see profiles.js): its own Jellyfin user.
  const prof = profiles.current();
  if (prof?.jfUserId) return prof.jfUserId;
  return baseUserId();
}

// The Jellyfin user behind a profile ("main" is the main one).
export async function userIdFor(profileId) {
  if (!profileId || profileId === 'main') return baseUserId();
  return profiles.find(profileId)?.jfUserId || null;
}

async function baseUserId() {
  if (cfg().userId) return cfg().userId;
  if (cachedUser) return cachedUser;
  const users = await jf('/Users');
  const admin = users.find((u) => u.Policy?.IsAdministrator) || users[0];
  if (!admin) throw new Error('No Jellyfin users found');
  cachedUser = admin.Id;
  saveSettings({ jellyfin: { userId: admin.Id } });
  return admin.Id;
}

const FIELDS = 'Overview,ProviderIds,Genres,OfficialRating,CommunityRating,ProductionYear,RunTimeTicks,UserData,ParentBackdropImageTags,ImageTags,BackdropImageTags,SeriesId,ChildCount,RemoteTrailers,LocalTrailerCount,Taglines,PremiereDate,DateCreated,DateLastMediaAdded';

export function normalize(i) {
  const backdropId = i.BackdropImageTags?.length ? i.Id : (i.ParentBackdropItemId || i.SeriesId || null);
  // Jellyfin forgets where you stopped if it's in the first few minutes, so PirateTV keeps its own note too.
  const mine = !i.UserData?.PlaybackPositionTicks ? localPosition(i.Id) : 0;
  const pct = i.UserData?.PlayedPercentage || (mine && i.RunTimeTicks ? (mine * 1e7 / i.RunTimeTicks) * 100 : 0);
  return {
    id: i.Id,
    source: 'jellyfin',
    type: ({ Movie: 'movie', Series: 'series', Episode: 'episode', Season: 'season', MusicAlbum: 'album', Audio: 'track', MusicArtist: 'artist', Playlist: 'playlist' })[i.Type] || String(i.Type || '').toLowerCase(),
    title: i.Name,
    seriesTitle: i.SeriesName || null,
    seriesId: i.SeriesId || null,
    season: i.ParentIndexNumber ?? null,
    episode: i.IndexNumber ?? null,
    overview: i.Overview || '',
    year: i.ProductionYear || null,
    rating: i.OfficialRating || null,
    score: i.CommunityRating || null,
    critic: i.CriticRating ?? null,
    genres: i.Genres || [],
    runtimeMin: i.RunTimeTicks ? Math.round(i.RunTimeTicks / 600000000) : null,
    childCount: i.ChildCount ?? null, // seasons, for shows
    progress: pct ? Math.round(pct) / 100 : 0,
    positionTicks: i.UserData?.PlaybackPositionTicks || Math.round(mine * 1e7),
    played: !!i.UserData?.Played,
    favorite: !!i.UserData?.IsFavorite,
    hasTrailer: !!(i.LocalTrailerCount || (i.RemoteTrailers || []).length),
    tagline: (i.Taglines || [])[0] || null,
    artist: i.AlbumArtist || (i.Artists || [])[0] || null,
    providerIds: { imdb: i.ProviderIds?.Imdb || null, tmdb: i.ProviderIds?.Tmdb || null, tvdb: i.ProviderIds?.Tvdb || null },
    poster: i.ImageTags?.Primary ? `/api/jf/image/${i.Id}/Primary` : (i.SeriesId ? `/api/jf/image/${i.SeriesId}/Primary` : (i.AlbumId ? `/api/jf/image/${i.AlbumId}/Primary` : null)),
    thumb: i.ImageTags?.Thumb ? `/api/jf/image/${i.Id}/Thumb` : (i.ImageTags?.Primary && i.Type === 'Episode' ? `/api/jf/image/${i.Id}/Primary` : (backdropId ? `/api/jf/image/${backdropId}/Backdrop` : null)),
    backdrop: backdropId ? `/api/jf/image/${backdropId}/Backdrop` : null,
    logo: i.ImageTags?.Logo ? `/api/jf/image/${i.Id}/Logo` : (i.ParentLogoImageTag && i.ParentLogoItemId ? `/api/jf/image/${i.ParentLogoItemId}/Logo` : null),
    badges: badgesFor(i),
  };
}

// Little labels on tiles, like Netflix's "Recently Added" and "New Episodes".
const DAY = 86400e3;
function badgesFor(i) {
  const age = (d) => (d ? Date.now() - Date.parse(d) : Infinity);
  if (i.UserData?.Played) return [];
  if (i.Type === 'Movie' && age(i.DateCreated) < 21 * DAY) return ['Recently Added'];
  if (i.Type === 'Series') {
    if (age(i.DateCreated) < 21 * DAY) return ['Recently Added'];
    if (age(i.DateLastMediaAdded) < 14 * DAY) return ['New Episodes'];
  }
  if (i.Type === 'Episode' && age(i.DateCreated) < 14 * DAY) return ['New Episode'];
  return [];
}

// "#3 in Movies" on anything that's in one of the Top 10 rows.
export function addRankBadges(list, ranks = {}) {
  return list.map((i) => {
    const rank = ranks[i.id];
    if (!rank || (i.badges || []).includes(rank)) return i;
    return { ...i, badges: [...(i.badges || []), rank] };
  });
}

async function items(query) {
  const u = await userId();
  const r = await jf(`/Users/${u}/Items?${query}&Fields=${FIELDS}&EnableImageTypes=Primary,Backdrop,Thumb,Logo`);
  return (r.Items || []).map(normalize);
}

function hiddenSet() { return new Set(getState().hiddenItems.map((h) => h.id)); }
export function notHidden(list) {
  const h = hiddenSet();
  return list.filter((i) => !h.has(i.id) && !(i.seriesId && h.has(i.seriesId)));
}

// Your Jellyfin libraries, and whether each one shows in the app.
const viewsCache = new Map(); // Jellyfin user -> { at, value }
export async function libraries() {
  const u = await userId();
  // Every row asks which libraries exist, so remember the answer for a couple of minutes.
  let v = viewsCache.get(u);
  if (!v || Date.now() - v.at > 120e3) { v = { at: Date.now(), value: await jf(`/Users/${u}/Views`) }; viewsCache.set(u, v); }
  const r = v.value;
  const hidden = new Set(getState().hiddenLibraries);
  // Music and live TV come from PirateTV itself, so those Jellyfin libraries are left out.
  return (r.Items || [])
    .filter((v) => !['music', 'livetv', 'playlists'].includes(v.CollectionType))
    .map((v) => ({ id: v.Id, name: v.Name, type: v.CollectionType || 'mixed', hidden: hidden.has(v.Id), image: v.ImageTags?.Primary ? `/api/jf/image/${v.Id}/Primary` : null }));
}

export async function homeRows() {
  if (!configured()) return { billboard: [], rows: [] };
  const u = await userId();
  const q = `Fields=${FIELDS}&EnableImageTypes=Primary,Backdrop,Thumb,Logo`;
  const safe = (p) => p.catch((e) => { console.warn('Jellyfin:', e.message); return []; });
  const libs = (await safe(libraries())).filter((l) => !l.hidden);
  const videoLibs = libs.filter((l) => ['movies', 'tvshows', 'mixed', 'homevideos'].includes(l.type));
  const [resume, nextUp, perLib, featured] = await Promise.all([
    safe(jf(`/Users/${u}/Items/Resume?Limit=20&MediaTypes=Video&${q}`).then((r) => withLocalResume(r.Items.map(normalize)))),
    safe(jf(`/Shows/NextUp?UserId=${u}&Limit=20&${q}`).then((r) => r.Items.map(normalize))),
    Promise.all(libs.map((l) => safe(jf(`/Users/${u}/Items/Latest?ParentId=${l.id}&Limit=24&GroupItems=true&${q}`).then((r) => ({ lib: l, items: r.map(normalize) }))))),
    Promise.all(videoLibs.map((l) => safe(items(`ParentId=${l.id}&IncludeItemTypes=Movie,Series&Recursive=true&SortBy=Random&HasOverview=true&ImageTypes=Backdrop&Limit=3`)))),
  ]);
  const seen = new Set(resume.map((i) => i.id));
  const rows = [
    { id: 'continue', title: 'Continue Watching', style: 'wide', items: notHidden(resume) },
    { id: 'nextup', title: 'Next Up', style: 'wide', items: notHidden(nextUp.filter((i) => !seen.has(i.id))) },
    ...perLib.filter((x) => x && x.items).map(({ lib, items: list }) => ({
      id: 'lib:' + lib.id, libraryId: lib.id,
      title: `New in ${lib.name}`,
      style: lib.type === 'music' ? 'square' : 'poster',
      items: notHidden(list),
    })),
  ].filter((r) => r.items.length);
  const billboard = notHidden(featured.flat()).sort(() => Math.random() - 0.5).slice(0, 6);
  return { billboard, rows };
}

// ---- Netflix-style browsing ------------------------------------------------
// Rows like Netflix: Continue Watching, My List, New, Top 10, Because You Watched…, genre rows, Watch It Again.

const TYPES = { home: 'Movie,Series', movies: 'Movie', shows: 'Series' };
// Pages are built ahead of time and kept ready. When a copy gets old, you still get it
// instantly and a fresh one is built in the background for next time. When something you
// did changes a page (finished watching, hid a title, added to My List), the next request
// waits for the rebuilt copy so it's never out of date.
const cache = new Map(); // key -> { at, value, fn, ms, dirty, pending }
function rebuild(key, entry) {
  if (!entry.pending) {
    entry.pending = entry.fn().then((value) => {
      Object.assign(entry, { value, at: Date.now(), dirty: false, has: true });
      return value;
    }).finally(() => { entry.pending = null; });
    entry.pending.catch((e) => console.warn(`Couldn't rebuild ${key}:`, e.message));
  }
  return entry.pending;
}
async function cached(key, ms, fn) {
  key = `${profiles.key()}|${key}`; // each profile has its own pages
  let entry = cache.get(key);
  if (!entry) { entry = { at: 0, fn, ms, dirty: false, has: false, pending: null }; cache.set(key, entry); }
  entry.fn = fn; entry.ms = ms;
  if (!entry.has || entry.dirty) return rebuild(key, entry);
  if (Date.now() - entry.at > ms) rebuild(key, entry).catch(() => {});
  return entry.value;
}
export function clearBrowseCache() {
  for (const [key, entry] of cache) {
    entry.dirty = true;
    // Start rebuilding the main pages right away, so they're ready when you get back to them.
    if (key.includes('|browse:') || key.includes('|banner:')) rebuild(key, entry).catch(() => {});
  }
}
// Builds Home, Shows and Movies when the server starts and keeps them ready.
export function keepPagesWarm() {
  if (!configured()) return;
  const warm = () => { for (const k of ['home', 'shows', 'movies']) browse(k).catch(() => {}); };
  setTimeout(warm, 3000);
  setInterval(warm, 4 * 60e3).unref();
}
const shuffle = (a) => a.map((x) => [Math.random(), x]).sort((p, q) => p[0] - q[0]).map((p) => p[1]);
const safe = (p) => p.catch((e) => { console.warn('Jellyfin:', e.message); return []; });

// Runs a query only across the libraries you haven't hidden from PirateTV.
async function inLibs(query, limit) {
  const libs = await libraries();
  const visible = libs.filter((l) => !l.hidden && ['movies', 'tvshows', 'mixed', 'homevideos'].includes(l.type));
  if (!libs.some((l) => l.hidden)) return notHidden(await items(`${query}&Recursive=true&Limit=${limit}`));
  const parts = await Promise.all(visible.map((l) => safe(items(`${query}&ParentId=${l.id}&Recursive=true&Limit=${limit}`))));
  const seen = new Set();
  return notHidden(parts.flat().filter((i) => (seen.has(i.id) ? false : seen.add(i.id)))).slice(0, limit);
}

// Turns any episodes in a list into their show, and drops repeats (same item, or the same
// title and year sitting in two libraries).
// "FROM", "From (2022)" and "FROM " are the same show: Jellyfin can list one show more than once
// (two libraries, or split folders). These compare names so a title only ever appears once.
const sameName = (t) => String(t || '').toLowerCase().replace(/\(\d{4}\)/g, '').replace(/[^a-z0-9]/g, '');
function oncePerTitle(list) {
  const seen = new Set();
  return list.filter((i) => {
    const k = `${i.type}|${sameName(i.title)}` + (i.type === 'movie' ? `|${i.year || ''}` : '');
    if (seen.has(k) || seen.has(i.id)) return false;
    seen.add(k); seen.add(i.id);
    return true;
  });
}

async function showsNotEpisodes(list) {
  const seriesIds = [...new Set(list.filter((i) => i.type === 'episode' && i.seriesId).map((i) => i.seriesId))];
  const shows = new Map();
  if (seriesIds.length) {
    for (const sh of await items(`Ids=${seriesIds.join(',')}`)) shows.set(sh.id, sh);
  }
  const seen = new Set();
  const out = [];
  for (const i of list) {
    const it = i.type === 'episode' ? shows.get(i.seriesId) : i;
    if (!it) continue;
    const key = it.id;
    const twin = `${sameName(it.title)}|${it.type === 'movie' ? it.year || '' : ''}|${it.type}`;
    if (seen.has(key) || seen.has(twin)) continue;
    seen.add(key); seen.add(twin);
    out.push(it);
  }
  return notHidden(out);
}

// An actor's page: photo, bio, and everything they're in that's in your library.
// Your library's copies of titles, keyed "movie:<tmdb id>" / "series:<tmdb id>".
export async function libraryByTmdb(list) {
  const found = await findByIds(list);
  const out = new Map();
  for (const i of found) if (i.providerIds?.tmdb) out.set(`${i.type}:${i.providerIds.tmdb}`, i);
  return out;
}

export async function personTmdbId(id) {
  const u = await userId();
  const p = await jf(`/Users/${u}/Items/${id}?Fields=ProviderIds`);
  return p.ProviderIds?.Tmdb || null;
}

export async function person(id) {
  const u = await userId();
  const p = await jf(`/Users/${u}/Items/${id}?Fields=Overview,ProductionLocations`);
  // Everything they're in from your library, with the part they played or their job.
  const raw = (await jf(`/Users/${u}/Items?PersonIds=${id}&IncludeItemTypes=Movie,Series,Episode&Recursive=true&SortBy=PremiereDate,ProductionYear&SortOrder=Descending&Limit=300&Fields=${FIELDS},People&EnableImageTypes=Primary,Backdrop,Thumb,Logo`)).Items || [];
  const roles = new Map(); // item (or its show) -> "as Vance" / "Director"
  const jobs = new Set();
  for (const it of raw) {
    for (const x of (it.People || []).filter((x) => x.Id === id)) {
      jobs.add(x.Type);
      const key = it.Type === 'Episode' ? it.SeriesId : it.Id;
      if (!roles.has(key)) roles.set(key, x.Type === 'Actor' || x.Type === 'GuestStar' ? (x.Role ? `as ${x.Role}` : 'Actor') : x.Type);
    }
  }
  const credits = (await showsNotEpisodes(notHidden(raw.map(normalize)))).map((i) => ({ ...i, role: roles.get(i.id) || null }));
  const order = ['Actor', 'Director', 'Writer', 'Producer', 'Composer', 'GuestStar'];
  const departments = order.filter((t) => jobs.has(t)).map((t) => (t === 'GuestStar' ? 'Actor' : t)).filter((v, k, a) => a.indexOf(v) === k);
  const years = credits.map((i) => i.year).filter(Boolean);
  // "Known For": their best-rated titles you have.
  const knownFor = [...credits].sort((a, b) => (b.score || 0) - (a.score || 0)).slice(0, 12);
  return {
    id, name: p.Name, overview: p.Overview || '',
    photo: p.ImageTags?.Primary ? `/api/jf/image/${id}/Primary` : null,
    born: p.PremiereDate || null, died: p.EndDate || null, birthplace: (p.ProductionLocations || [])[0] || null,
    departments: departments.length ? departments : ['Actor'],
    credits: credits.length, since: years.length ? Math.min(...years) : null,
    knownFor, items: credits,
  };
}

export async function allGenres(kind = 'home') {
  return cached(`genres:${kind}`, 10 * 60e3, async () => {
    const u = await userId();
    const r = await jf(`/Genres?UserId=${u}&IncludeItemTypes=${TYPES[kind] || TYPES.home}&Recursive=true&SortBy=SortName`);
    return (r.Items || []).map((g) => g.Name);
  });
}

export async function myList(kind = 'home', limit = 80) {
  return inLibs(`IncludeItemTypes=${TYPES[kind] || TYPES.home}&Filters=IsFavorite&SortBy=DateCreated&SortOrder=Descending`, limit);
}

// The big banner. source: mix | movies | shows | mylist | new | genre
export async function banner(prefs = {}, kind = 'home') {
  if (!configured()) return [];
  const src = prefs.bannerSource || 'mix';
  return cached(`banner:${kind}:${src}:${prefs.bannerGenre || ''}`, 5 * 60e3, () => buildBanner(src, prefs, kind));
}
async function buildBanner(src, prefs, kind) {
  let type = TYPES[kind] || TYPES.home;
  if (kind === 'home' && src === 'movies') type = 'Movie';
  if (kind === 'home' && src === 'shows') type = 'Series';
  let q = `IncludeItemTypes=${type}&HasOverview=true&ImageTypes=Backdrop`;
  if (src === 'mylist') q += '&Filters=IsFavorite&SortBy=Random';
  else if (src === 'new') q += '&SortBy=DateCreated&SortOrder=Descending';
  else if (src === 'genre' && prefs.bannerGenre) q += `&Genres=${encodeURIComponent(prefs.bannerGenre)}&SortBy=Random`;
  else q += '&SortBy=Random';
  let list = await safe(inLibs(q, 8));
  if (!list.length && src !== 'mix') list = await safe(inLibs(`IncludeItemTypes=${type}&HasOverview=true&ImageTypes=Backdrop&SortBy=Random`, 8));
  return (await safe(showsNotEpisodes(list))).slice(0, 7);
}

export async function browse(kind = 'home') {
  if (!configured()) return { rows: [] };
  return cached(`browse:${kind}`, 3 * 60e3, async () => {
    const u = await userId();
    const type = TYPES[kind] || TYPES.home;
    const q = `Fields=${FIELDS}&EnableImageTypes=Primary,Backdrop,Thumb,Logo`;
    const word = kind === 'movies' ? 'Movies' : kind === 'shows' ? 'TV Shows' : '';
    const [genreList, lastPlayed] = await Promise.all([safe(allGenres(kind)), safe(inLibs(`IncludeItemTypes=${kind === 'shows' ? 'Episode' : kind === 'movies' ? 'Movie' : 'Movie,Episode'}&Filters=IsPlayed&SortBy=DatePlayed&SortOrder=Descending`, 15))]);
    const genres = shuffle(genreList);
    // The last two different things you watched each get a "Because You Watched" row.
    const anchors = [];
    for (const a of lastPlayed) {
      const id = a.type === 'episode' ? a.seriesId : a.id;
      if (id && !anchors.some((x) => x.id === id)) anchors.push({ id, title: a.type === 'episode' ? a.seriesTitle : a.title });
      if (anchors.length === 2) break;
    }
    const anchorId = anchors[0]?.id || null;
    const anchorTitle = anchors[0]?.title || null;

    const [resume, nextUp, mine, fresh, top, topShows, because, again, acclaimed, ...genreRows] = await Promise.all([
      kind === 'shows' ? [] : safe(jf(`/Users/${u}/Items/Resume?Limit=20&MediaTypes=Video&${q}`).then((r) => withLocalResume(r.Items.map(normalize), kind)).then((l) => notHidden(l).filter((i) => kind !== 'movies' || i.type === 'movie'))),
      kind === 'movies' ? [] : safe(jf(`/Shows/NextUp?UserId=${u}&Limit=20&${q}`).then((r) => notHidden(r.Items.map(normalize)))),
      safe(myList(kind, 30)),
      safe(inLibs(`IncludeItemTypes=${type}&Filters=IsUnplayed&SortBy=DateCreated&SortOrder=Descending`, 24)),
      safe(topTen(kind === 'shows' ? 'series' : 'movie')),
      kind === 'home' ? safe(topTen('series')) : [],
      anchorId ? safe(similarTo(anchorId, kind)) : [],
      safe(inLibs(`IncludeItemTypes=${type}&Filters=IsPlayed&SortBy=DatePlayed&SortOrder=Descending`, 20)),
      safe(inLibs(`IncludeItemTypes=${type}&SortBy=CriticRating&SortOrder=Descending&MinCriticRating=80`, 20)),
      ...genres.slice(0, 8).map((g) => safe(inLibs(`IncludeItemTypes=${type}&Genres=${encodeURIComponent(g)}&SortBy=Random`, 20)).then((list) => ({ g, list }))),
    ]);
    // Suggestions show the show, not each episode (and never the same title twice).
    const [[freshS, becauseS, againS, acclaimedS, topS], genreRowsS] = await Promise.all([
      Promise.all([fresh, because, again, acclaimed, top].map((l) => safe(showsNotEpisodes(l)))),
      Promise.all(genreRows.map(async (x) => x && ({ g: x.g, list: await safe(showsNotEpisodes(x.list)) }))),
    ]);
    const resumeIds = new Set(resume.map((i) => i.id));
    const gRow = (x) => x && x.list.length >= 5 ? { id: 'genre:' + x.g, title: word ? `${x.g} ${word}` : x.g, genre: x.g, style: 'wide', items: x.list } : null;
    const rows = [
      { id: 'continue', title: 'Continue Watching', style: 'wide', items: resume },
      { id: 'nextup', title: 'Next Up', style: 'wide', items: nextUp.filter((i) => !resumeIds.has(i.id)) },
      { id: 'mylist', title: 'My List', style: 'wide', items: mine },
      { id: 'new', title: kind === 'home' ? 'New on PirateTV' : `New ${word}`, style: 'wide', items: freshS },
      kind === 'home' ? { id: 'top-shows', title: 'Top 10 TV Shows in Your Library', style: 'top10', items: topShows.slice(0, 10) } : { id: 'top', title: `Top 10 ${word} in Your Library`, style: 'top10', items: topS.slice(0, 10) },
      anchorTitle ? { id: 'because', title: `Because You Watched ${anchorTitle}`, style: 'wide', items: becauseS } : null,
      anchors[1] ? { id: 'because2', title: `Because You Watched ${anchors[1].title}`, style: 'wide', items: await safe(similarTo(anchors[1].id, kind)) } : null,
      gRow(genreRowsS[0]), gRow(genreRowsS[1]),
      kind === 'home' ? { id: 'top-movies', title: 'Top 10 Movies in Your Library', style: 'top10', items: topS.slice(0, 10) } : null,
      gRow(genreRowsS[2]),
      { id: 'again', title: 'Watch It Again', style: 'wide', items: againS },
      gRow(genreRowsS[3]), gRow(genreRowsS[4]),
      { id: 'acclaimed', title: 'Critically Acclaimed', style: 'wide', items: acclaimedS },
      gRow(genreRowsS[5]), gRow(genreRowsS[6]), gRow(genreRowsS[7]),
      kind === 'movies' ? { id: 'collections', title: 'Collections', style: 'poster', items: shuffle(await collectionList().catch(() => [])).slice(0, 20) } : null,
    ].filter((r) => r && r.items.length);
    // Netflix-style rows: posters that open up into a wide picture when you land on them.
    for (const r of rows) if (!['continue', 'nextup'].includes(r.id) && r.style === 'wide') r.style = 'expand';
    const ranks = {};
    const topMovies = kind === 'shows' ? [] : topS.slice(0, 10);
    const topTv = kind === 'home' ? topShows.slice(0, 10) : kind === 'shows' ? topS.slice(0, 10) : [];
    topMovies.forEach((i, n) => { if (i.type === 'movie') ranks[i.id] = `#${n + 1} in Movies`; });
    topTv.forEach((i, n) => { if (i.type === 'series') ranks[i.id] = `#${n + 1} in TV Shows`; });
    for (const r of rows) r.items = addRankBadges(r.items, ranks);
    return { rows, ranks };
  });
}

export async function refreshLibrary(id) {
  if (id) await jf(`/Items/${id}/Refresh?Recursive=true&MetadataRefreshMode=Default&ImageRefreshMode=Default`, { method: 'POST' });
  else await jf('/Library/Refresh', { method: 'POST' });
}

// A "parent" can also be a studio ("studio:Pixar"): everything that studio made.
const studioIds = new Map();
async function parentFilter(parentId) {
  if (!parentId) return '';
  if (!parentId.startsWith('studio:')) return `&ParentId=${parentId}`;
  const name = parentId.slice(7);
  if (!studioIds.has(name)) {
    const r = await jf(`/Studios?SearchTerm=${encodeURIComponent(name)}&Limit=20`).catch(() => ({ Items: [] }));
    studioIds.set(name, (r.Items || []).find((x) => String(x.Name).toLowerCase() === name.toLowerCase())?.Id || '');
  }
  const id = studioIds.get(name);
  return id ? `&StudioIds=${id}` : `&Studios=${encodeURIComponent(name)}`;
}

export async function library(kind, { start = 0, limit = 60, sort = 'SortName', parentId = '', genre = '', unwatched = false, order: dir = '' } = {}) {
  const type = { movies: 'Movie', shows: 'Series' }[kind] || 'Movie,Series';
  const order = dir === 'asc' ? 'Ascending' : dir === 'desc' ? 'Descending' : sort === 'SortName' ? 'Ascending' : 'Descending';
  const extra = (await parentFilter(parentId)) + (genre ? `&Genres=${encodeURIComponent(genre)}` : '') + (unwatched ? '&IsPlayed=false' : '');
  return notHidden(await items(`IncludeItemTypes=${type}&Recursive=true&SortBy=${sort}&SortOrder=${order}&StartIndex=${start}&Limit=${limit}${extra}`));
}

// Where each letter starts in the A–Z list (for the jump-to-letter bar).
export function letterIndex(names) {
  const out = {};
  names.forEach((n, i) => {
    const c = String(n || '').trim().charAt(0).toUpperCase();
    const k = /[A-Z]/.test(c) ? c : '#';
    if (out[k] == null) out[k] = i;
  });
  return out;
}
export async function libraryLetters(kind, { parentId = '', genre = '', unwatched = false } = {}) {
  const type = { movies: 'Movie', shows: 'Series' }[kind] || 'Movie,Series';
  const extra = (await parentFilter(parentId)) + (genre ? `&Genres=${encodeURIComponent(genre)}` : '') + (unwatched ? '&IsPlayed=false' : '');
  const u = await userId();
  const r = await jf(`/Users/${u}/Items?IncludeItemTypes=${type}&Recursive=true&SortBy=SortName&SortOrder=Ascending&Fields=SortName&EnableImages=false&EnableUserData=false${extra}`);
  return letterIndex((r.Items || []).map((i) => i.SortName || i.Name));
}

export async function genres(kind) {
  const type = kind === 'shows' ? 'Series' : 'Movie';
  const u = await userId();
  const r = await jf(`/Genres?UserId=${u}&IncludeItemTypes=${type}&Recursive=true`);
  return (r.Items || []).map((g) => g.Name);
}

export async function byGenre(kind, genre, limit = 30) {
  const type = kind === 'shows' ? 'Series' : 'Movie';
  return notHidden(await items(`IncludeItemTypes=${type}&Recursive=true&Genres=${encodeURIComponent(genre)}&SortBy=Random&Limit=${limit}`));
}

let recentPicks = [];

// A picture for each genre (a backdrop from a random title in it), for the genre tiles.
export async function genreArt(kind = 'home') {
  return cached(`genreart:${kind}`, 60 * 60e3, async () => {
    const list = (await allGenres(kind)).slice(0, 40);
    const type = TYPES[kind] || TYPES.home;
    const out = [];
    for (let i = 0; i < list.length; i += 8) {
      out.push(...await Promise.all(list.slice(i, i + 8).map(async (g) => {
        const [x] = await safe(inLibs(`IncludeItemTypes=${type}&Genres=${encodeURIComponent(g)}&ImageTypes=Backdrop&SortBy=Random`, 1));
        return { genre: g, backdrop: x?.backdrop || null, title: x?.title || null };
      })));
    }
    return out;
  });
}

// The dice: something random to watch, optionally from one genre.
// kind: movie | series | any. For a show, it picks the next episode you haven't seen.
export async function random({ kind = 'any', genre = '', unwatched = false, decade = '', maxMin = 0, together = [] } = {}) {
  const type = kind === 'movie' ? 'Movie' : kind === 'series' ? 'Series' : 'Movie,Series';
  // Watching together means nobody's seen it, you included.
  if (together.length) unwatched = true;
  let q = `IncludeItemTypes=${type}&SortBy=Random`;
  if (unwatched) q += '&Filters=IsUnplayed';
  if (decade) {
    const from = decade === 'older' ? 1900 : Number(decade);
    const to = decade === 'older' ? 1969 : from + 9;
    if (from) q += `&Years=${Array.from({ length: to - from + 1 }, (_, i) => from + i).join(',')}`;
  }
  const g = genre ? `&Genres=${encodeURIComponent(genre)}` : '';
  let list = await inLibs(q + g, genre ? 300 : 150);
  const want = genre.toLowerCase();
  const rank = (x) => (x.genres || []).findIndex((n) => String(n).toLowerCase() === want);
  if (genre) {
    // Only titles really tagged with that genre (some Jellyfin versions loosen the genre filter
    // or ignore it on some libraries). If that leaves nothing, ask again by the genre's id.
    let ok = list.filter((x) => rank(x) >= 0);
    if (!ok.length) {
      const u = await userId();
      const found = await jf(`/Genres?UserId=${u}&SearchTerm=${encodeURIComponent(genre)}&Limit=20`).catch(() => ({ Items: [] }));
      const id = (found.Items || []).find((x) => String(x.Name).toLowerCase() === want)?.Id;
      if (id) ok = (await inLibs(`${q}&GenreIds=${id}`, 300)).filter((x) => rank(x) >= 0);
    }
    list = ok;
  }
  // How long you've got (shows count by their episodes, so they always fit).
  if (maxMin > 0) list = list.filter((x) => x.type === 'series' || !x.runtimeMin || x.runtimeMin <= maxMin);
  // Watch Together: drop anything any of the other people has already seen.
  if (together.length && list.length) {
    const me = await userId();
    for (const pid of together) {
      const u2 = await userIdFor(pid);
      if (!u2 || u2 === me) continue;
      const seen = new Set();
      for (let i = 0; i < list.length; i += 80) {
        const ids = list.slice(i, i + 80).map((x) => x.id).join(',');
        const r = await jf(`/Users/${u2}/Items?Ids=${ids}&Fields=UserData&EnableImages=false`).catch(() => ({ Items: [] }));
        for (const it of r.Items || []) if (it.UserData?.Played || it.UserData?.PlaybackPositionTicks > 0) seen.add(it.Id);
      }
      list = list.filter((x) => !seen.has(x.id));
    }
  }
  if (!list.length) throw new Error('Nothing matches all of those. Try fewer filters.');
  list = list.map((x) => [Math.random(), x]).sort((a, b) => a[0] - b[0]).map((x) => x[1]); // mix the libraries together
  if (genre) {
    // A movie gets every genre it touches ("Romance" on a horror film with a love story), so
    // pick from the ones where it's the main genre: listed first or second. Fewer than a few of
    // those? Then the rest count too, main ones first.
    const main = list.filter((x) => rank(x) <= 1);
    list = main.length >= 3 ? main : [...main, ...list.filter((x) => rank(x) > 1)];
  }
  const pick = list.find((x) => !recentPicks.includes(x.id)) || list[0];
  recentPicks = [pick.id, ...recentPicks.filter((x) => x !== pick.id)].slice(0, 30);
  const u = await userId();
  const full = await jf(`/Users/${u}/Items/${pick.id}?Fields=People`).catch(() => ({}));
  const cast = (full.People || []).filter((x) => x.Type === 'Actor').slice(0, 4).map((x) => x.Name);
  let play = pick;
  if (pick.type === 'series') {
    const u = await userId();
    const next = await jf(`/Shows/NextUp?UserId=${u}&SeriesId=${pick.id}&Limit=1&Fields=${FIELDS}`).catch(() => ({ Items: [] }));
    let ep = (next.Items || []).map(normalize)[0];
    if (!ep) ep = (await items(`ParentId=${pick.id}&IncludeItemTypes=Episode&Recursive=true&IsPlayed=false&SortBy=ParentIndexNumber,IndexNumber&Limit=1`))[0];
    if (!ep) ep = (await items(`ParentId=${pick.id}&IncludeItemTypes=Episode&Recursive=true&SortBy=ParentIndexNumber,IndexNumber&Limit=1`))[0];
    if (ep) play = ep;
  }
  return { pick, play, cast };
}

// Where you stopped watching, straight from Jellyfin (0 if finished or never started).
export async function resumeSeconds(id) {
  const u = await userId();
  const i = await jf(`/Users/${u}/Items/${id}`);
  const ticks = i.UserData?.PlaybackPositionTicks || 0;
  if (i.UserData?.Played) return 0;
  return ticks ? ticks / 1e7 : localPosition(id);
}

export async function detail(id) {
  const u = await userId();
  const raw = await jf(`/Users/${u}/Items/${id}?Fields=${FIELDS},People,Studios`);
  const item = normalize(raw);
  const out = {
    item, seasons: [], tracks: [], similar: [],
    cast: (raw.People || []).filter((p) => p.Type === 'Actor').slice(0, 20).map((p) => ({ id: p.Id, name: p.Name, role: p.Role || '', photo: p.PrimaryImageTag ? `/api/jf/image/${p.Id}/Primary` : null })),
    directors: (raw.People || []).filter((p) => p.Type === 'Director').map((p) => p.Name),
    // Directors and writers, with photos, for their own row (and pages).
    crew: (raw.People || []).filter((p) => ['Director', 'Writer', 'Creator'].includes(p.Type)).slice(0, 12)
      .map((p) => ({ id: p.Id, name: p.Name, role: p.Type, photo: p.PrimaryImageTag ? `/api/jf/image/${p.Id}/Primary` : null })),
    studios: (raw.Studios || []).map((s2) => s2.Name),
  };
  if (item.type === 'series') {
    const seasons = await jf(`/Shows/${id}/Seasons?UserId=${u}&Fields=${FIELDS}`);
    out.seasons = await Promise.all((seasons.Items || []).map(async (s) => {
      const eps = await jf(`/Shows/${id}/Episodes?UserId=${u}&SeasonId=${s.Id}&Fields=${FIELDS}`);
      return { id: s.Id, title: s.Name, number: s.IndexNumber, episodes: (eps.Items || []).map(normalize) };
    }));
  }
  if (item.type === 'album' || item.type === 'playlist') {
    out.tracks = await items(`ParentId=${id}&IncludeItemTypes=Audio&Recursive=true&SortBy=ParentIndexNumber,IndexNumber,SortName`);
  }
  if (item.type === 'movie' || item.type === 'series') {
    try {
      const sim = await jf(`/Items/${id}/Similar?UserId=${u}&Limit=12&Fields=${FIELDS}`);
      out.similar = (sim.Items || []).map(normalize);
    } catch {}
  }
  if (item.type === 'movie') out.collection = await collectionOf(id).catch(() => null);
  return out;
}

// Finds your library's copies of titles from elsewhere (like your Trakt Watchlist), by IMDb/TMDB id.
let idCache = { at: 0, map: new Map() };
export async function findByIds(list) {
  if (Date.now() - idCache.at > 30 * 60e3) {
    const all = notHidden(await items('IncludeItemTypes=Movie,Series&Recursive=true&Limit=20000'));
    const map = new Map();
    for (const i of all) {
      if (i.providerIds?.imdb) map.set('imdb:' + i.providerIds.imdb, i);
      if (i.providerIds?.tmdb) map.set(`tmdb:${i.type}:${i.providerIds.tmdb}`, i);
    }
    idCache = { at: Date.now(), map };
  }
  const out = [];
  for (const x of list) {
    const hit = (x.imdb && idCache.map.get('imdb:' + x.imdb)) || (x.tmdb && idCache.map.get(`tmdb:${x.type}:${x.tmdb}`));
    if (hit && !out.includes(hit)) out.push(hit);
  }
  return out;
}

// ---- Top 10 -------------------------------------------------------------------
// With a Trakt Client ID: what's trending right now (that you have), like Netflix's Top 10.
// Otherwise: the best-rated, weighing how many people rated it (IMDb votes, with an OMDb key), so a
// new release with a handful of 9s or a concert film doesn't outrank The Shawshank Redemption.
const NOT_FEATURES = /^(music|concert|documentary|short|special interest|stand-up|stand up comedy)$/i;
async function topTen(type) {
  const trend = await trakt.trending(type === 'movie' ? 'movies' : 'shows').catch(() => []);
  if (trend.length) {
    const have = oncePerTitle((await findByIds(trend)).filter((i) => i.type === type));
    if (have.length >= 5) return have.slice(0, 10);
  }
  const pool = await inLibs(`IncludeItemTypes=${type === 'movie' ? 'Movie' : 'Series'}&SortBy=CommunityRating&SortOrder=Descending&MinCommunityRating=6`, 200);
  ratings.fillInBackground(pool.map((i) => i.providerIds?.imdb).filter(Boolean)).catch(() => {});
  const year = new Date().getFullYear();
  const scored = pool
    .filter((i) => !(i.genres || []).some((g) => NOT_FEATURES.test(g)))
    .filter((i) => type !== 'movie' || !i.runtimeMin || i.runtimeMin >= 60)
    .map((i) => {
      const imdb = ratings.imdbScore(i.providerIds?.imdb);
      let s;
      if (imdb && imdb.votes) {
        // IMDb's own Top 250 formula: few votes pull a score toward the average.
        const m = 25000, C = 6.8;
        s = (imdb.votes / (imdb.votes + m)) * imdb.rating + (m / (imdb.votes + m)) * C;
      } else {
        s = i.score || 6;
        if (i.critic) s = s * 0.6 + (i.critic / 10) * 0.4;
        // Brand-new titles have only early ratings; trust them less.
        if (i.year && year - i.year <= 1) s = 6.6 + (s - 6.6) * 0.4;
      }
      return [s, i];
    });
  return oncePerTitle(scored.sort((a, b) => b[0] - a[0]).map((x) => x[1])).slice(0, 10);
}

// ---- "Because You Watched": PirateTV's own matching ------------------------------
// Jellyfin's built-in "similar" is loose (it mostly matches one shared genre). This scores every
// title in your libraries against the one you watched: shared genres (rare ones like Horror or
// Western count far more than everyday ones like Drama), shared keywords, the same studio or
// network, a similar age rating, era and audience score. Things you've already seen are skipped.
let simIndex = { at: 0, entries: [], df: new Map(), building: null };
async function similarityIndex() {
  if (simIndex.entries.length && Date.now() - simIndex.at < 30 * 60e3) return simIndex;
  if (simIndex.building) return simIndex.building;
  simIndex.building = (async () => {
    const u = await userId();
    const libs = (await libraries()).filter((l) => !l.hidden && ['movies', 'tvshows', 'mixed', 'homevideos'].includes(l.type));
    const raws = (await Promise.all(libs.map((l) => jf(`/Users/${u}/Items?ParentId=${l.id}&IncludeItemTypes=Movie,Series&Recursive=true&Fields=${FIELDS},Tags,Studios&EnableImageTypes=Primary,Backdrop,Thumb,Logo&Limit=20000`)
      .then((r) => r.Items || []).catch(() => [])))).flat();
    const hidden = hiddenSet();
    const seen = new Set();
    const entries = [];
    const df = new Map();
    for (const raw of raws) {
      if (seen.has(raw.Id) || hidden.has(raw.Id)) continue;
      seen.add(raw.Id);
      const feats = new Set([...(raw.Genres || []).map((g) => 'g:' + g.toLowerCase()), ...(raw.Tags || []).map((t) => 't:' + t.toLowerCase()), ...(raw.Studios || []).map((x) => 's:' + x.Name.toLowerCase())]);
      for (const f of feats) df.set(f, (df.get(f) || 0) + 1);
      entries.push({ item: normalize(raw), feats, rating: raw.OfficialRating || '', year: raw.ProductionYear || 0, score: raw.CommunityRating || 0 });
    }
    simIndex = { at: Date.now(), entries, df, building: null };
    return simIndex;
  })().catch((e) => { simIndex.building = null; throw e; });
  return simIndex.building;
}

const KIDS = /^(G|PG|TV-Y|TV-Y7|TV-G|TV-PG)$/i;
// "Because You Watched": TMDB's recommendations first (what people who watched it actually watched
// next), limited to what you have; then PirateTV's own strict matching to fill the row. Never the
// show itself (or another copy of it), and never things you've already finished.
async function similarTo(id, kind = 'home', limit = 20) {
  const { entries } = await similarityIndex();
  const anchor = entries.find((e) => e.item.id === id);
  if (!anchor) return [];
  const name = sameName(anchor.item.title);
  const wantType = kind === 'movies' ? 'movie' : kind === 'shows' ? 'series' : null;
  const ok = (i) => i && !i.played && sameName(i.title) !== name && (!wantType || i.type === wantType);
  let picks = [];
  const tid = anchor.item.providerIds?.tmdb;
  if (tmdb.configured() && tid) {
    try {
      const recs = await tmdb.recommendations(anchor.item.type, tid);
      const mine = await libraryByTmdb(recs);
      picks = recs.map((r) => mine.get(`${r.type}:${r.tmdb}`)).filter(ok);
    } catch (e) { console.warn('TMDB recommendations:', e.message); }
  }
  if (picks.length < limit) picks.push(...(await similarScored(id, kind, limit * 2, 3.2)).filter(ok));
  return oncePerTitle(picks).slice(0, limit);
}
async function similarScored(id, kind, limit, minMatch) {
  const { entries, df } = await similarityIndex();
  const anchor = entries.find((e) => e.item.id === id);
  if (!anchor) return [];
  const N = entries.length || 1;
  const idf = (f) => Math.log(N / (1 + (df.get(f) || 0)));
  const wantType = kind === 'movies' ? 'movie' : kind === 'shows' ? 'series' : null;
  const scored = [];
  for (const e of entries) {
    if (e === anchor || e.item.played || (wantType && e.item.type !== wantType)) continue;
    let genre = 0, tags = 0, studio = 0;
    for (const f of e.feats) {
      if (!anchor.feats.has(f)) continue;
      if (f.startsWith('g:')) genre += idf(f) * 2;
      else if (f.startsWith('t:')) tags += Math.min(idf(f), 3);
      else studio += 1.2;
    }
    if (genre + tags < minMatch) continue; // not really alike
    // Genres this title has that the one you watched doesn't (Comedy next to a horror show) count against it.
    let extra = 0;
    for (const f of e.feats) if (f.startsWith('g:') && !anchor.feats.has(f)) extra += idf(f);
    let score = genre + Math.min(tags, 8) + Math.min(studio, 2.4) - Math.min(extra * 0.9, 6);
    if (score < minMatch) continue;
    if (e.item.type === anchor.item.type) score += 1.5;
    if (anchor.rating && e.rating) score += KIDS.test(anchor.rating) === KIDS.test(e.rating) ? 0.8 : -3;
    if (anchor.year && e.year) score += 0.8 * Math.max(0, 1 - Math.abs(anchor.year - e.year) / 25);
    score += (e.score || 6) * 0.1;
    scored.push([score, e.item]);
  }
  return scored.sort((a, b) => b[0] - a[0]).slice(0, limit).map((x) => x[1]);
}

// ---- collections (Jellyfin "box sets", like all the Marvel movies) ----------------
let boxCache = { at: 0, sets: [], byItem: new Map(), building: null };
async function collections() {
  if (boxCache.building) return boxCache.building;
  if (boxCache.sets.length && Date.now() - boxCache.at < 60 * 60e3) return boxCache;
  boxCache.building = (async () => {
    const sets = notHidden(await items('IncludeItemTypes=BoxSet&Recursive=true&SortBy=SortName&Limit=300'));
    const byItem = new Map();
    await Promise.all(sets.map(async (b) => {
      const members = await items(`ParentId=${b.id}&SortBy=PremiereDate,ProductionYear,SortName&Limit=100`).catch(() => []);
      b.members = notHidden(members);
      for (const m of b.members) byItem.set(m.id, b);
    }));
    boxCache = { at: Date.now(), sets: sets.filter((b) => b.members?.length > 1), byItem, building: null };
    return boxCache;
  })().catch((e) => { boxCache.building = null; throw e; });
  return boxCache.building;
}

async function collectionOf(id) {
  const c = await collections();
  const b = c.byItem.get(id);
  return b ? { id: b.id, name: b.title, items: b.members } : null;
}

export async function collectionList() {
  return (await collections()).sets.map(({ members, ...b }) => ({ ...b, childCount: members.length }));
}

export async function search(q) {
  return notHidden(await items(`SearchTerm=${encodeURIComponent(q)}&IncludeItemTypes=Movie,Series,Episode&Recursive=true&Limit=40`));
}

// Returns a playable address on PirateTV that forwards to Jellyfin's HLS stream,
// plus the audio/subtitle tracks and the intro/credits times for "Skip Intro".
export async function playInfo(id, { audioIndex = null, burnSubtitleIndex = null, startTicks = 0, forceVlc = false } = {}) {
  const u = await userId();
  const info = await jf(`/Items/${id}/PlaybackInfo?UserId=${u}`, { method: 'POST', body: JSON.stringify({ UserId: u }) });
  const src = info.MediaSources?.[0];
  if (!src) throw new Error('Nothing playable found');
  const playSession = info.PlaySessionId || crypto.randomBytes(8).toString('hex');
  const streams = src.MediaStreams || [];
  const isAudio = streams.every((s) => s.Type !== 'Video');
  // What the Apple TV 4K plays as-is, so Jellyfin passes it straight through (no quality loss):
  //  - video: H.264 and HEVC, including HDR10, HDR10+, HLG and Dolby Vision (profiles 5 and 8)
  //  - sound: Dolby Digital Plus with Atmos, Dolby Digital, AAC, ALAC, FLAC, MP3, up to 7.1
  // Anything else (AV1, VP9, MPEG-2, VC-1, DTS, TrueHD...) is converted: video to H.264, sound to
  // Dolby Digital Plus 5.1 so surround stays surround.
  const ranges = 'SDR,HDR10,HDR10Plus,HLG,DOVI,DOVIWithHDR10,DOVIWithHLG,DOVIWithSDR';
  const params = new URLSearchParams({
    MediaSourceId: src.Id, PlaySessionId: playSession, DeviceId: DEVICE_ID,
    VideoCodec: 'h264,hevc', AudioCodec: 'eac3,ac3,aac,alac,flac,mp3', MaxAudioChannels: '8',
    SegmentContainer: 'mp4', MinSegments: '1', BreakOnNonKeyFrames: 'true', TranscodingMaxAudioChannels: '6',
    RequireAvc: 'false', EnableAdaptiveBitrateStreaming: 'false', AllowVideoStreamCopy: 'true', AllowAudioStreamCopy: 'true',
    'hevc-profile': 'main,main10', 'hevc-rangetype': ranges, 'hevc-videorangetype': ranges,
    'h264-rangetype': 'SDR', 'h264-videorangetype': 'SDR',
  });
  // Several sound tracks and nothing picked: English, if the file's default isn't already English.
  if (audioIndex == null) {
    const tracks = streams.filter((s) => s.Type === 'Audio');
    const eng = (s) => /^(en|eng|english)$/i.test(s.Language || '') || /\benglish\b/i.test(s.DisplayTitle || s.Title || '');
    const def = tracks.find((s) => s.Index === src.DefaultAudioStreamIndex) || tracks[0];
    if (tracks.length > 1 && def && !eng(def)) { const e = tracks.find(eng); if (e) audioIndex = e.Index; }
  }
  if (audioIndex != null) params.set('AudioStreamIndex', String(audioIndex));
  if (burnSubtitleIndex != null) { params.set('SubtitleStreamIndex', String(burnSubtitleIndex)); params.set('SubtitleMethod', 'Encode'); }
  else params.set('SubtitleStreamIndex', '-1'); // no captions unless asked for (the app adds them itself)
  if (startTicks) params.set('StartTimeTicks', String(Math.round(startTicks)));
  const url = isAudio
    ? `/api/jf/proxy/Audio/${id}/universal?${new URLSearchParams({ UserId: u, DeviceId: DEVICE_ID, Container: 'mp3,aac,m4a,alac', TranscodingContainer: 'mp3', TranscodingProtocol: 'http', AudioCodec: 'mp3', PlaySessionId: playSession })}`
    : `/api/jf/proxy/Videos/${id}/master.m3u8?${params}`;
  const subtitles = streams.filter((s) => s.Type === 'Subtitle').map((s) => ({
    index: s.Index, language: s.Language || '', title: s.DisplayTitle || s.Language || 'Subtitles',
    isText: !!s.IsTextSubtitleStream, isDefault: !!s.IsDefault, isForced: !!s.IsForced, external: !!s.IsExternal,
    // Text subtitles are drawn by the app itself, so you can change size and timing.
    url: s.IsTextSubtitleStream ? `/api/jf/proxy/Videos/${id}/${src.Id}/Subtitles/${s.Index}/0/Stream.vtt` : null,
  }));
  const audio = streams.filter((s) => s.Type === 'Audio').map((s) => ({
    index: s.Index, language: s.Language || '', title: s.DisplayTitle || s.Language || `Track ${s.Index}`, isDefault: s.Index === (audioIndex ?? src.DefaultAudioStreamIndex),
  }));
  // Subtitles you downloaded from OpenSubtitles for this title.
  subtitles.push(...subs.localTracks(id));
  // Intro/credits times: what Jellyfin already has, then the file's chapters, then IntroDB.
  const [segments, item] = await Promise.all([mediaSegments(id).catch(() => []), jf(`/Users/${u}/Items/${id}?Fields=Chapters,ProviderIds`).catch(() => null)]);
  let segs = segments;
  if (!segs.length && item?.Chapters?.length) segs = chapterSegments(item.Chapters, item.RunTimeTicks);
  if (!segs.length && item) {
    const ids = await lookupIds(item).catch(() => null);
    if (ids?.imdb) segs = await intros.lookup({ imdb: ids.imdb, season: ids.season, episode: ids.episode, isMovie: !ids.isEpisode });
  }
  // Would Jellyfin have to convert this for the Apple TV's own player? Then the app can use its
  // VLC player on the original file instead (full quality, no waiting for Jellyfin to convert).
  const video = streams.find((s) => s.Type === 'Video');
  const defAudio = streams.find((s) => s.Type === 'Audio' && s.Index === (audioIndex ?? src.DefaultAudioStreamIndex)) || streams.find((s) => s.Type === 'Audio');
  const vcodec = String(video?.Codec || '').toLowerCase();
  const acodec = String(defAudio?.Codec || '').toLowerCase();
  const dv7 = /dovi|dolby/i.test(String(video?.VideoRangeType || '')) && Number(video?.DvProfile) === 7;
  // Only the picture decides. When just the sound is TrueHD/DTS, Apple's player is better: Jellyfin
  // turns the sound into Dolby Digital Plus 5.1 (surround stays surround, the picture is untouched)
  // and the Apple TV still matches the TV's frame rate and HDR/Dolby Vision mode.
  const needsConvert = !isAudio && ((vcodec && !['h264', 'hevc'].includes(vcodec)) || dv7);
  const vlc = needsConvert || (forceVlc && !isAudio)
    ? { url: `/api/jf/proxy/Videos/${id}/stream?${new URLSearchParams({ static: 'true', MediaSourceId: src.Id, PlaySessionId: playSession, DeviceId: DEVICE_ID })}`, why: `${vcodec}${dv7 ? ' (Dolby Vision 7)' : ''} / ${acodec}` }
    : null;
  return {
    vlc,
    url, playSession, mediaSourceId: src.Id, isAudio, subtitles, audio, segments: segs,
    startTicks, durationTicks: src.RunTimeTicks || item?.RunTimeTicks || 0,
    nextUp: item?.Type === 'Episode' ? await nextEpisode(item).catch(() => null) : null,
  };
}

// Intro / credits / recap times. Uses Jellyfin's media segments (10.10+, e.g. from the Intro Skipper plugin),
// then the older Intro Skipper address, then chapter names as a last resort.
async function mediaSegments(id) {
  const toSec = (t) => t / 1e7;
  try {
    const r = await jf(`/MediaSegments/${id}`);
    return (r.Items || []).map((x) => ({ type: String(x.Type).toLowerCase(), start: toSec(x.StartTicks), end: toSec(x.EndTicks) }));
  } catch {
    return [];
  }
}

// IMDb/TMDB ids plus season and episode, for IntroDB and OpenSubtitles.
async function lookupIds(item) {
  const u = await userId();
  if (item.Type === 'Episode' && item.SeriesId) {
    const series = await jf(`/Users/${u}/Items/${item.SeriesId}?Fields=ProviderIds`);
    return { isEpisode: true, imdb: series.ProviderIds?.Imdb || null, tmdb: series.ProviderIds?.Tmdb || null, season: item.ParentIndexNumber, episode: item.IndexNumber, query: series.Name };
  }
  return { isEpisode: false, imdb: item.ProviderIds?.Imdb || null, tmdb: item.ProviderIds?.Tmdb || null, query: item.Name };
}

export async function subtitleIds(id) {
  const u = await userId();
  return lookupIds(await jf(`/Users/${u}/Items/${id}?Fields=ProviderIds`));
}

function chapterSegments(chapters, runTicks) {
  const out = [];
  chapters.forEach((c, i) => {
    const name = String(c.Name || '').toLowerCase();
    const end = (chapters[i + 1]?.StartPositionTicks ?? runTicks ?? 0) / 1e7;
    const start = c.StartPositionTicks / 1e7;
    if (/intro|opening|^op$/.test(name)) out.push({ type: 'intro', start, end });
    else if (/credit|ending|outro|^ed$/.test(name)) out.push({ type: 'outro', start, end });
    else if (/recap|previously/.test(name)) out.push({ type: 'recap', start, end });
  });
  return out;
}

async function nextEpisode(ep) {
  const u = await userId();
  const r = await jf(`/Shows/${ep.SeriesId}/Episodes?UserId=${u}&StartItemId=${ep.Id}&Limit=2&Fields=${FIELDS}`);
  const next = (r.Items || [])[1];
  return next ? normalize(next) : null;
}

// ---- trailers ------------------------------------------------------------

export async function trailerSource(id) {
  const u = await userId();
  const item = await jf(`/Users/${u}/Items/${id}?Fields=RemoteTrailers,LocalTrailerCount`);
  if (item.LocalTrailerCount) {
    const local = await jf(`/Users/${u}/Items/${id}/LocalTrailers`);
    if (local[0]) return { kind: 'jellyfin', id: local[0].Id };
  }
  const remote = (item.RemoteTrailers || []).map((t) => t.Url).find((x) => /youtu/.test(x));
  if (remote) return { kind: 'youtube', url: remote };
  return null;
}

// ---- watch progress, watched, My List ------------------------------------

// PirateTV's own note of where you stopped (seconds). Jellyfin ignores stops in the first 5% of a
// movie (about 6 minutes), so anything past 30 seconds is remembered here as well.
// Continue Watching also lists things PirateTV saw you stop part-way (in case Jellyfin missed it).
async function withLocalResume(list, kind = 'home') {
  const pos = getState().positions || {};
  const have = new Set(list.map((i) => i.id));
  const ids = Object.keys(pos).filter((id) => !have.has(id)).sort((a, b) => pos[b].at - pos[a].at).slice(0, 20);
  if (!ids.length) return list;
  let extra = [];
  try { extra = await items(`Ids=${ids.join(',')}`); } catch { return list; }
  extra = extra.filter((i) => (i.type === 'movie' || (i.type === 'episode' && kind !== 'movies')));
  const at = (i) => pos[i.id]?.at || 0;
  return [...list, ...extra.sort((a, b) => at(b) - at(a))].slice(0, 25);
}
function localPosition(id) {
  const p = getState().positions?.[id];
  return p && p.s >= 30 ? p.s : 0;
}
let saveTimer = null;
function rememberPosition(id, seconds, runtimeTicks) {
  const st = getState();
  st.positions ||= {};
  const nearEnd = runtimeTicks && seconds * 1e7 > runtimeTicks * 0.92;
  if (seconds < 30 || nearEnd) delete st.positions[id];
  else st.positions[id] = { s: Math.round(seconds), at: Date.now() };
  // Keep the newest 500.
  const keys = Object.keys(st.positions);
  if (keys.length > 500) keys.sort((a, b) => st.positions[a].at - st.positions[b].at).slice(0, keys.length - 500).forEach((k) => delete st.positions[k]);
  clearTimeout(saveTimer);
  saveTimer = setTimeout(saveState, 3000);
}

export async function reportProgress({ id, positionTicks, paused, playSession, mediaSourceId, event }) {
  let runtime = 0;
  if (id && event !== 'start' && positionTicks > 0) {
    // On stop, check the runtime so a movie stopped during the credits isn't offered to resume.
    if (event === 'stop') runtime = await jf(`/Users/${await userId()}/Items/${id}`).then((i) => i.RunTimeTicks || 0).catch(() => 0);
    rememberPosition(id, positionTicks / 1e7, runtime);
  }
  const body = JSON.stringify({ ItemId: id, PositionTicks: Math.round(positionTicks || 0), IsPaused: !!paused, PlaySessionId: playSession, MediaSourceId: mediaSourceId, CanSeek: true });
  const path = event === 'start' ? '/Sessions/Playing' : event === 'stop' ? '/Sessions/Playing/Stopped' : '/Sessions/Playing/Progress';
  try { await jf(path, { method: 'POST', body }); } catch (e) { console.warn(`Jellyfin didn't take the ${event} report:`, e.message); }
  // Make sure Jellyfin keeps the spot even if it didn't recognise the play session.
  if (event === 'stop' && id && positionTicks > 30e7 && !(runtime && positionTicks > runtime * 0.92)) {
    const u = await userId();
    const data = JSON.stringify({ PlaybackPositionTicks: Math.round(positionTicks), LastPlayedDate: new Date().toISOString() });
    await jf(`/UserItems/${id}/UserData?userId=${u}`, { method: 'POST', body: data })
      .catch(() => jf(`/Users/${u}/Items/${id}/UserData`, { method: 'POST', body: data }))
      .catch((e) => console.warn("Couldn't save the spot in Jellyfin:", e.message));
  }
}

export async function setPlayed(id, played) {
  const u = await userId();
  if (getState().positions?.[id]) { delete getState().positions[id]; saveState(); }
  await jf(`/Users/${u}/PlayedItems/${id}`, { method: played ? 'POST' : 'DELETE' });
  // Something already watched once and started again keeps its spot (so it stays in Continue
  // Watching): clear the spot too. Newer Jellyfin uses the first address, older ones the second.
  const data = JSON.stringify({ PlaybackPositionTicks: 0, Played: !!played });
  await jf(`/UserItems/${id}/UserData?userId=${u}`, { method: 'POST', body: data })
    .catch(() => jf(`/Users/${u}/Items/${id}/UserData`, { method: 'POST', body: data }))
    .catch((e) => console.warn('Clearing the resume spot:', e.message));
}

// Marks a whole season or show watched (or not), starting from any episode, season or show in it.
// Jellyfin marks every episode inside; any half-watched ones also lose their spot, so they leave
// Continue Watching and Next Up.
export async function setPlayedScope(id, scope, played) {
  const u = await userId();
  const it = await jf(`/Users/${u}/Items/${id}`);
  let target = id;
  if (scope === 'season') target = it.Type === 'Episode' ? (it.SeasonId || it.ParentId) : id;
  else target = it.Type === 'Series' ? id : (it.SeriesId || id);
  await jf(`/Users/${u}/PlayedItems/${target}`, { method: played ? 'POST' : 'DELETE' });
  const seriesId = it.Type === 'Series' ? it.Id : it.SeriesId;
  if (!seriesId) return;
  const q = scope === 'season' ? `&SeasonId=${target}` : '';
  const eps = await jf(`/Shows/${seriesId}/Episodes?UserId=${u}${q}&Fields=UserData`).catch(() => ({ Items: [] }));
  const st = getState();
  for (const e of eps.Items || []) {
    if (st.positions?.[e.Id]) delete st.positions[e.Id];
    if (e.UserData?.PlaybackPositionTicks > 0) {
      const data = JSON.stringify({ PlaybackPositionTicks: 0, Played: !!played });
      await jf(`/UserItems/${e.Id}/UserData?userId=${u}`, { method: 'POST', body: data })
        .catch(() => jf(`/Users/${u}/Items/${e.Id}/UserData`, { method: 'POST', body: data }))
        .catch(() => {});
    }
  }
  saveState();
}

// Deletes a movie, episode, season or show from Jellyfin — including its files on disk.
export async function deleteItem(id) {
  await jf(`/Items/${encodeURIComponent(id)}`, { method: 'DELETE' });
}

export async function setFavorite(id, fav) {
  const u = await userId();
  await jf(`/Users/${u}/FavoriteItems/${id}`, { method: fav ? 'POST' : 'DELETE' });
}

// Fetches something from Jellyfin with the key attached, keeping the original query and byte range.
export function upstream(req, jfPath) {
  // Newer Jellyfin (10.11+) refuses keys sent in the address (api_key=…), so the key always goes in a header.
  // Any key the address already carries is removed, because Jellyfin rejects both at once.
  const params = new URLSearchParams(req.originalUrl.includes('?') ? req.originalUrl.slice(req.originalUrl.indexOf('?') + 1) : '');
  for (const k of [...params.keys()]) if (['api_key', 'apikey', 'key'].includes(k.toLowerCase())) params.delete(k);
  const qs = params.toString();
  const target = `${base(cfg().url)}/${jfPath}${qs ? '?' + qs : ''}`;
  const headers = { Authorization: authHeader() };
  if (req.headers.range) headers.Range = req.headers.range;
  return fetch(target, { headers });
}

// Passes a request straight through to Jellyfin (images, video pieces, subtitles).
export async function passThrough(req, res, jfPath) {
  const up = await upstream(req, jfPath);
  res.status(up.status);
  const decoded = !!up.headers.get('content-encoding'); // fetch unzips, so the old length would be wrong
  for (const h of ['content-type', 'content-length', 'content-range', 'accept-ranges', 'cache-control', 'etag', 'last-modified']) {
    if (h === 'content-length' && decoded) continue;
    const v = up.headers.get(h);
    if (v) res.setHeader(h, v);
  }
  if (!up.body) return res.end();
  Readable.fromWeb(up.body).on('error', () => res.end()).pipe(res);
}

// ---- Double Feature and the theme of the week (Home rows from your own movies) ----------
const THEMES = [
  { title: 'Space Week', genres: ['Science Fiction', 'Sci-Fi'] },
  { title: 'Monster Week', genres: ['Horror'] },
  { title: 'Laugh Week', genres: ['Comedy'] },
  { title: 'Edge of Your Seat', genres: ['Thriller'] },
  { title: 'Animation Week', genres: ['Animation'] },
  { title: 'Based on True Stories', genres: ['History', 'Documentary'] },
  { title: 'Romance Week', genres: ['Romance'] },
  { title: 'Action Week', genres: ['Action'] },
  { title: 'Whodunit Week', genres: ['Mystery'] },
  { title: 'Family Movie Week', genres: ['Family'] },
  { title: 'Fantasy Week', genres: ['Fantasy'] },
  { title: 'Crime Week', genres: ['Crime'] },
  { title: 'Adventure Week', genres: ['Adventure'] },
  { title: 'War Stories', genres: ['War'] },
  { title: 'Western Week', genres: ['Western'] },
];
// The same picks all day (or all week for the theme), different the next.
function seeded(seed) { let x = seed % 2147483647 || 1; return () => (x = (x * 16807) % 2147483647) / 2147483647; }
const dayNumber = () => Math.floor((Date.now() - new Date().getTimezoneOffset() * 60e3) / 86400e3);

/** Rows: "Tonight's Double Feature" (two of your movies that go together) and "This Week: …". */
export async function curatedRows() {
  return cached(`curated:${dayNumber()}`, 6 * 3600e3, async () => {
    const hidden = hiddenSet();
    const movies = (await items('IncludeItemTypes=Movie&Recursive=true&SortBy=SortName&Limit=3000')).filter((m) => !hidden.has(m.id));
    if (movies.length < 6) return [];
    const rows = [];
    // Double Feature: an unwatched movie, plus another that shares the most genres with it.
    const rand = seeded(dayNumber() * 7919);
    const fresh = movies.filter((m) => !m.played && m.genres?.length);
    if (fresh.length >= 2) {
      const a = fresh[Math.floor(rand() * fresh.length)];
      const score = (m) => m.genres.filter((g) => a.genres.includes(g)).length * 10 + (m.year && a.year ? -Math.abs(m.year - a.year) / 10 : 0);
      const b = fresh.filter((m) => m.id !== a.id).sort((x, y) => score(y) - score(x))[0];
      if (b && score(b) > 0) {
        const shared = a.genres.filter((g) => b.genres.includes(g))[0];
        rows.push({ id: 'double-feature', title: "Tonight's Double Feature", subtitle: shared ? `Two ${shared.toLowerCase()} films that go together` : 'Two films that go together', style: 'wide', items: [a, b] });
      }
    }
    // Theme of the week: rotates every Monday through themes you have enough movies for.
    const week = Math.floor((dayNumber() + 3) / 7);
    const usable = THEMES.map((t) => ({ ...t, list: movies.filter((m) => m.genres?.some((g) => t.genres.includes(g))) })).filter((t) => t.list.length >= 8);
    if (usable.length) {
      const t = usable[week % usable.length];
      const r = seeded(week * 104729);
      const list = [...t.list].sort(() => r() - 0.5).sort((x, y) => (x.played ? 1 : 0) - (y.played ? 1 : 0)).slice(0, 30);
      rows.push({ id: 'theme-week', title: `This Week: ${t.title}`, subtitle: 'A new theme every Monday, from your movies', style: 'expand', items: list });
    }
    return rows;
  });
}

// ---- Ambient Mode: a shuffled set of big backdrops from your library ----
export async function ambient(limit = 40) {
  const list = await inLibs('IncludeItemTypes=Movie,Series&SortBy=Random&ImageTypes=Backdrop', limit * 2);
  return list.filter((x) => x.backdrop).slice(0, limit)
    .map((x) => ({ id: x.id, title: x.title, year: x.year, type: x.type, backdrop: x.backdrop, logo: x.logo || null }));
}

// ---- After a movie ends: one good thing to watch next (not seen yet, from your library) ----
export async function suggestAfter(id) {
  const picks = await similarTo(id, 'movies', 6).catch(() => []);
  return picks[0] || null;
}

// ---- Calendar: new episodes coming up for the shows you have ----
let calCache = { at: 0, value: null };
export async function calendar(days = 21) {
  if (calCache.value && Date.now() - calCache.at < 3 * 3600e3) return calCache.value;
  const u = await userId();
  const today = new Date(); today.setHours(0, 0, 0, 0);
  const until = new Date(today.getTime() + days * 86400e3);
  const out = new Map();
  const add = (e) => {
    const d = new Date(e.date + 'T12:00:00');
    if (isNaN(d) || d < today || d > until) return;
    const key = `${e.seriesId}|${e.season}|${e.episode}`;
    if (!out.has(key)) out.set(key, e);
  };
  // 1) What Jellyfin already knows is coming.
  try {
    const r = await jf(`/Shows/Upcoming?UserId=${u}&Limit=200&Fields=${FIELDS}`);
    for (const raw of r.Items || []) {
      const ep = normalize(raw);
      add({ date: String(raw.PremiereDate || '').slice(0, 10), seriesId: raw.SeriesId, series: raw.SeriesName, season: raw.ParentIndexNumber, episode: raw.IndexNumber, title: raw.Name, image: ep.thumb || ep.backdrop || null, poster: raw.SeriesId ? `/api/jf/image/${raw.SeriesId}/Primary` : null });
    }
  } catch (e) { console.warn('Calendar (Jellyfin):', e.message); }
  // 2) TMDB's "next episode" for shows that are still running.
  if (tmdb.configured()) {
    const shows = notHidden(await items('IncludeItemTypes=Series&Recursive=true&SeriesStatus=Continuing&Limit=150').catch(() => []));
    let i = 0;
    const work = async () => {
      while (i < shows.length) {
        const s = shows[i++];
        const tid = s.providerIds?.tmdb;
        if (!tid) continue;
        const n = await tmdb.nextEpisode(tid).catch(() => null);
        if (n) add({ date: n.date, seriesId: s.id, series: s.title, season: n.season, episode: n.episode, title: n.title, image: n.still || s.backdrop || null, poster: s.poster || null });
      }
    };
    await Promise.all(Array.from({ length: 6 }, work));
  }
  const value = [...out.values()].sort((a, b) => a.date.localeCompare(b.date) || String(a.series).localeCompare(String(b.series)));
  calCache = { at: Date.now(), value };
  return value;
}
