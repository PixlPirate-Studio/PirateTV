// Live TV: loads the channel list (M3U or Xtream Codes) and the TV guide (XMLTV).
import crypto from 'node:crypto';
import zlib from 'node:zlib';
import { Readable } from 'node:stream';
import sax from 'sax';
import { getSettings, getState, cacheFile, readJson, writeJson, base } from './store.js';

let channels = readJson(cacheFile('channels.json'), []);
let guide = readJson(cacheFile('guide.json'), {}); // channelId -> [programme]
let lastRefresh = 0;
let refreshing = null;
let lastError = '';

const hash = (s) => crypto.createHash('sha1').update(s).digest('hex').slice(0, 12);

function headers(src) {
  const ua = src?.userAgent || getSettings().iptv.userAgent;
  return ua ? { 'User-Agent': ua } : {};
}

// Every channel list: the main one (the original settings) plus any others you've added, each with
// an optional name. The main list keeps its old channel ids, so favorites and recordings stay put.
export function sources() {
  const cfg = getSettings().iptv;
  const main = { id: 'main', name: cfg.name || '', type: cfg.type, m3uUrl: cfg.m3uUrl, epgUrl: cfg.epgUrl, xtream: cfg.xtream || {}, userAgent: cfg.userAgent };
  const extra = (cfg.extra || []).map((x, i) => ({ id: x.id || `list${i + 2}`, name: x.name || '', type: x.type === 'xtream' ? 'xtream' : 'm3u', m3uUrl: x.m3uUrl || '', epgUrl: x.epgUrl || '', xtream: x.xtream || {}, userAgent: x.userAgent || '' }));
  return [main, ...extra].filter((x) => (x.type === 'xtream' ? x.xtream?.server : x.m3uUrl));
}
const sourceLabel = (src, i) => src.name || (src.type === 'xtream' ? (() => { try { return new URL(base(src.xtream.server)).hostname; } catch { return `List ${i + 1}`; } })() : `List ${i + 1}`);

function parseAttrs(s) {
  const out = {};
  const re = /([\w-]+)="([^"]*)"/g;
  let m;
  while ((m = re.exec(s))) out[m[1].toLowerCase()] = m[2];
  return out;
}

export function parseM3U(text) {
  const lines = text.split(/\r?\n/);
  const list = [];
  let epgUrl = '';
  let pending = null;
  for (const raw of lines) {
    const line = raw.trim();
    if (!line) continue;
    if (line.startsWith('#EXTM3U')) {
      const a = parseAttrs(line);
      epgUrl = a['url-tvg'] || a['x-tvg-url'] || '';
    } else if (line.startsWith('#EXTINF')) {
      const comma = line.lastIndexOf(',');
      const attrs = parseAttrs(line.slice(0, comma));
      pending = {
        name: line.slice(comma + 1).trim() || attrs['tvg-name'] || 'Channel',
        tvgId: attrs['tvg-id'] || '',
        logo: attrs['tvg-logo'] || '',
        group: attrs['group-title'] || 'Other',
        chno: attrs['tvg-chno'] || attrs['channel-number'] || '',
        // Catch-up ("Start Over"): some providers let you watch shows that already started or aired.
        catchup: attrs.catchup || attrs['catchup-type'] || (attrs['timeshift'] || attrs['tvg-rec'] ? 'default' : ''),
        catchupSource: attrs['catchup-source'] || '',
        catchupDays: Number(attrs['catchup-days'] || attrs['timeshift'] || attrs['tvg-rec'] || 0),
      };
    } else if (!line.startsWith('#') && pending) {
      list.push({ ...pending, url: line });
      pending = null;
    }
  }
  return { list, epgUrl };
}

async function loadM3U(cfg) {
  const res = await fetch(cfg.m3uUrl, { headers: headers(cfg) });
  if (!res.ok) throw new Error(`Playlist download failed (${res.status})`);
  return parseM3U(await res.text());
}

