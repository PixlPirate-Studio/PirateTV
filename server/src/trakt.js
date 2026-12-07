// Trakt (trakt.tv): keeps a history of what you watch in PirateTV ("scrobbling") and shows your
// Trakt Watchlist on Home. Connect it on the server's web page: paste the Client ID from your Trakt
// app (developer.trakt.tv/apps), press Connect, and type the code it shows at trakt.tv/activate.
//
// Since October 2026 Trakt gives new apps no Client Secret; they sign in with PKCE instead (a
// one-time random "verifier" PirateTV makes and proves it has). Older apps that do have a secret
// still work: it's sent only when one is saved.
import crypto from 'node:crypto';
import { getSettings, saveSettings } from './store.js';

const API = 'https://api.trakt.tv';
let pending = null; // the code you're typing in right now
let lastError = '';

const cfg = () => getSettings().trakt || {};
export function configured() { return !!(cfg().clientId && cfg().accessToken); }

function headers(auth = true) {
  const h = { 'Content-Type': 'application/json', 'trakt-api-version': '2', 'trakt-api-key': cfg().clientId || '' };
  if (auth && cfg().accessToken) h.Authorization = `Bearer ${cfg().accessToken}`;
  return h;
}

async function call(path, { method = 'GET', body, auth = true } = {}) {
  await refreshIfNeeded();
  const r = await fetch(API + path, { method, headers: headers(auth), body: body ? JSON.stringify(body) : undefined });
  if (r.status === 401 && auth) throw new Error('Trakt sign-in expired — press Connect again');
  if (!r.ok && r.status !== 409) throw new Error(`Trakt said ${r.status}`);
  const text = await r.text();
  return text ? JSON.parse(text) : null;
}

// Adds the Client Secret only for older Trakt apps that have one.
function withSecret(body) {
  const secret = (cfg().clientSecret || '').trim();
  return secret ? { ...body, client_secret: secret } : body;
}

async function refreshIfNeeded() {
  const c = cfg();
  if (!c.refreshToken || !c.expiresAt || Date.now() < c.expiresAt - 86400e3) return;
  const body = withSecret({ refresh_token: c.refreshToken, client_id: c.clientId, grant_type: 'refresh_token' });
  if (body.client_secret) body.redirect_uri = 'urn:ietf:wg:oauth:2.0:oob';
  const r = await fetch(`${API}/oauth/token`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
  if (r.ok) storeToken(await r.json());
}

function storeToken(t) {
  saveSettings({ trakt: { accessToken: t.access_token, refreshToken: t.refresh_token, expiresAt: (t.created_at + t.expires_in) * 1000 } });
}

// Step 1: get a code to type in at trakt.tv/activate. PirateTV waits for you in the background.
export async function connect() {
  if (!cfg().clientId) throw new Error('Paste your Trakt Client ID first, and press Save settings');
  // PKCE: a random secret for this one sign-in; Trakt gets only its fingerprint now, the secret itself later.
  const verifier = crypto.randomBytes(48).toString('base64url');
  const challenge = crypto.createHash('sha256').update(verifier).digest('base64url');
  const r = await fetch(`${API}/oauth/device/code`, { method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ client_id: cfg().clientId, code_challenge: challenge, code_challenge_method: 'S256' }) });
  if (!r.ok) throw new Error(`Trakt said ${r.status} — check the Client ID`);
  const d = await r.json();
  pending = { code: d.user_code, url: d.verification_url, until: Date.now() + d.expires_in * 1000 };
  lastError = '';
  const poll = async () => {
    if (!pending || Date.now() > pending.until) { if (pending) lastError = 'The code expired — press Connect again'; pending = null; return; }
    const t = await fetch(`${API}/oauth/device/token`, { method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(withSecret({ code: d.device_code, client_id: cfg().clientId, code_verifier: verifier })) });
    if (t.status === 200) {
      storeToken(await t.json());
      pending = null;
      try { const me = await call('/users/settings'); saveSettings({ trakt: { user: me?.user?.username || '' } }); } catch {}
      return;
    }
    if (t.status === 400 || t.status === 429) return setTimeout(poll, (d.interval || 5) * 1000 + (t.status === 429 ? 2000 : 0));
    lastError = t.status === 418 ? 'You pressed Deny on Trakt' : t.status === 410 ? 'The code expired — press Connect again' : `Trakt said ${t.status}`;
    pending = null;
  };
  setTimeout(poll, (d.interval || 5) * 1000);
  return { code: d.user_code, url: d.verification_url };
}

export function status() {
  return { connected: configured(), user: cfg().user || null, waitingFor: pending ? { code: pending.code, url: pending.url } : null, error: lastError || null };
}

export function disconnect() { saveSettings({ trakt: { accessToken: '', refreshToken: '', expiresAt: 0, user: '' } }); }

// What you're watching → Trakt. Called with the now-playing details.
const ids = (p = {}) => Object.fromEntries(Object.entries({ imdb: p.imdb, tmdb: p.tmdb && Number(p.tmdb), tvdb: p.tvdb && Number(p.tvdb) }).filter(([, v]) => v));
export async function scrobble(event, item, progress) {
  if (!configured() || !item || !['movie', 'episode'].includes(item.type)) return;
  const action = event === 'play' || event === 'resume' ? 'start' : event === 'pause' ? 'pause' : event === 'stop' ? 'stop' : null;
  if (!action) return;
  const id = ids(item.providerIds);
  let body;
  if (item.type === 'movie') body = { movie: { title: item.title, year: item.year || undefined, ids: id } };
  else body = Object.keys(id).length ? { episode: { ids: id } } : { show: { title: item.seriesTitle }, episode: { season: item.season, number: item.episode } };
  try { await call(`/scrobble/${action}`, { method: 'POST', body: { ...body, progress: Math.max(0, Math.min(100, Math.round((progress || 0) * 1000) / 10)) } }); }
  catch (e) { lastError = e.message; }
}

// Your Trakt Watchlist (movies and shows), newest first.
let watchCache = { at: 0, list: [] };
export async function watchlist() {
  if (!configured()) return [];
  if (Date.now() - watchCache.at < 15 * 60e3) return watchCache.list;
  const list = await call('/sync/watchlist?sort_by=added&sort_how=desc').catch(() => null);
  if (!list) return watchCache.list;
  watchCache = { at: Date.now(), list: list.filter((x) => x.movie || x.show).map((x) => {
    const m = x.movie || x.show;
    return { type: x.movie ? 'movie' : 'series', title: m.title, year: m.year, imdb: m.ids?.imdb || null, tmdb: m.ids?.tmdb ? String(m.ids.tmdb) : null };
  }) };
  return watchCache.list;
}

// What's trending on Trakt right now (needs only the Client ID, not signing in).
const trendCache = new Map();
export async function trending(type = 'movies') {
  if (!cfg().clientId) return [];
  const hit = trendCache.get(type);
  if (hit && Date.now() - hit.at < 6 * 3600e3) return hit.list;
  try {
    const r = await fetch(`${API}/${type}/trending?limit=100`, { headers: headers(false) });
    if (!r.ok) return hit?.list || [];
    const list = (await r.json()).map((x) => { const m = x.movie || x.show; return { type: type === 'movies' ? 'movie' : 'series', title: m.title, year: m.year, imdb: m.ids?.imdb || null, tmdb: m.ids?.tmdb ? String(m.ids.tmdb) : null }; });
    trendCache.set(type, { at: Date.now(), list });
    return list;
  } catch { return hit?.list || []; }
}
