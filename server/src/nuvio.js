// Nuvio providers (the scraper add-ons from the Nuvio app, also used by StreamLah).
// Each provider is a small JavaScript file with getStreams(tmdbId, type, season, episode) that
// returns playable links. Add a provider list (its manifest.json address) on the server web page;
// the links show up next to your Stremio add-ons when you pick a movie or episode.
import vm from 'node:vm';
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
import { getSettings, DIRS } from './store.js';
import * as tmdb from './tmdb.js';

const nodeRequire = createRequire(import.meta.url);
const CACHE = path.join(DIRS.cache, 'nuvio');
const manifests = new Map(); // repo url -> { at, list }
const code = new Map();      // file url -> { at, text }
const HOUR = 3600e3;

export const repos = () => (getSettings().nuvio?.repos || []).filter(Boolean);
const disabled = () => new Set(getSettings().nuvio?.disabled || []);

async function getText(url, ms = 15000) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), ms);
  try {
    const r = await fetch(url, { signal: ctrl.signal, headers: { 'User-Agent': 'PirateTV' } });
    if (!r.ok) throw new Error(`${url} answered ${r.status}`);
    return await r.text();
  } finally { clearTimeout(timer); }
}

/** A repo's providers: [{ id, name, file, types, logo, repo }]. */
export async function providers(repo) {
  const hit = manifests.get(repo);
  if (hit && Date.now() - hit.at < 6 * HOUR) return hit.list;
  const raw = JSON.parse(await getText(repo));
  const arr = Array.isArray(raw) ? raw : raw.scrapers || raw.providers || [];
  const base = repo.replace(/[^/]*$/, '');
  const list = arr.filter((p) => p && p.filename && p.enabled !== false).map((p) => ({
    id: String(p.id || p.name), name: String(p.name || p.id), file: new URL(p.filename, base).href,
    types: p.supportedTypes || ['movie', 'tv'], logo: p.logo || null, repo, description: p.description || '',
  }));
  manifests.set(repo, { at: Date.now(), list });
  return list;
}

export async function allProviders() {
  const out = [];
  for (const r of repos()) {
    try { out.push(...(await providers(r))); } catch (e) { console.warn('Nuvio list failed:', r, e.message); }
  }
  const off = disabled();
  return out.map((p) => ({ ...p, enabled: !off.has(p.id) }));
}

async function source(file) {
  const hit = code.get(file);
  if (hit && Date.now() - hit.at < 6 * HOUR) return hit.text;
  let text;
  try {
    text = await getText(file);
    fs.mkdirSync(CACHE, { recursive: true });
    fs.writeFileSync(path.join(CACHE, encodeURIComponent(file)), text);
  } catch (e) {
    try { text = fs.readFileSync(path.join(CACHE, encodeURIComponent(file)), 'utf8'); } catch { throw e; }
  }
  code.set(file, { at: Date.now(), text });
  return text;
}

// The modules providers expect from the Nuvio app, mapped to what the server has.
function shimRequire(name) {
  if (/^cheerio/.test(name)) return nodeRequire('cheerio');
  if (name === 'crypto-js') return nodeRequire('crypto-js');
  if (name === 'crypto') return nodeRequire('node:crypto');
  if (name === 'buffer') return { Buffer };
  throw new Error(`This provider needs "${name}", which PirateTV doesn't have`);
}

/** Runs one provider's getStreams in its own sandbox, with a time limit. */
async function run(p, args, ms = 25000) {
  const text = await source(p.file);
  const module = { exports: {} };
  const quiet = { log() {}, info() {}, debug() {}, warn() {}, error() {} };
  const ctx = vm.createContext({
    module, exports: module.exports, require: shimRequire, console: quiet, fetch, Headers, Request, Response,
    URL, URLSearchParams, AbortController, TextEncoder, TextDecoder, atob, btoa, Buffer,
    setTimeout, clearTimeout, setInterval, clearInterval, Promise, globalThis: undefined,
  });
  ctx.globalThis = ctx;
  vm.runInContext(text, ctx, { filename: p.file, timeout: 5000 });
  const fn = module.exports.getStreams || ctx.getStreams;
  if (typeof fn !== 'function') throw new Error('No getStreams in this provider');
  return Promise.race([
    Promise.resolve(fn(...args)),
    new Promise((_, rej) => setTimeout(() => rej(new Error('took too long')), ms)),
  ]);
}

const tmdbCache = new Map();
async function tmdbId(type, imdb) {
  if (tmdbCache.has(imdb)) return tmdbCache.get(imdb);
  const id = await tmdb.findByImdb(imdb, type === 'movie' ? 'movie' : 'tv');
  if (id) tmdbCache.set(imdb, id);
  return id;
}

/**
 * Links from every enabled provider for a Stremio-style id: "tt0133093" (movie) or
 * "tt0903747:1:2" (episode). Same shape as add-on streams, grouped by provider.
 */
export async function streams(type, id) {
  const list = (await allProviders()).filter((p) => p.enabled);
  if (!list.length || !tmdb.configured()) return [];
  let parts = String(id).split(':');
  let tid = null;
  if (/^tmdb$/i.test(parts[0])) { tid = parts[1]; parts = parts.slice(1); } // "tmdb:550" or "tmdb:1399:2:3"
  else if (/^tt\d+$/.test(parts[0])) tid = await tmdbId(type, parts[0]).catch(() => null);
  const [, season, episode] = parts;
  if (!tid) return [];
  const kind = type === 'movie' ? 'movie' : 'tv';
  const args = kind === 'movie' ? [String(tid), 'movie', null, null] : [String(tid), 'tv', Number(season) || 1, Number(episode) || 1];
  const out = [];
  await Promise.all(list.filter((p) => p.types.includes(kind)).map(async (p) => {
    try {
      const res = await run(p, args);
      for (const s of Array.isArray(res) ? res : []) {
        if (!s?.url || !/^https?:/i.test(s.url)) continue;
        const label = [s.title || s.name, s.quality].filter(Boolean).join(' — ');
        out.push({ addon: `${p.name} (Nuvio)`, label, kind: 'url', url: s.url, headers: s.headers || null });
      }
    } catch (e) {
      console.warn(`Nuvio provider ${p.name} failed: ${e.message}`);
    }
  }));
  return out;
}
