// Kodi video add-ons (like Cumination), run by PirateTV itself.
//
// The add-on's Python code runs under a small "pretend Kodi" (server/kodi/shim) that collects the menus
// it builds and the video link it picks. The Apple TV app shows the menus; videos play through the server.
import fs from 'node:fs';
import path from 'node:path';
import { spawn, execFile } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { DIRS, getSettings, saveSettings } from './store.js';

const HOME = path.join(DIRS.config, 'kodi');
const ADDONS = path.join(HOME, 'addons');
const RUNNER = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', 'kodi', 'runner.py');
fs.mkdirSync(ADDONS, { recursive: true });

// Where add-ons come from. Kodi's own collection is used for helper libraries.
const DEFAULT_REPOS = [
  { name: 'Dobbelina', info: 'https://raw.githubusercontent.com/dobbelina/repository.dobbelina/master/addons.xml', datadir: 'https://raw.githubusercontent.com/dobbelina/repository.dobbelina/master/' },
  { name: 'ResolveURL', info: 'https://raw.githubusercontent.com/Gujal00/smrzips/master/addons.xml', datadir: 'https://raw.githubusercontent.com/Gujal00/smrzips/master/zips/' },
  { name: 'Kodi', info: 'https://mirrors.kodi.tv/addons/omega/addons.xml', datadir: 'https://mirrors.kodi.tv/addons/omega/' },
];
export const repos = () => [...DEFAULT_REPOS, ...(getSettings().kodi?.repos || [])];

// Parts of Kodi that PirateTV provides itself (or Python already has), so they're never downloaded.
const BUILT_IN = new Set([
  'xbmc.python', 'xbmc.gui', 'xbmc.addon', 'xbmc.metadata', 'xbmc.json', 'kodi.resource', 'inputstream.adaptive', 'inputstream.ffmpegdirect',
  'script.module.six', 'script.module.kodi-six', 'script.module.requests', 'script.module.urllib3', 'script.module.chardet',
  'script.module.idna', 'script.module.certifi', 'script.module.websocket', 'script.module.inputstreamhelper', 'script.common.plugin.cache',
]);

// ---- reading repositories ----

const repoCache = new Map(); // info url -> { at, addons: Map(id -> {id, name, version, requires, summary, type}) }
function parseAddons(xml) {
  const out = new Map();
  for (const m of xml.matchAll(/<addon\b([^>]*)>([\s\S]*?)<\/addon>/g)) {
    const attr = (k) => (m[1].match(new RegExp(`\\b${k}\\s*=\\s*"([^"]*)"`)) || [])[1] || '';
    const id = attr('id');
    if (!id) continue;
    const body = m[2];
    // Optional extras (like YouTube support in the link resolver) are skipped.
    const py = (body.match(/<import\b[^>]*addon\s*=\s*"xbmc\.python"[^>]*version\s*=\s*"([^"]+)"/) || [])[1] || '';
    const requires = [...body.matchAll(/<import\b([^>]*)>/g)].filter((x) => !/optional\s*=\s*"true"/.test(x[1])).map((x) => (x[1].match(/addon\s*=\s*"([^"]+)"/) || [])[1]).filter(Boolean);
    const type = (body.match(/point\s*=\s*"(xbmc\.python\.pluginsource|xbmc\.python\.module|xbmc\.addon\.repository)"/) || [])[1] || '';
    const provides = (body.match(/<provides>([^<]*)<\/provides>/) || [])[1] || '';
    const summary = (body.match(/<summary[^>]*lang="en[^"]*"[^>]*>([\s\S]*?)<\/summary>/) || body.match(/<summary[^>]*>([\s\S]*?)<\/summary>/) || [])[1] || '';
    const prev = out.get(id);
    const item = { id, name: attr('name').replace(/\[\/?[A-Z][^\]]*\]/gi, '') || id, version: attr('version'), requires, type, provides, summary: summary.trim(), python3: !py || parseInt(py, 10) >= 3 };
    if (!prev || newer(item.version, prev.version)) out.set(id, item);
  }
  return out;
}
const newer = (a, b) => {
  const pa = String(a).split(/[.~+-]/).map((x) => parseInt(x, 10) || 0), pb = String(b).split(/[.~+-]/).map((x) => parseInt(x, 10) || 0);
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) if ((pa[i] || 0) !== (pb[i] || 0)) return (pa[i] || 0) > (pb[i] || 0);
  return false;
};

