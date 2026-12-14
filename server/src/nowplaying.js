// What's playing on the Apple TV right now, for home automation and poster frames.
//
// The app reports play / pause / resume / stop (plus a heartbeat while playing). PirateTV then:
//  • answers GET /api/nowplaying with the details (Home Assistant can read it as a sensor)
//  • calls your webhooks, so Home Assistant or Homebridge can dim the lights when a movie starts
//    and bring them back when you pause or stop
//  • feeds the Now Showing page (/nowshowing), a poster display for a spare screen or digital frame
import crypto from 'node:crypto';
import { getSettings, saveSettings } from './store.js';

// credits: the end credits started (a good moment to bring the lights back up).
const EVENTS = ['play', 'pause', 'resume', 'stop', 'credits'];
let current = { state: 'stopped', at: Date.now(), item: null, position: 0, duration: 0 };
let baseUrl = ''; // http://192.168.0.185:8790, learned from the app's requests
const lastResults = new Map(); // webhook id -> "200 OK at 9:41 PM"

const typeGroup = (t, source) => (t === 'movie' ? 'movie' : t === 'episode' ? 'episode' : t === 'live' || source === 'live' ? 'live' : 'other');

function absolute(p) {
  if (!p) return null;
  if (/^https?:\/\//.test(p)) return p;
  const key = getSettings().accessKey;
  return baseUrl + p + (key ? (p.includes('?') ? '&' : '?') + 'key=' + encodeURIComponent(key) : '');
}

export function snapshot() {
  // If the app went quiet (Apple TV turned off mid-movie), count it as stopped.
  if (current.state === 'playing' && Date.now() - current.at > 120e3) current = { ...current, state: 'stopped' };
  const i = current.item;
  const live = current.state === 'playing' ? current.position + (Date.now() - current.at) / 1000 : current.position;
  return {
    state: current.state, // playing | paused | stopped
    id: i?.id || null,
    source: i?.source || null,
    seriesId: i?.seriesId || null,
    since: new Date(current.at).toISOString(),
    type: i ? typeGroup(i.type, i.source) : null,
    // For live TV, the show on now (the channel goes in "channel").
    title: (i?.type === 'live' || i?.source === 'live' ? i?.now?.title || i?.title : i?.title) || null,
    seriesTitle: i?.seriesTitle || null,
    season: i?.season ?? null,
    episode: i?.episode ?? null,
    channel: i?.channelName || i?.channel?.name || null,
    year: i?.year || null,
    rating: i?.rating || null,
    genres: i?.genres || [],
    overview: i?.overview || '',
    runtimeMinutes: i?.runtimeMin || null,
    position: Math.round(Math.min(live, current.duration || live)),
    duration: Math.round(current.duration || 0),
    progress: current.duration ? Math.min(1, live / current.duration) : null,
    poster: absolute(i?.poster || i?.channel?.logo || i?.thumb),
    backdrop: absolute(i?.backdrop),
    logo: absolute(i?.logo),
    preroll: !!current.preroll,
  };
}

// Called by the app. event: play | pause | resume | stop | progress
export function report(body, host) {
  if (host) baseUrl = `http://${host}`;
  const { event, item, position = 0, duration = 0, preroll = false } = body || {};
  if (![...EVENTS, 'progress'].includes(event)) throw new Error('Unknown event');
  const before = current.state;
  const state = event === 'pause' ? 'paused' : event === 'stop' ? 'stopped' : 'playing'; // credits: still playing
  current = { state, at: Date.now(), item: item || current.item, position: Number(position) || 0, duration: Number(duration) || 0, preroll };
  // A heartbeat that finds things already playing just updates the time; anything else may fire hooks.
  if (event === 'progress') {
    if (before === 'playing') return snapshot();
    return fire('resume');
  }
  return fire(event);
}

function fire(event) {
  const snap = { event, ...snapshot() };
  const type = snap.type || 'other';
  for (const h of webhooks()) {
    if (h.enabled === false || !h.events?.includes(event) || !h.types?.includes(type)) continue;
    call(h, snap);
  }
  return snap;
}

// Fills {title}, {event}, {state}… into a webhook address, for GET-style hooks (Homebridge).
function fill(url, snap) {
  return url.replace(/\{(\w+)\}/g, (_, k) => encodeURIComponent(snap[k] ?? ''));
}

async function call(h, snap) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 8000);
  try {
    const opts = { method: h.method || 'POST', signal: ctrl.signal, headers: {} };
    if (opts.method === 'POST') { opts.headers['Content-Type'] = 'application/json'; opts.body = JSON.stringify(snap); }
    const r = await fetch(fill(h.url, snap), opts);
    lastResults.set(h.id, `${r.status} ${r.ok ? 'OK' : r.statusText} · ${snap.event} · ${new Date().toLocaleTimeString()}`);
  } catch (e) {
    lastResults.set(h.id, `Failed: ${e.name === 'AbortError' ? 'no answer after 8 seconds' : e.message} · ${new Date().toLocaleTimeString()}`);
    console.warn(`Webhook ${h.name || h.url} failed: ${e.message}`);
  } finally { clearTimeout(timer); }
}

// ---- webhooks kept in settings ----------------------------------------------

export function webhooks() { return getSettings().automation?.webhooks || []; }

export function listWebhooks() {
  return webhooks().map((h) => ({ ...h, last: lastResults.get(h.id) || null }));
}

export function saveWebhook(h) {
  if (!/^https?:\/\//i.test(String(h?.url || ''))) throw new Error('The address needs to start with http:// or https://');
  const list = webhooks().slice();
  const clean = {
    id: h.id || crypto.randomUUID().slice(0, 8),
    name: String(h.name || 'Webhook').slice(0, 60),
    url: String(h.url).trim(),
    method: h.method === 'GET' ? 'GET' : 'POST',
    events: (h.events || EVENTS).filter((e) => EVENTS.includes(e)),
    types: (h.types || ['movie', 'episode']).filter((t) => ['movie', 'episode', 'live', 'other'].includes(t)),
    enabled: h.enabled !== false,
  };
  const i = list.findIndex((x) => x.id === clean.id);
  if (i >= 0) list[i] = clean; else list.push(clean);
  setList(list);
  return clean;
}

export function removeWebhook(id) { setList(webhooks().filter((h) => h.id !== id)); }

// Lists are replaced whole when saved (not merged).
function setList(list) { saveSettings({ automation: { webhooks: list } }); }

export async function testWebhook(id, event = 'play') {
  const h = webhooks().find((x) => x.id === id);
  if (!h) throw new Error('Webhook not found');
  const sample = current.item ? snapshot() : { state: event === 'pause' ? 'paused' : event === 'stop' ? 'stopped' : 'playing', type: 'movie', title: 'Test from PirateTV', genres: [], position: 0, duration: 0 };
  await call(h, { ...sample, event, test: true });
  return { result: lastResults.get(id) };
}