async function loadXtream(cfg) {
  const s = base(cfg.xtream.server);
  const q = `username=${encodeURIComponent(cfg.xtream.username)}&password=${encodeURIComponent(cfg.xtream.password)}`;
  const get = async (action) => {
    const r = await fetch(`${s}/player_api.php?${q}&action=${action}`, { headers: headers(cfg) });
    if (!r.ok) throw new Error(`Xtream ${action} failed (${r.status})`);
    return r.json();
  };
  const [cats, streams] = await Promise.all([get('get_live_categories'), get('get_live_streams')]);
  const catName = Object.fromEntries((cats || []).map((c) => [String(c.category_id), c.category_name]));
  const u = encodeURIComponent(cfg.xtream.username), p = encodeURIComponent(cfg.xtream.password);
  const list = (streams || []).map((st) => ({
    name: st.name,
    tvgId: st.epg_channel_id || '',
    logo: st.stream_icon || '',
    group: catName[String(st.category_id)] || 'Other',
    chno: st.num ? String(st.num) : '',
    url: `${s}/live/${u}/${p}/${st.stream_id}.ts`,
    catchup: Number(st.tv_archive) === 1 ? 'xc' : '',
    catchupDays: Number(st.tv_archive_duration || 0),
    streamId: st.stream_id,
  }));
  return { list, epgUrl: `${s}/xmltv.php?${q}` };
}

// XMLTV dates look like "20261206193000 +0000"
export function xmltvDate(s) {
  const m = /^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})?\s*([+-]\d{4})?/.exec(s || '');
  if (!m) return 0;
  const [, Y, Mo, D, h, mi, sec = '00', tz = '+0000'] = m;
  const off = (Number(tz.slice(1, 3)) * 60 + Number(tz.slice(3))) * (tz[0] === '-' ? -1 : 1);
  return Date.UTC(+Y, +Mo - 1, +D, +h, +mi, +sec) - off * 60000;
}

async function loadGuide(epgUrl, chans, src) {
  if (!epgUrl) return {};
  const res = await fetch(epgUrl, { headers: headers(src) });
  if (!res.ok) throw new Error(`Guide download failed (${res.status})`);
  let body = Readable.fromWeb(res.body);
  const gz = epgUrl.split('?')[0].endsWith('.gz') || (res.headers.get('content-type') || '').includes('gzip');
  if (gz) body = body.pipe(zlib.createGunzip());

  // Match guide channels to playlist channels by tvg-id first, then by name.
  const byTvg = new Map();
  const byName = new Map();
  for (const c of chans) {
    if (c.tvgId) byTvg.set(c.tvgId.toLowerCase(), c.id);
    byName.set(c.name.toLowerCase(), c.id);
  }
  const xmlToOurs = new Map();
  const from = Date.now() - 6 * 3600e3;
  const to = Date.now() + 48 * 3600e3;
  const out = {};

  await new Promise((resolve, reject) => {
    const p = sax.createStream(false, { lowercase: true, trim: true });
    let curChan = null, prog = null, field = null;
    p.on('opentag', (n) => {
      if (n.name === 'channel') curChan = { xid: n.attributes.id, names: [] };
      else if (n.name === 'display-name' && curChan) field = 'dname';
      else if (n.name === 'programme') {
        prog = { xid: n.attributes.channel, start: xmltvDate(n.attributes.start), stop: xmltvDate(n.attributes.stop), title: '', desc: '', category: '', episode: '', icon: '' };
      } else if (prog && ['title', 'desc', 'category', 'sub-title'].includes(n.name)) field = n.name;
      else if (prog && n.name === 'episode-num') field = 'episode';
      else if (prog && n.name === 'icon') prog.icon = n.attributes.src || '';
    });
    p.on('text', (t) => {
      if (!field) return;
      if (field === 'dname' && curChan) curChan.names.push(t);
      else if (prog) {
        if (field === 'sub-title') prog.subtitle = t;
        else if (!prog[field]) prog[field] = t;
      }
    });
    p.on('closetag', (name) => {
      field = null;
      if (name === 'channel' && curChan) {
        const id = byTvg.get(String(curChan.xid).toLowerCase()) || curChan.names.map((n) => byName.get(n.toLowerCase())).find(Boolean);
        if (id) xmlToOurs.set(curChan.xid, id);
        curChan = null;
      } else if (name === 'programme' && prog) {
        const id = xmlToOurs.get(prog.xid) || byTvg.get(String(prog.xid).toLowerCase());
        if (id && prog.stop > from && prog.start < to) {
          const { xid, ...rest } = prog;
          (out[id] ||= []).push(rest);
        }
        prog = null;
      }
    });
    p.on('error', (e) => { p._parser.error = null; p._parser.resume(); if (!out.__warned) { out.__warned = true; console.warn('Guide XML warning:', e.message); } });
    p.on('end', resolve);
    body.on('error', reject);
    body.pipe(p);
  });
  delete out.__warned;
  for (const id of Object.keys(out)) out[id].sort((a, b) => a.start - b.start);
  return out;
}