async function readRepo(r) {
  const hit = repoCache.get(r.info);
  if (hit && Date.now() - hit.at < 30 * 60e3) return hit.addons;
  const res = await fetch(r.info, { signal: AbortSignal.timeout(30000) });
  if (!res.ok) throw new Error(`${r.name}: ${res.status}`);
  const addons = parseAddons(await res.text());
  repoCache.set(r.info, { at: Date.now(), addons });
  return addons;
}

async function find(id) {
  for (const r of repos()) {
    try {
      const a = (await readRepo(r)).get(id);
      if (a) return { repo: r, addon: a };
    } catch (e) { console.warn('Kodi repository', r.name, e.message); }
  }
  return null;
}

// Video add-ons you can install (from every repository except Kodi's own big one).
export async function catalog() {
  const out = [];
  for (const r of repos().filter((x) => x.name !== 'Kodi')) {
    try {
      for (const a of (await readRepo(r)).values()) {
        // Only add-ons made for today's Kodi (Python 3): old ones like Ultimate Whitecream can't run anymore.
        if (a.type === 'xbmc.python.pluginsource' && /video/.test(a.provides || 'video') && a.python3 && !/link_tester/.test(a.id)) out.push({ ...a, repo: r.name, installed: installedVersion(a.id) });
      }
    } catch (e) { out.push({ error: `${r.name}: ${e.message}` }); }
  }
  return out;
}

// ---- installing ----

