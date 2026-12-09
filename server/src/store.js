// Settings and saved state, kept as small JSON files in the /config folder.
import fs from 'node:fs';
import path from 'node:path';

export const DIRS = {
  config: process.env.CONFIG_DIR || '/config',
  recordings: process.env.RECORDINGS_DIR || '/recordings',
  cache: process.env.CACHE_DIR || '/cache',
};
export const PORT = Number(process.env.PORT || 8790);

for (const d of Object.values(DIRS)) fs.mkdirSync(d, { recursive: true });
fs.mkdirSync(path.join(DIRS.config, 'cache'), { recursive: true });

const DEFAULT_SETTINGS = {
  accessKey: '',
  iptv: {
    type: 'm3u', // 'm3u' or 'xtream'
    m3uUrl: '',
    epgUrl: '',
    xtream: { server: '', username: '', password: '' },
    maxConnections: 1,
    refreshHours: 12,
    userAgent: '',
    videoMode: 'auto', // 'auto' (pass H.264 through, convert anything else) | 'vaapi' | 'cpu'
  },
  jellyfin: { url: '', apiKey: '', userId: '' },
  radarr: { url: '', apiKey: '' },
  sonarr: { url: '', apiKey: '' },
  qbittorrent: { url: '', username: '', password: '', category: 'piratetv' },
  addons: [],
  dvr: { paddingBeforeMin: 1, paddingAfterMin: 5 },
  opensubtitles: { apiKey: '', username: '', password: '' },
  omdb: { apiKey: '' },
  tmdb: { apiKey: '' },
  nuvio: { repos: [], disabled: [] }, // Nuvio provider lists (manifest.json addresses)
  trakt: { clientId: '', clientSecret: '', accessToken: '', refreshToken: '', expiresAt: 0, user: '' },
  torrent: { cacheGB: 20, idleMinutes: 10 },
  prerolls: { mode: 'off' }, // off | movies | everything
  automation: { webhooks: [], publicNowShowing: false },
  playback: {
    autoSkipIntro: false, autoSkipCredits: false, autoPlayNext: true, autoPlayTrailers: true, subtitleLanguage: 'eng',
    bannerSource: 'mix', // mix | movies | shows | mylist | new | genre
    bannerGenre: '', bannerAddons: false, bannerSeconds: 9,
    resumeMode: 'ask', // ask | resume | startOver
  },
};

const DEFAULT_STATE = {
  favorites: [],
  hidden: [],
  schedules: [],
  rules: [],
  recordings: [],
  hiddenItems: [], // [{ id, title, source }] things you never want to see in the app
  hiddenLibraries: [], // Jellyfin library ids left out of the app
};

function deepMerge(base, extra) {
  if (Array.isArray(base) || typeof base !== 'object' || base === null) return extra ?? base;
  const out = { ...base };
  for (const [k, v] of Object.entries(extra || {})) {
    out[k] = (typeof v === 'object' && v !== null && !Array.isArray(v) && typeof base[k] === 'object' && !Array.isArray(base[k]))
      ? deepMerge(base[k], v)
      : v;
  }
  return out;
}

function readJson(file, fallback) {
  try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return fallback; }
}

function writeJson(file, data) {
  const tmp = file + '.tmp';
  fs.writeFileSync(tmp, JSON.stringify(data, null, 2));
  fs.renameSync(tmp, file);
}

const SETTINGS_FILE = path.join(DIRS.config, 'settings.json');
const STATE_FILE = path.join(DIRS.config, 'state.json');

let settings = deepMerge(DEFAULT_SETTINGS, readJson(SETTINGS_FILE, {}));
let state = deepMerge(DEFAULT_STATE, readJson(STATE_FILE, {}));

export function getSettings() { return settings; }
export function saveSettings(patch) {
  settings = deepMerge(settings, patch);
  writeJson(SETTINGS_FILE, settings);
  return settings;
}

export function getState() { return state; }
export function saveState() { writeJson(STATE_FILE, state); }

export function cacheFile(name) { return path.join(DIRS.config, 'cache', name); }
export { readJson, writeJson };

// Strips trailing slashes from service addresses.
export function base(url) { return String(url || '').replace(/\/+$/, ''); }