export async function refresh() {
  if (refreshing) return refreshing;
  refreshing = (async () => {
    const list = sources();
    if (!list.length) { lastError = 'No live TV source set yet'; return; }
    const errors = [];
    const results = await Promise.all(list.map(async (src, si) => {
      const label = sourceLabel(src, si);
      try {
        const { list: raw, epgUrl } = src.type === 'xtream' ? await loadXtream(src) : await loadM3U(src);
        const chans = raw.map((c, i) => ({
          // The main list keeps the original ids; other lists add their own name so ids never clash.
          id: hash((src.id === 'main' ? '' : src.id + '|') + c.tvgId + '|' + c.name + '|' + (src.type === 'xtream' ? c.url.split('/').pop() : c.url)),
          num: c.chno || String(i + 1),
          name: c.name, logo: c.logo, group: c.group, tvgId: c.tvgId, url: c.url,
          catchup: c.catchup || '', catchupSource: c.catchupSource || '', catchupDays: c.catchupDays || 0, streamId: c.streamId || null,
          source: src.id, sourceName: label,
        }));
        let g = {};
        try { g = await loadGuide(src.epgUrl || epgUrl, chans, src); } catch (e) { errors.push(`${label} guide: ${e.message}`); }
        return { chans, g };
      } catch (e) {
        errors.push(`${label}: ${e.message}`);
        console.error('Live TV refresh failed for', label, e.message);
        // Keep that list's channels from last time rather than losing them.
        return { chans: channels.filter((c) => (c.source || 'main') === src.id), g: Object.fromEntries(Object.entries(guide).filter(([id]) => channels.some((c) => c.id === id && (c.source || 'main') === src.id))) };
      }
    }));
    channels = results.flatMap((r) => r.chans);
    guide = Object.assign({}, ...results.map((r) => r.g));
    writeJson(cacheFile('channels.json'), channels);
    writeJson(cacheFile('guide.json'), guide);
    lastRefresh = Date.now();
    lastError = errors.join(' · ');
    console.log(`Live TV: ${channels.length} channels from ${list.length} list(s), guide for ${Object.keys(guide).length}`);
  })().finally(() => { refreshing = null; });
  return refreshing;
}

export function startAutoRefresh() {
  refresh();
  setInterval(() => {
    const hours = Math.max(1, Number(getSettings().iptv.refreshHours) || 12);
    if (Date.now() - lastRefresh > hours * 3600e3) refresh();
  }, 10 * 60e3);
}

export function status() {
  return { channels: channels.length, guideChannels: Object.keys(guide).length, lastRefresh, lastError, refreshing: !!refreshing };
}

export function getChannel(id) { return channels.find((c) => c.id === id); }

