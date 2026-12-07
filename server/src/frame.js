// The poster frame ("Now Showing"): a movie-poster display for a spare screen, tablet or digital frame.
//
// Several frames can each have their own look (a "profile", picked with ?profile=NAME in the address).
// You can add your own posters, photos and animated posters (short videos or GIFs): show them in the
// rotation when nothing is playing, and/or use one instead of the normal poster when a certain title plays.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawn } from 'node:child_process';
import { pipeline } from 'node:stream/promises';
import { DIRS, getSettings, saveSettings } from './store.js';
import * as jelly from './jellyfin.js';
import * as tmdb from './tmdb.js';
import * as nowplaying from './nowplaying.js';

const DIR = path.join(DIRS.config, 'frame');
fs.mkdirSync(DIR, { recursive: true });
const INDEX = path.join(DIR, 'media.json');

// ---- looks ("profiles") ------------------------------------------------------

export const DEFAULTS = {
  name: 'Default',
  theme: 'marquee', // marquee | artdeco | neon | playbill | modern | noir | digital | drivein | minimal
  accent: '', // empty = the theme's own colour
  font: '', // empty = the theme's own font
  frame: 'theme', // theme | bulbs | neon | readerboard | deco | rain | none
  frameAnim: 'chase', // chase | pulse | twinkle | flicker | steady
  layout: 'auto', // auto | portrait | landscape | wall | bar
  rotate: 0, // 0 | 90 | 270 (a TV hung sideways)
  fit: 'contain', // contain (whole poster) | cover (fill the space)
  zoom: 100,
  texts: { playing: 'NOW SHOWING', paused: 'INTERMISSION', live: 'LIVE NOW', idle: 'COMING ATTRACTIONS', soon: 'COMING SOON' },
  show: { marquee: true, title: true, tagline: true, meta: true, ratings: true, badges: true, overview: false, cast: false, clock: true, ticker: false, endsAt: true, backdrop: true, dynamicColor: true },
  progress: 'bar', // bar | tall | bubble | none
  ticker: 'Welcome to the PirateTV Cinema  •  Please silence your phones  •  Enjoy the show',
  idle: { sources: ['library'], seconds: 30, transition: 'fade', shuffle: true, maxRating: '', genres: [], info: true },
  dim: { on: false, from: '23:00', to: '07:00', level: 35 },
};

function merge(base, over) {
  const out = { ...base };
  for (const [k, v] of Object.entries(over || {})) {
    out[k] = v && typeof v === 'object' && !Array.isArray(v) && base[k] && typeof base[k] === 'object' && !Array.isArray(base[k]) ? merge(base[k], v) : v;
  }
  return out;
}

const slug = (s) => String(s || '').toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 40);

export function profiles() {
  const saved = getSettings().frame?.profiles || {};
  const out = {};
  for (const [id, p] of Object.entries(saved)) out[id] = merge(DEFAULTS, p);
  if (!out.default) out.default = merge(DEFAULTS, {});
  return out;
}

export function profile(id) {
  const all = profiles();
  return all[slug(id)] || all.default;
}

export function saveProfile(id, data) {
  const key = slug(id || data?.name) || 'default';
  const all = getSettings().frame?.profiles || {};
  const clean = merge(DEFAULTS, data || {});
  clean.name = String(clean.name || key).slice(0, 40);
  // Replace (not merge) this look, so lists like idle sources can shrink.
  getSettings().frame = { ...(getSettings().frame || {}), profiles: { ...all, [key]: clean } };
  saveSettings({});
  return { id: key, profile: clean };
}

export function removeProfile(id) {
  const key = slug(id);
  if (key === 'default') throw new Error("The Default look can't be deleted");
  // Settings are merged when saved, so take it out of the live copy and then write it.
  const live = getSettings().frame?.profiles;
  if (live) delete live[key];
  saveSettings({});
}

// ---- your own posters and animated posters --------------------------------------

let media = [];
try { media = JSON.parse(fs.readFileSync(INDEX, 'utf8')); } catch {}
const saveIndex = () => fs.writeFileSync(INDEX, JSON.stringify(media, null, 2));
const busy = new Map(); // id -> "Converting…"

const IMAGE = /\.(jpe?g|png|webp|gif|avif)$/i;
const VIDEO = /\.(mp4|m4v|webm|mov|mkv|avi)$/i;
const BROWSER_VIDEO = /\.(mp4|m4v|webm)$/i;

export function listMedia() {
  return media.map((m) => ({ ...m, status: busy.get(m.id) || '', url: `/api/frame/media/${m.id}/file` }));
}

