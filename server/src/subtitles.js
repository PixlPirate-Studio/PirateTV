// Subtitles straight from OpenSubtitles — no Jellyfin plugin needed.
// Downloaded subtitles are saved in /config/subtitles and shown in the player like any other track.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { DIRS, getSettings } from './store.js';

// The OpenSubtitles app key lives in PirateTV's settings (or the OPENSUBTITLES_API_KEY variable), never in the code.
const ENV_KEY = process.env.OPENSUBTITLES_API_KEY || '';
const API = 'https://api.opensubtitles.com/api/v1';
const UA = 'PirateTV v0.2';
const ROOT = path.join(DIRS.config, 'subtitles');
fs.mkdirSync(ROOT, { recursive: true });

let token = '';
let tokenAt = 0;

function cfg() { return getSettings().opensubtitles || {}; }
function apiKey() {
  const k = cfg().apiKey || ENV_KEY;
  if (!k) throw new Error('Add your OpenSubtitles app key on the PirateTV settings page first');
  return k;
}

function headers(withAuth = false) {
  const h = { 'Api-Key': apiKey(), 'User-Agent': UA, Accept: 'application/json', 'Content-Type': 'application/json' };
  if (withAuth && token) h.Authorization = `Bearer ${token}`;
  return h;
}

// Logging in is optional; it only raises the daily download limit.
async function login() {
  const { username, password } = cfg();
  if (!username || !password) return;
  if (token && Date.now() - tokenAt < 20 * 3600e3) return;
  const r = await fetch(`${API}/login`, { method: 'POST', headers: headers(), body: JSON.stringify({ username, password }) });
  if (r.ok) { token = (await r.json()).token || ''; tokenAt = Date.now(); }
}

const LANG2 = { eng: 'en', spa: 'es', fre: 'fr', fra: 'fr', ger: 'de', deu: 'de', ita: 'it', por: 'pt-PT', jpn: 'ja', dut: 'nl', nld: 'nl', swe: 'sv', rus: 'ru', chi: 'zh-CN', kor: 'ko', ara: 'ar' };
export function lang2(l) { return LANG2[l] || l || 'en'; }

// ids: { imdb, tmdb, season, episode, query, isEpisode }
export async function search(ids, language = 'eng') {
  const q = new URLSearchParams({ languages: lang2(language) });
  const imdbNum = ids.imdb ? String(ids.imdb).replace(/^tt/, '').replace(/^0+/, '') : '';
  if (ids.isEpisode) {
    if (imdbNum) q.set('parent_imdb_id', imdbNum);
    else if (ids.tmdb) q.set('parent_tmdb_id', ids.tmdb);
    else if (ids.query) q.set('query', ids.query);
    if (ids.season != null) q.set('season_number', ids.season);
    if (ids.episode != null) q.set('episode_number', ids.episode);
  } else {
    if (imdbNum) q.set('imdb_id', imdbNum);
    else if (ids.tmdb) q.set('tmdb_id', ids.tmdb);
    else if (ids.query) q.set('query', ids.query);
  }
  q.sort(); // OpenSubtitles asks for parameters in alphabetical order
  const r = await fetch(`${API}/subtitles?${q}`, { headers: headers() });
  if (!r.ok) throw new Error(`OpenSubtitles said ${r.status}`);
  const data = await r.json();
  return (data.data || []).flatMap((s) => (s.attributes?.files || []).slice(0, 1).map((f) => ({
    id: String(f.file_id),
    name: s.attributes.release || f.file_name || 'Subtitle',
    provider: 'OpenSubtitles',
    format: 'srt',
    downloads: s.attributes.download_count || 0,
    rating: s.attributes.ratings || null,
    hearingImpaired: !!s.attributes.hearing_impaired,
    language: s.attributes.language,
  }))).sort((a, b) => b.downloads - a.downloads).slice(0, 40);
}

// Turns an .srt file into WebVTT, which the app reads.
export function srtToVtt(srt) {
  const body = srt.replace(/^﻿/, '').replace(/\r\n/g, '\n')
    .replace(/(\d{2}:\d{2}:\d{2}),(\d{3})/g, '$1.$2');
  return body.trimStart().startsWith('WEBVTT') ? body : 'WEBVTT\n\n' + body;
}

const safeKey = (k) => String(k).replace(/[^\w.-]+/g, '_').slice(0, 100);

export async function download(key, fileId, language = 'eng', title = '') {
  await login().catch(() => {});
  const r = await fetch(`${API}/download`, { method: 'POST', headers: headers(true), body: JSON.stringify({ file_id: Number(fileId) }) });
  const data = await r.json().catch(() => ({}));
  if (!r.ok || !data.link) {
    if (r.status === 406 || /quota|limit/i.test(data.message || '')) throw new Error("Today's subtitle download limit is used up. It resets at midnight UTC.");
    throw new Error(data.message || `OpenSubtitles said ${r.status}`);
  }
  const file = await fetch(data.link);
  if (!file.ok) throw new Error('Could not download the subtitle file');
  const vtt = srtToVtt(await file.text());
  const dir = path.join(ROOT, safeKey(key));
  fs.mkdirSync(dir, { recursive: true });
  const name = `${language}-${fileId}.vtt`;
  fs.writeFileSync(path.join(dir, name), vtt);
  fs.writeFileSync(path.join(dir, name + '.json'), JSON.stringify({ language, title, at: Date.now() }));
  return localTracks(key).find((t) => t.file === name);
}

// Subtitles you downloaded before for this title, as player tracks.
export function localTracks(key) {
  const dir = path.join(ROOT, safeKey(key));
  if (!fs.existsSync(dir)) return [];
  return fs.readdirSync(dir).filter((f) => f.endsWith('.vtt')).sort().map((f, i) => {
    let meta = {};
    try { meta = JSON.parse(fs.readFileSync(path.join(dir, f + '.json'), 'utf8')); } catch {}
    const lang = f.split('-')[0];
    return {
      index: 90000 + Number(crypto.createHash('md5').update(f).digest().readUInt16BE(0)) + i,
      language: lang,
      title: `${(meta.title || lang).toString().slice(0, 50)} (downloaded)`,
      isText: true, isDefault: false, isForced: false, external: true,
      url: `/api/subs/${encodeURIComponent(safeKey(key))}/${encodeURIComponent(f)}`,
      file: f,
    };
  });
}

export function filePath(key, name) {
  if (!/^[\w.-]+\.vtt$/.test(name)) return null;
  const p = path.join(ROOT, safeKey(key), name);
  return fs.existsSync(p) ? p : null;
}
