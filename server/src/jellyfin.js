// Jellyfin bridge: your movies, shows, music and watch progress come from Jellyfin.
// The Apple TV only talks to PirateTV; the Jellyfin key stays on the server.
import crypto from 'node:crypto';
import { Readable } from 'node:stream';
import { getSettings, saveSettings, getState, base } from './store.js';

const DEVICE_ID = 'piratetv-' + crypto.createHash('sha1').update('piratetv').digest('hex').slice(0, 8);

function cfg() { return getSettings().jellyfin; }
export function configured() { const c = cfg(); return !!(c.url && c.apiKey); }

function authHeader() {
  return `MediaBrowser Client="PirateTV", Device="PirateTV Server", DeviceId="${DEVICE_ID}", Version="0.1.0", Token="${cfg().apiKey}"`;
}

export async function jf(pathAndQuery, opts = {}) {
  const res = await fetch(base(cfg().url) + pathAndQuery, {
    ...opts,
    headers: { Authorization: authHeader(), 'Content-Type': 'application/json', ...(opts.headers || {}) },
  });
  if (!res.ok) throw new Error(`Jellyfin said ${res.status} for ${pathAndQuery.split('?')[0]}`);
  const type = res.headers.get('content-type') || '';
  return type.includes('json') ? res.json() : res.text();
}

// Picks the Jellyfin user: the saved one, else the first administrator.
let cachedUser = '';
export async function userId() {
  if (cfg().userId) return cfg().userId;
  if (cachedUser) return cachedUser;
  const users = await jf('/Users');
  const admin = users.find((u) => u.Policy?.IsAdministrator) || users[0];
  if (!admin) throw new Error('No Jellyfin users found');
  cachedUser = admin.Id;
  saveSettings({ jellyfin: { userId: admin.Id } });
  return admin.Id;
}

const FIELDS = 'Overview,ProviderIds,Genres,OfficialRating,CommunityRating,ProductionYear,RunTimeTicks,UserData,ParentBackdropImageTags,ImageTags,BackdropImageTags,SeriesId,ChildCount,RemoteTrailers,LocalTrailerCount,Taglines,PremiereDate';

export function normalize(i) {
  const backdropId = i.BackdropImageTags?.length ? i.Id : (i.ParentBackdropItemId || i.SeriesId || null);
  const pct = i.UserData?.PlayedPercentage;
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
    genres: i.Genres || [],
    runtimeMin: i.RunTimeTicks ? Math.round(i.RunTimeTicks / 600000000) : null,
    progress: pct ? Math.round(pct) / 100 : 0,
    positionTicks: i.UserData?.PlaybackPositionTicks || 0,
    played: !!i.UserData?.Played,
    favorite: !!i.UserData?.IsFavorite,
    hasTrailer: !!(i.LocalTrailerCount || (i.RemoteTrailers || []).length),
    tagline: (i.Taglines || [])[0] || null,
    artist: i.AlbumArtist || (i.Artists || [])[0] || null,
    providerIds: { imdb: i.ProviderIds?.Imdb || null, tmdb: i.ProviderIds?.Tmdb || null, tvdb: i.ProviderIds?.Tvdb || null },
    poster: i.ImageTags?.Primary ? `/api/jf/image/${i.Id}/Primary` : (i.SeriesId ? `/api/jf/image/${i.SeriesId}/Primary` : (i.AlbumId ? `/api/jf/image/${i.AlbumId}/Primary` : null)),
    thumb: i.ImageTags?.Thumb ? `/api/jf/image/${i.Id}/Thumb` : (i.ImageTags?.Primary && i.Type === 'Episode' ? `/api/jf/image/${i.Id}/Primary` : (backdropId ? `/api/jf/image/${backdropId}/Backdrop` : null)),
    backdrop: backdropId ? `/api/jf/image/${backdropId}/Backdrop` : null,
    logo: i.ImageTags?.Logo ? `/api/jf/image/${i.Id}/Logo` : (i.SeriesId ? `/api/jf/image/${i.SeriesId}/Logo` : null),
  };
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
export async function libraries() {
  const u = await userId();
  const r = await jf(`/Users/${u}/Views`);
  const hidden = new Set(getState().hiddenLibraries);
  return (r.Items || []).map((v) => ({ id: v.Id, name: v.Name, type: v.CollectionType || 'mixed', hidden: hidden.has(v.Id), image: v.ImageTags?.Primary ? `/api/jf/image/${v.Id}/Primary` : null }));
}