export async function upload(req, original) {
  const ext = (path.extname(String(original || '')) || '').toLowerCase();
  if (!IMAGE.test(ext) && !VIDEO.test(ext)) throw new Error('Pictures (JPG, PNG, WebP, GIF) or videos (MP4, MOV, WebM) only');
  const id = crypto.randomBytes(6).toString('hex');
  const file = id + ext;
  const tmp = path.join(DIR, file + '.part');
  await pipeline(req, fs.createWriteStream(tmp));
  fs.renameSync(tmp, path.join(DIR, file));
  const name = String(original || 'Poster').replace(/\.[^.]+$/, '').slice(0, 80);
  const item = { id, file, kind: VIDEO.test(ext) || /\.gif$/i.test(ext) ? 'animated' : 'image', name, match: '', idle: true, playing: true, from: '', to: '', profiles: [], added: Date.now() };
  if (/\.gif$/i.test(ext)) item.kind = 'animated';
  media.unshift(item);
  saveIndex();
  // Videos the browser can't play (MOV, MKV…) are turned into MP4 in the background.
  if (VIDEO.test(ext) && !BROWSER_VIDEO.test(ext)) convert(item);
  return item;
}

function convert(item) {
  const src = path.join(DIR, item.file);
  const out = path.join(DIR, item.id + '.mp4');
  busy.set(item.id, 'Converting…');
  const p = spawn('ffmpeg', ['-hide_banner', '-loglevel', 'error', '-y', '-i', src, '-an', '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '20', '-pix_fmt', 'yuv420p', '-movflags', '+faststart', out]);
  p.on('exit', (code) => {
    busy.delete(item.id);
    if (code === 0) {
      fs.rmSync(src, { force: true });
      item.file = item.id + '.mp4';
      saveIndex();
    } else busy.set(item.id, "Couldn't convert this video");
  });
}

export function updateMedia(id, patch = {}) {
  const m = media.find((x) => x.id === id);
  if (!m) throw new Error('Not found');
  for (const k of ['name', 'match', 'from', 'to']) if (k in patch) m[k] = String(patch[k] || '').slice(0, 120);
  for (const k of ['idle', 'playing']) if (k in patch) m[k] = !!patch[k];
  if (Array.isArray(patch.profiles)) m.profiles = patch.profiles.map(slug).filter(Boolean);
  saveIndex();
  return m;
}

export function removeMedia(id) {
  const m = media.find((x) => x.id === id);
  if (!m) return;
  fs.rmSync(path.join(DIR, m.file), { force: true });
  media = media.filter((x) => x.id !== id);
  saveIndex();
}

export function mediaFile(id) {
  const m = media.find((x) => x.id === id);
  return m && !busy.has(id) ? path.join(DIR, m.file) : null;
}

const MMDD = /^\d{2}-\d{2}$/;
function inSeason(m, now = new Date()) {
  if (!MMDD.test(m.from || '') || !MMDD.test(m.to || '')) return true;
  const t = `${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;
  return m.from <= m.to ? t >= m.from && t <= m.to : t >= m.from || t <= m.to; // e.g. 12-01 → 01-06
}
const forProfile = (m, pid) => !m.profiles?.length || m.profiles.includes(pid);
const norm = (s) => String(s || '').toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();
const slideOf = (m) => ({ id: 'custom:' + m.id, kind: m.kind, poster: `/api/frame/media/${m.id}/file`, video: m.kind === 'animated' && !/\.gif$/i.test(m.file), title: m.name, custom: true });

// ---- what's playing, with the extra details a poster frame shows ---------------

const extras = new Map(); // item id -> details
async function details(snap) {
  const id = snap.source === 'jellyfin' ? snap.id : null;
  if (!id || !jelly.configured()) return {};
  if (extras.has(id)) return extras.get(id);
  const out = {};
  try {
    const d = await jelly.detail(snap.seriesId && snap.type === 'episode' ? snap.seriesId : id);
    out.tagline = d.item.tagline || null;
    out.score = d.item.score || null;
    out.cast = (d.cast || []).slice(0, 6).map((c) => ({ name: c.name, role: c.role, photo: c.photo }));
    out.directors = d.directors || [];
    out.studio = (d.studios || [])[0] || null;
    if (!snap.poster && d.item.poster) out.poster = d.item.poster;
  } catch {}
  // Picture and sound: 4K, HDR / Dolby Vision, Dolby Atmos…
  try {
    const u = await jelly.userId();
    const raw = await jelly.jf(`/Users/${u}/Items/${id}?Fields=MediaStreams`);
    const streams = raw.MediaStreams || raw.MediaSources?.[0]?.MediaStreams || [];
    const v = streams.find((s) => s.Type === 'Video');
    const a = streams.find((s) => s.Type === 'Audio' && s.IsDefault) || streams.find((s) => s.Type === 'Audio');
    const badges = [];
    if (v) {
      const w = v.Width || 0;
      badges.push(w >= 3800 ? '4K' : w >= 1900 ? '1080p' : w >= 1200 ? '720p' : 'SD');
      const range = String(v.VideoRangeType || v.VideoRange || '');
      if (/DOVI|Dolby/i.test(range)) badges.push('Dolby Vision');
      else if (/HDR10Plus/i.test(range)) badges.push('HDR10+');
      else if (/HDR|HLG|PQ/i.test(range)) badges.push('HDR');
    }
    if (a) {
      const t = `${a.Profile || ''} ${a.DisplayTitle || ''} ${a.Title || ''}`;
      if (/atmos/i.test(t)) badges.push('Dolby Atmos');
      else if (/dts:?x/i.test(t)) badges.push('DTS:X');
      else if (/truehd/i.test(a.Codec || '')) badges.push('Dolby TrueHD');
      else if (/eac3|ac3/i.test(a.Codec || '')) badges.push('Dolby Digital');
      else if (/dts/i.test(a.Codec || '')) badges.push('DTS');
      if (a.Channels >= 6) badges.push(a.Channels >= 8 ? '7.1' : '5.1');
    }
    out.badges = badges;
  } catch {}
  extras.set(id, out);
  if (extras.size > 100) extras.delete(extras.keys().next().value);
  return out;
}

// Your own poster made for what's playing (matched by title), if there is one.
function customFor(snap, pid) {
  const names = [snap.seriesTitle, snap.title].filter(Boolean).map(norm);
  return media.find((m) => m.playing && m.match && forProfile(m, pid) && inSeason(m) && !busy.has(m.id) && names.includes(norm(m.match)));
}

export async function state(pid) {
  const id = slug(pid) || 'default';
  const look = profile(id);
  const snap = nowplaying.snapshot();
  const playing = snap.state !== 'stopped' && !!snap.title;
  let now = null;
  if (playing) {
    const more = await details(snap);
    const mine = customFor(snap, id);
    now = { ...snap, ...more, poster: mine ? slideOf(mine).poster : snap.poster || more.poster || null, video: mine ? slideOf(mine).video : false };
  }
  return { profile: look, profileId: id, now, serverTime: Date.now() };
}

// ---- the rotation when nothing is playing ----------------------------------------

const RATING_ORDER = ['G', 'TV-Y', 'TV-Y7', 'TV-G', 'PG', 'TV-PG', 'PG-13', 'TV-14', 'R', 'TV-MA', 'NC-17'];
const ratingOk = (r, max) => {
  if (!max) return true;
  const i = RATING_ORDER.indexOf(String(r || '').toUpperCase());
  return i < 0 ? true : i <= RATING_ORDER.indexOf(max);
};

const idleCache = new Map(); // profile -> { at, list }
export async function idle(pid) {
  const id = slug(pid) || 'default';
  const look = profile(id);
  const hit = idleCache.get(id);
  if (hit && Date.now() - hit.at < 10 * 60e3 && JSON.stringify(hit.look) === JSON.stringify(look.idle)) return hit.list;
  const src = new Set(look.idle.sources || ['library']);
  const out = [];
  const fromJelly = (list, label) => list.filter((i) => i.poster).map((i) => ({
    id: i.id, kind: 'image', title: i.title, year: i.year, type: i.type, rating: i.rating, score: i.score, genres: i.genres || [],
    tagline: i.tagline || null, overview: i.overview || '', poster: i.poster, backdrop: i.backdrop, logo: i.logo || null, label,
  }));
  const jobs = [];
  if (jelly.configured()) {
    if (src.has('library')) jobs.push(jelly.library('all', { sort: 'Random', limit: 60 }).then((l) => fromJelly(l, null)));
    if (src.has('recent')) jobs.push(jelly.library('all', { sort: 'DateCreated', order: 'desc', limit: 30 }).then((l) => fromJelly(l, 'Recently Added')));
    if (src.has('unwatched')) jobs.push(jelly.library('movies', { sort: 'Random', unwatched: true, limit: 40 }).then((l) => fromJelly(l, null)));
    if (src.has('toprated')) jobs.push(jelly.library('all', { sort: 'CommunityRating', order: 'desc', limit: 40 }).then((l) => fromJelly(l, 'Top Rated')));
    if (src.has('mylist')) jobs.push(jelly.myList('home', 60).then((l) => fromJelly(l, 'My List')));
  }
  if (src.has('upcoming') && tmdb.configured()) {
    jobs.push(tmdb.upcoming().then((l) => l.map((i) => ({ ...i, kind: 'image', label: look.texts.soon || 'COMING SOON', soon: true, releaseText: i.release ? new Date(i.release + 'T12:00:00').toLocaleDateString('en-US', { month: 'long', day: 'numeric' }) : '' }))));
  }
  for (const r of await Promise.allSettled(jobs)) if (r.status === 'fulfilled') out.push(...r.value);
  let list = out.filter((i) => ratingOk(i.rating, look.idle.maxRating));
  const g = (look.idle.genres || []).map((x) => x.toLowerCase());
  if (g.length) list = list.filter((i) => i.custom || (i.genres || []).some((x) => g.includes(x.toLowerCase())));
  // Your own posters (in season, for this frame).
  if (src.has('custom') || !list.length) {
    list.push(...media.filter((m) => m.idle && forProfile(m, id) && inSeason(m) && !busy.has(m.id)).map(slideOf));
  }
  // No repeats.
  const seen = new Set();
  list = list.filter((i) => (seen.has(i.poster) ? false : seen.add(i.poster)));
  if (look.idle.shuffle !== false) list.sort(() => Math.random() - 0.5);
  idleCache.set(id, { at: Date.now(), look: look.idle, list });
  return list;
}

export function clearIdle() { idleCache.clear(); }
