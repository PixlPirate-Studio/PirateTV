// "Get it on server": hands movies to Radarr, shows to Sonarr, and torrents to qBittorrent.
import { getSettings, base } from './store.js';
import { magnetFor } from './torrent.js';

async function arr(svc, p, opts = {}) {
  const c = getSettings()[svc];
  if (!c.url || !c.apiKey) throw new Error(`${svc === 'radarr' ? 'Radarr' : 'Sonarr'} isn't set up yet`);
  const r = await fetch(`${base(c.url)}/api/v3${p}`, { ...opts, headers: { 'X-Api-Key': c.apiKey, 'Content-Type': 'application/json' } });
  const text = await r.text();
  const data = text ? JSON.parse(text) : null;
  if (!r.ok) {
    const msg = Array.isArray(data) ? data.map((e) => e.errorMessage).join('; ') : data?.message;
    throw new Error(msg || `${svc} said ${r.status}`);
  }
  return data;
}

async function defaults(svc) {
  const [profiles, roots] = await Promise.all([arr(svc, '/qualityprofile'), arr(svc, '/rootfolder')]);
  if (!profiles.length || !roots.length) throw new Error(`Set up a quality profile and root folder in ${svc} first`);
  return { qualityProfileId: profiles[0].id, rootFolderPath: roots[0].path };
}

export async function addMovie({ imdb, tmdb, title }) {
  const term = tmdb ? `tmdb:${tmdb}` : imdb ? `imdb:${imdb}` : title;
  if (!term) throw new Error('Not enough info to find this movie');
  const found = await arr('radarr', `/movie/lookup?term=${encodeURIComponent(term)}`);
  const movie = found[0];
  if (!movie) throw new Error('Radarr could not find this movie');
  if (movie.id) {
    await arr('radarr', '/command', { method: 'POST', body: JSON.stringify({ name: 'MoviesSearch', movieIds: [movie.id] }) });
    return { status: 'searching', title: movie.title, note: 'Already in Radarr — searching for it now' };
  }
  const d = await defaults('radarr');
  await arr('radarr', '/movie', { method: 'POST', body: JSON.stringify({ ...movie, ...d, monitored: true, minimumAvailability: 'released', addOptions: { searchForMovie: true } }) });
  return { status: 'added', title: movie.title, note: 'Sent to Radarr' };
}

export async function addSeries({ tvdb, imdb, title, seasons = 'all' }) {
  const term = tvdb ? `tvdb:${tvdb}` : imdb ? `imdb:${imdb}` : title;
  if (!term) throw new Error('Not enough info to find this show');
  const found = await arr('sonarr', `/series/lookup?term=${encodeURIComponent(term)}`);
  const show = found[0];
  if (!show) throw new Error('Sonarr could not find this show');
  const wanted = seasons === 'all' ? null : new Set([].concat(seasons).map(Number));
  if (show.id) {
    const existing = await arr('sonarr', `/series/${show.id}`);
    existing.monitored = true;
    existing.seasons = existing.seasons.map((s) => ({ ...s, monitored: wanted ? (wanted.has(s.seasonNumber) || s.monitored) : s.seasonNumber > 0 }));
    await arr('sonarr', `/series/${show.id}`, { method: 'PUT', body: JSON.stringify(existing) });
    await arr('sonarr', '/command', { method: 'POST', body: JSON.stringify({ name: 'SeriesSearch', seriesId: show.id }) });
    return { status: 'searching', title: show.title, note: 'Already in Sonarr — searching now' };
  }
  const d = await defaults('sonarr');
  const body = {
    ...show, ...d, monitored: true, seasonFolder: true,
    seasons: (show.seasons || []).map((s) => ({ seasonNumber: s.seasonNumber, monitored: wanted ? wanted.has(s.seasonNumber) : s.seasonNumber > 0 })),
    addOptions: { searchForMissingEpisodes: true, monitor: wanted ? 'none' : 'all' },
  };
  try {
    const langs = await arr('sonarr', '/languageprofile');
    if (langs?.length) body.languageProfileId = langs[0].id; // older Sonarr (v3) only
  } catch {}
  await arr('sonarr', '/series', { method: 'POST', body: JSON.stringify(body) });
  return { status: 'added', title: show.title, note: 'Sent to Sonarr' };
}

// ---- qBittorrent -------------------------------------------------------

let qbCookie = '';
async function qb(p, form) {
  const c = getSettings().qbittorrent;
  if (!c.url) throw new Error("qBittorrent isn't set up yet");
  const call = () => fetch(`${base(c.url)}/api/v2${p}`, {
    method: form ? 'POST' : 'GET',
    headers: { Cookie: qbCookie, Referer: base(c.url), ...(form ? { 'Content-Type': 'application/x-www-form-urlencoded' } : {}) },
    body: form ? new URLSearchParams(form) : undefined,
  });
  let r = await call();
  if (r.status === 403) {
    const login = await fetch(`${base(c.url)}/api/v2/auth/login`, {
      method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', Referer: base(c.url) },
      body: new URLSearchParams({ username: c.username, password: c.password }),
    });
    qbCookie = (login.headers.get('set-cookie') || '').split(';')[0];
    if (!qbCookie) throw new Error('qBittorrent login failed');
    r = await call();
  }
  if (!r.ok) throw new Error(`qBittorrent said ${r.status}`);
  const t = await r.text();
  try { return JSON.parse(t); } catch { return t; }
}

export async function keepTorrent({ infoHash, sources = [], name = '' }) {
  const c = getSettings().qbittorrent;
  await qb('/torrents/add', { urls: magnetFor(infoHash, sources, name), category: c.category || 'piratetv' });
  return { status: 'added', title: name || infoHash, note: 'Sent to qBittorrent' };
}

// Everything on its way to the server, for the Downloads row.
export async function queue() {
  const out = [];
  const s = getSettings();
  const tasks = [];
  if (s.qbittorrent.url) tasks.push(qb('/torrents/info?filter=active').then((list) => {
    for (const t of list || []) out.push({ source: 'qBittorrent', title: t.name, progress: t.progress, eta: t.eta, state: t.state });
  }).catch(() => {}));
  for (const svc of ['radarr', 'sonarr']) {
    if (!s[svc].url || !s[svc].apiKey) continue;
    tasks.push(arr(svc, '/queue?pageSize=50&includeMovie=true&includeSeries=true&includeEpisode=true').then((q) => {
      for (const r of q.records || []) {
        const title = r.movie?.title || (r.series ? `${r.series.title}${r.episode ? ` S${String(r.episode.seasonNumber).padStart(2, '0')}E${String(r.episode.episodeNumber).padStart(2, '0')}` : ''}` : r.title);
        out.push({ source: svc === 'radarr' ? 'Radarr' : 'Sonarr', title, progress: r.size ? 1 - r.sizeleft / r.size : 0, eta: r.timeleft || null, state: r.trackedDownloadState || r.status });
      }
    }).catch(() => {}));
  }
  await Promise.all(tasks);
  return out;
}