// The address for watching a show from its start (or one that already aired), when the provider offers catch-up.
export function catchupUrl(id, start, stop) {
  const c = getChannel(id);
  if (!c?.catchup) throw new Error("This channel doesn't offer Start Over");
  if (c.catchupDays && Date.now() - start > c.catchupDays * 86400e3) throw new Error(`${c.name} only keeps the last ${c.catchupDays} days`);
  const cfg = sources().find((x) => x.id === (c.source || 'main')) || getSettings().iptv;
  const minutes = Math.max(1, Math.ceil((stop - start) / 60000));
  const d = new Date(start);
  const pad = (n) => String(n).padStart(2, '0');
  if (c.catchup === 'xc' && cfg.type === 'xtream') {
    // Xtream: /timeshift/user/pass/minutes/YYYY-MM-DD:HH-MM/streamId.ts (the provider's time zone is usually UTC)
    const s = base(cfg.xtream.server);
    const when = `${d.getUTCFullYear()}-${pad(d.getUTCMonth() + 1)}-${pad(d.getUTCDate())}:${pad(d.getUTCHours())}-${pad(d.getUTCMinutes())}`;
    const id2 = c.streamId || c.url.split('/').pop().replace(/\.\w+$/, '');
    return `${s}/timeshift/${encodeURIComponent(cfg.xtream.username)}/${encodeURIComponent(cfg.xtream.password)}/${minutes}/${when}/${id2}.ts`;
  }
  const utc = Math.floor(start / 1000), end = Math.floor(stop / 1000), now = Math.floor(Date.now() / 1000);
  const fill = (tpl) => tpl
    .replace(/\{utc\}|\$\{start\}|\{start\}/g, utc).replace(/\{utcend\}|\$\{end\}|\{end\}/g, end)
    .replace(/\{lutc\}|\$\{now\}|\{now\}|\$\{timestamp\}/g, now).replace(/\{duration\}|\$\{duration\}/g, end - utc)
    .replace(/\{offset\}|\$\{offset\}/g, now - utc)
    .replace(/\{Y\}/g, d.getUTCFullYear()).replace(/\{m\}/g, pad(d.getUTCMonth() + 1)).replace(/\{d\}/g, pad(d.getUTCDate()))
    .replace(/\{H\}/g, pad(d.getUTCHours())).replace(/\{M\}/g, pad(d.getUTCMinutes())).replace(/\{S\}/g, pad(d.getUTCSeconds()));
  if (c.catchupSource) {
    const src = fill(c.catchupSource);
    return /^https?:/i.test(src) ? src : c.url + src; // "append" sources add to the channel address
  }
  // "shift" / "default" without a source: the common ?utc=…&lutc=… form.
  return c.url + (c.url.includes('?') ? '&' : '?') + `utc=${utc}&lutc=${now}`;
}

export function programmesFor(id, from = Date.now() - 3600e3, to = Date.now() + 12 * 3600e3) {
  return (guide[id] || []).filter((p) => p.stop > from && p.start < to);
}

export function nowNext(id) {
  const now = Date.now();
  const list = guide[id] || [];
  const i = list.findIndex((p) => p.start <= now && p.stop > now);
  return { now: i >= 0 ? list[i] : null, next: i >= 0 ? list[i + 1] || null : list.find((p) => p.start > now) || null };
}

// Channels as the app sees them, with favorite/hidden flags and what's on now.
export function listChannels({ includeHidden = false } = {}) {
  const st = getState();
  const fav = new Set(st.favorites);
  const hid = new Set(st.hidden);
  return channels
    .filter((c) => includeHidden || !hid.has(c.id))
    .map((c) => {
      const { now, next } = nowNext(c.id);
      return { id: c.id, num: c.num, name: c.name, logo: c.logo, group: c.group, favorite: fav.has(c.id), hidden: hid.has(c.id), now, next, catchup: !!c.catchup, source: c.source || 'main', sourceName: c.sourceName || '' };
    });
}

export function allProgrammes() { return guide; }

// The lists, for the app's buttons above the guide.
export function sourceNames() {
  return sources().map((src, i) => ({ id: src.id, name: sourceLabel(src, i), channels: channels.filter((c) => (c.source || 'main') === src.id).length }));
}