function installedVersion(id) {
  try { return (fs.readFileSync(path.join(ADDONS, id, 'addon.xml'), 'utf8').match(/<addon\b[^>]*\bversion\s*=\s*"([^"]+)"/) || [])[1] || null; } catch { return null; }
}

const unzip = (zip, dest) => new Promise((ok, bad) => execFile('python3', ['-m', 'zipfile', '-e', zip, dest], (e) => (e ? bad(e) : ok())));

async function download(repo, addon) {
  const name = `${addon.id}-${addon.version}.zip`;
  const tries = [`${repo.datadir}${addon.id}/${name}`, `${repo.datadir}zips/${addon.id}/${name}`, `${repo.datadir}${name}`];
  for (const url of tries) {
    const res = await fetch(url, { signal: AbortSignal.timeout(120000) }).catch(() => null);
    if (!res?.ok) continue;
    const tmp = path.join(HOME, name);
    fs.writeFileSync(tmp, Buffer.from(await res.arrayBuffer()));
    const stage = path.join(HOME, 'stage-' + addon.id);
    fs.rmSync(stage, { recursive: true, force: true });
    await unzip(tmp, stage);
    fs.rmSync(tmp, { force: true });
    const inner = fs.existsSync(path.join(stage, addon.id)) ? path.join(stage, addon.id) : stage;
    fs.rmSync(path.join(ADDONS, addon.id), { recursive: true, force: true });
    fs.renameSync(inner, path.join(ADDONS, addon.id));
    fs.rmSync(stage, { recursive: true, force: true });
    return;
  }
  throw new Error(`Couldn't download ${addon.name}`);
}

const progress = new Map(); // id -> text
export const installing = () => Object.fromEntries(progress);

// Installs (or updates) an add-on and everything it needs.
export async function install(id, seen = new Set(), top = id) {
  if (BUILT_IN.has(id) || seen.has(id)) return;
  seen.add(id);
  const found = await find(id);
  if (!found) {
    if (id === top) throw new Error(`Couldn't find ${id} in the add-on repositories`);
    console.warn('Kodi add-on: no source for', id, '(skipped)');
    return;
  }
  for (const dep of found.addon.requires) await install(dep, seen, top);
  const have = installedVersion(id);
  if (have && !newer(found.addon.version, have)) return;
  progress.set(top, `Getting ${found.addon.name}…`);
  try { await download(found.repo, found.addon); } finally { if (id === top) progress.delete(top); }
}

export async function update() {
  const ids = fs.readdirSync(ADDONS).filter((n) => n.startsWith('plugin.'));
  const done = [];
  for (const id of ids) {
    const before = installedVersion(id);
    try { await install(id); } catch (e) { console.warn('Kodi update', id, e.message); }
    // Also refresh what it uses.
    const after = installedVersion(id);
    done.push({ id, before, after });
  }
  return done;
}

export function remove(id) {
  if (!/^[\w.-]+$/.test(id)) return;
  fs.rmSync(path.join(ADDONS, id), { recursive: true, force: true });
  fs.rmSync(path.join(HOME, 'userdata', 'addon_data', id), { recursive: true, force: true });
}

export function installed() {
  if (!fs.existsSync(ADDONS)) return [];
  return fs.readdirSync(ADDONS).filter((n) => n.startsWith('plugin.video.') || n.startsWith('plugin.program.')).map((id) => {
    let name = id, summary = '';
    try {
      const x = fs.readFileSync(path.join(ADDONS, id, 'addon.xml'), 'utf8');
      name = ((x.match(/<addon\b[^>]*\bname\s*=\s*"([^"]+)"/) || [])[1] || id).replace(/\[\/?[A-Z][^\]]*\]/gi, '');
      summary = ((x.match(/<summary[^>]*>([\s\S]*?)<\/summary>/) || [])[1] || '').trim();
    } catch {}
    const icon = ['icon.png', 'resources/icon.png', 'icon.jpg'].find((f) => fs.existsSync(path.join(ADDONS, id, f)));
    const fanart = ['fanart.jpg', 'resources/fanart.jpg', 'fanart.png'].find((f) => fs.existsSync(path.join(ADDONS, id, f)));
    return { id, name, summary, version: installedVersion(id), icon: icon ? fileUrl(path.join(ADDONS, id, icon)) : null, fanart: fanart ? fileUrl(path.join(ADDONS, id, fanart)) : null };
  });
}

// ---- running a step ----

const fileUrl = (p) => `/api/kodi/file?p=${encodeURIComponent(path.relative(HOME, p))}`;
export function filePath(rel) {
  const p = path.resolve(HOME, String(rel || ''));
  return p.startsWith(HOME + path.sep) && fs.existsSync(p) ? p : null;
}
function art(v) {
  if (!v || typeof v !== 'string') return null;
  if (/^https?:\/\//i.test(v)) {
    // Through the server, like Kodi fetches it: many sites only hand out their pictures with the
    // headers the add-on gave (after "|") or with their own site as the Referer.
    const [u, extra] = v.split('|');
    const h = {};
    if (extra) for (const part of extra.split('&')) {
      const i = part.indexOf('=');
      if (i > 0) try { h[decodeURIComponent(part.slice(0, i))] = decodeURIComponent(part.slice(i + 1)); } catch {}
    }
    return `/api/kodi/img?u=${encodeURIComponent(u)}${Object.keys(h).length ? `&h=${encodeURIComponent(JSON.stringify(h))}` : ''}`;
  }
  if (v.startsWith(HOME)) return fileUrl(v);
  if (v.startsWith('special://home/')) return fileUrl(path.join(HOME, v.slice('special://home/'.length)));
  return null; // Kodi's built-in pictures like DefaultFolder.png
}

const listCache = new Map(); // addon|url -> { at, result }  (back/forward through menus feels instant)

// Runs the add-on at one address. answers: replies to questions it asked (a choice number, or typed text).
// Add-ons kept running because they serve the video themselves. Only the newest two are kept,
// and each is stopped after 4 hours at most.
const helpers = [];
function keepHelper(addon, p) {
  const h = { addon, p, timer: setTimeout(() => p.kill('SIGKILL'), 4 * 3600e3) };
  h.timer.unref?.();
  p.on('close', () => { const i = helpers.indexOf(h); if (i >= 0) helpers.splice(i, 1); clearTimeout(h.timer); });
  helpers.push(h);
  while (helpers.length > 2) { const old = helpers.shift(); clearTimeout(old.timer); old.p.kill('SIGKILL'); }
}

export async function run(addon, url, answers = [], context = {}) {
  if (!/^[\w.-]+$/.test(addon) || !fs.existsSync(path.join(ADDONS, addon))) throw new Error('That add-on isn\'t installed');
  const key = `${addon}|${url}`;
  const hit = !answers.length && listCache.get(key);
  if (hit && Date.now() - hit.at < 5 * 60e3) return hit.result;
  const raw = await new Promise((resolve, reject) => {
    const p = spawn('python3', [RUNNER], { env: { ...process.env, KODI_HOME: HOME, PYTHONDONTWRITEBYTECODE: '1' } });
    let out = '', err = '', done = false;
    const finish = (fn, v) => { if (!done) { done = true; clearTimeout(timer); fn(v); } };
    const timer = setTimeout(() => { p.kill('SIGKILL'); finish(reject, new Error('The add-on took too long to answer')); }, 90000);
    const tryLine = () => {
      const line = out.split('\n').reverse().find((l) => l.startsWith('@@PIRATETV@@') && l.trim().endsWith('}'));
      if (!line) return false;
      let parsed;
      try { parsed = JSON.parse(line.slice('@@PIRATETV@@'.length)); } catch { return false; }
      // A video served by the add-on's own little server: keep the add-on running while you watch.
      if (/^https?:\/\/(127\.0\.0\.1|localhost)[:/]/.test(parsed.resolved?.url || '')) keepHelper(addon, p);
      finish(resolve, parsed);
      return true;
    };
    p.stdout.on('data', (d) => { out += d; if (out.includes('@@PIRATETV@@')) tryLine(); });
    p.stderr.on('data', (d) => { err += d; if (err.length > 20000) err = err.slice(-10000); });
    p.on('error', (e) => finish(reject, e));
    p.on('close', () => {
      if (done) return;
      if (!tryLine()) { console.warn('Kodi add-on error:', err.slice(-1500)); finish(reject, new Error('The add-on stopped unexpectedly')); }
    });
    p.stdin.end(JSON.stringify({ addon, url, answers, context }));
  });
  if (raw.error) console.warn('Kodi add-on', addon, raw.error);
  const result = {
    items: (raw.items || []).map((i) => ({
      label: i.label || 'Untitled', label2: i.label2 || '', url: i.url, folder: !!i.folder, playable: !!i.playable,
      thumb: art(i.art?.thumb) || art(i.art?.poster) || art(i.art?.icon), fanart: art(i.art?.fanart), plot: i.plot || '', duration: i.duration || '',
      context: (i.context || []).map(([label, cmd]) => ({ label, url: (String(cmd).match(/plugin:\/\/[^",)]+/) || [])[0] })).filter((c) => c.url),
    })).filter((i) => i.url && i.url.startsWith('plugin://')),
    resolved: raw.resolved || null,
    redirect: raw.redirect || null,
    refresh: !!raw.refresh,
    ask: raw.ask || null,
    notes: [...new Set(raw.notes || [])].filter(Boolean).slice(0, 3),
    // The add-on's own error (shortened), so it can be passed on if something needs fixing.
    // When the page still came back with videos, the add-on only tripped near the end (usually
    // looking for a "Next page" link that isn't there), like Kodi, show the videos without the warning.
    error: raw.error && !(raw.items || []).length && !raw.resolved ? `The add-on had a problem with this page (${String(raw.error).slice(0, 160)})` : null,
    title: raw.category || null,
  };
  if (result.items.length && !result.ask) {
    listCache.set(key, { at: Date.now(), result });
    if (listCache.size > 200) listCache.delete(listCache.keys().next().value);
  }
  return result;
}

export function addRepo(link) {
  const info = String(link || '').trim();
  if (!/^https?:\/\/.+\.xml$/i.test(info)) throw new Error('Paste the link to the repository\'s addons.xml file');
  const datadir = info.replace(/addons\.xml$/i, '');
  const list = getSettings().kodi?.repos || [];
  if (!list.some((r) => r.info === info)) list.push({ name: new URL(info).hostname, info, datadir });
  saveSettings({ kodi: { ...(getSettings().kodi || {}), repos: list } });
}


// ---- add-on pictures (fetched by the server with the right headers, kept in memory for a while) ----
const IMG_UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15';
const imgCache = new Map(); // url -> { type, buf }
let imgBytes = 0;
export async function image(u, extra = {}) {
  if (!/^https?:\/\//i.test(u)) return null;
  const hit = imgCache.get(u);
  if (hit) { imgCache.delete(u); imgCache.set(u, hit); return hit; }
  let origin = '';
  try { origin = new URL(u).origin + '/'; } catch { return null; }
  const tries = [
    { 'User-Agent': IMG_UA, Accept: 'image/avif,image/webp,image/*,*/*;q=0.8', Referer: origin, ...extra },
    { 'User-Agent': IMG_UA, Accept: 'image/*,*/*;q=0.8', ...extra },
    { 'User-Agent': 'Kodi/21.0 (Linux; Android 12) App_Bitness/64', ...extra },
  ];
  for (const headers of tries) {
    try {
      const r = await fetch(u, { headers, redirect: 'follow', signal: AbortSignal.timeout(12000) });
      const type = r.headers.get('content-type') || '';
      if (!r.ok || !/^image\//i.test(type)) continue;
      const buf = Buffer.from(await r.arrayBuffer());
      const entry = { type, buf };
      imgCache.set(u, entry); imgBytes += buf.length;
      while (imgBytes > 80e6 && imgCache.size) { const [k, e] = imgCache.entries().next().value; imgCache.delete(k); imgBytes -= e.buf.length; }
      return entry;
    } catch {}
  }
  return null;
}