export async function homeRows() {
  if (!configured()) return { billboard: [], rows: [] };
  const u = await userId();
  const q = `Fields=${FIELDS}&EnableImageTypes=Primary,Backdrop,Thumb,Logo`;
  const safe = (p) => p.catch((e) => { console.warn('Jellyfin:', e.message); return []; });
  const libs = (await safe(libraries())).filter((l) => !l.hidden);
  const videoLibs = libs.filter((l) => ['movies', 'tvshows', 'mixed', 'homevideos'].includes(l.type));
  const [resume, nextUp, perLib, featured] = await Promise.all([
    safe(jf(`/Users/${u}/Items/Resume?Limit=20&MediaTypes=Video&${q}`).then((r) => r.Items.map(normalize))),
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

export async function refreshLibrary(id) {
  if (id) await jf(`/Items/${id}/Refresh?Recursive=true&MetadataRefreshMode=Default&ImageRefreshMode=Default`, { method: 'POST' });
  else await jf('/Library/Refresh', { method: 'POST' });
}

// Adds a new library to Jellyfin, pointed at a folder on your server.
export async function addLibrary({ name, type, path: folder }) {
  if (!name || !folder) throw new Error('A library needs a name and a folder');
  const collectionType = { movies: 'movies', shows: 'tvshows', tvshows: 'tvshows', music: 'music', homevideos: 'homevideos', mixed: 'mixed' }[type] || 'movies';
  const qs = new URLSearchParams({ name, collectionType, refreshLibrary: 'true' });
  if (collectionType === 'mixed') qs.delete('collectionType');
  await jf(`/Library/VirtualFolders?${qs}`, { method: 'POST', body: JSON.stringify({ LibraryOptions: { PathInfos: [{ Path: folder }], EnableRealtimeMonitor: true } }) });
}

// Lets you browse the server's folders when picking one for a new library.
export async function browse(folder) {
  if (!folder) {
    const drives = await jf('/Environment/Drives');
    return drives.map((d) => ({ name: d.Name, path: d.Path }));
  }
  const list = await jf(`/Environment/DirectoryContents?path=${encodeURIComponent(folder)}&includeFiles=false&includeDirectories=true`);
  return list.map((d) => ({ name: d.Name, path: d.Path }));
}

export async function library(kind, { start = 0, limit = 60, sort = 'SortName', parentId = '', genre = '', unwatched = false } = {}) {
  const type = { movies: 'Movie', shows: 'Series', music: 'MusicAlbum', artists: 'MusicArtist' }[kind] || 'Movie,Series';
  const order = sort === 'SortName' ? 'Ascending' : 'Descending';
  const extra = (parentId ? `&ParentId=${parentId}` : '') + (genre ? `&Genres=${encodeURIComponent(genre)}` : '') + (unwatched ? '&IsPlayed=false' : '');
  return notHidden(await items(`IncludeItemTypes=${type}&Recursive=true&SortBy=${sort}&SortOrder=${order}&StartIndex=${start}&Limit=${limit}${extra}`));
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

export async function detail(id) {
  const u = await userId();
  const raw = await jf(`/Users/${u}/Items/${id}?Fields=${FIELDS},People,Studios`);
  const item = normalize(raw);
  const out = {
    item, seasons: [], tracks: [], similar: [],
    cast: (raw.People || []).filter((p) => p.Type === 'Actor').slice(0, 20).map((p) => ({ name: p.Name, role: p.Role || '', photo: p.PrimaryImageTag ? `/api/jf/image/${p.Id}/Primary` : null })),
    directors: (raw.People || []).filter((p) => p.Type === 'Director').map((p) => p.Name),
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
  return out;
}

export async function search(q) {
  return notHidden(await items(`SearchTerm=${encodeURIComponent(q)}&IncludeItemTypes=Movie,Series,Episode,MusicAlbum,MusicArtist,Audio&Recursive=true&Limit=40`));
}

// Returns a playable address on PirateTV that forwards to Jellyfin's HLS stream,
// plus the audio/subtitle tracks and the intro/credits times for "Skip Intro".
export async function playInfo(id, { audioIndex = null, burnSubtitleIndex = null, startTicks = 0 } = {}) {
  const u = await userId();
  const info = await jf(`/Items/${id}/PlaybackInfo?UserId=${u}`, { method: 'POST', body: JSON.stringify({ UserId: u }) });
  const src = info.MediaSources?.[0];
  if (!src) throw new Error('Nothing playable found');
  const playSession = info.PlaySessionId || crypto.randomBytes(8).toString('hex');
  const streams = src.MediaStreams || [];
  const isAudio = streams.every((s) => s.Type !== 'Video');
  const params = new URLSearchParams({
    MediaSourceId: src.Id, PlaySessionId: playSession, DeviceId: DEVICE_ID,
    VideoCodec: 'h264,hevc', AudioCodec: 'aac,ac3,eac3,mp3', MaxAudioChannels: '6',
    SegmentContainer: 'mp4', MinSegments: '1', BreakOnNonKeyFrames: 'true', TranscodingMaxAudioChannels: '6',
    RequireAvc: 'false', EnableAdaptiveBitrateStreaming: 'false',
  });
  if (audioIndex != null) params.set('AudioStreamIndex', String(audioIndex));
  if (burnSubtitleIndex != null) { params.set('SubtitleStreamIndex', String(burnSubtitleIndex)); params.set('SubtitleMethod', 'Encode'); }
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
  const [segments, item] = await Promise.all([mediaSegments(id).catch(() => []), jf(`/Users/${u}/Items/${id}?Fields=Chapters`).catch(() => null)]);
  let segs = segments;
  if (!segs.length && item?.Chapters?.length) segs = chapterSegments(item.Chapters, item.RunTimeTicks);
  return {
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
    const list = (r.Items || []).map((x) => ({ type: String(x.Type).toLowerCase(), start: toSec(x.StartTicks), end: toSec(x.EndTicks) }));
    if (list.length) return list;
  } catch {}
  try {
    const r = await jf(`/Episode/${id}/IntroSkipperSegments`);
    const out = [];
    for (const [k, v] of Object.entries(r || {})) if (v?.Valid !== false && v?.End > v?.Start) out.push({ type: k.toLowerCase() === 'credits' ? 'outro' : k.toLowerCase(), start: v.Start, end: v.End });
    if (out.length) return out;
  } catch {}
  try {
    const r = await jf(`/Episode/${id}/IntroTimestamps/v1`);
    if (r?.Valid) return [{ type: 'intro', start: r.IntroStart, end: r.IntroEnd }];
  } catch {}
  return [];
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

// ---- subtitles -----------------------------------------------------------
// Finds subtitles online through Jellyfin (needs the OpenSubtitles plugin in Jellyfin).

export async function searchSubtitles(id, language = 'eng') {
  const r = await jf(`/Items/${id}/RemoteSearch/Subtitles/${encodeURIComponent(language)}`);
  return (r || []).map((x) => ({ id: x.Id, name: x.Name, provider: x.ProviderName, format: x.Format, downloads: x.DownloadCount || 0, rating: x.CommunityRating || null, hearingImpaired: !!x.IsHearingImpaired }));
}

export async function downloadSubtitle(id, subtitleId) {
  await jf(`/Items/${id}/RemoteSearch/Subtitles/${encodeURIComponent(subtitleId)}`, { method: 'POST' });
}

export async function reportProgress({ id, positionTicks, paused, playSession, mediaSourceId, event }) {
  const body = JSON.stringify({ ItemId: id, PositionTicks: Math.round(positionTicks || 0), IsPaused: !!paused, PlaySessionId: playSession, MediaSourceId: mediaSourceId, CanSeek: true });
  const path = event === 'start' ? '/Sessions/Playing' : event === 'stop' ? '/Sessions/Playing/Stopped' : '/Sessions/Playing/Progress';
  await jf(path, { method: 'POST', body });
}

export async function setPlayed(id, played) {
  const u = await userId();
  await jf(`/Users/${u}/PlayedItems/${id}`, { method: played ? 'POST' : 'DELETE' });
}

export async function setFavorite(id, fav) {
  const u = await userId();
  await jf(`/Users/${u}/FavoriteItems/${id}`, { method: fav ? 'POST' : 'DELETE' });
}

// Fetches something from Jellyfin with the key attached, keeping the original query and byte range.
export function upstream(req, jfPath) {
  const qs = req.originalUrl.includes('?') ? req.originalUrl.slice(req.originalUrl.indexOf('?')) : '';
  const sep = qs ? '&' : '?';
  const target = `${base(cfg().url)}/${jfPath}${qs}${sep}api_key=${encodeURIComponent(cfg().apiKey)}`;
  const headers = {};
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
