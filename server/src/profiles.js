// Profiles: each person gets their own Jellyfin user behind the scenes, so Continue Watching,
// My List and what's been watched are theirs alone. The Apple TV says which profile is
// watching with the X-Profile header; everything the server does for that request then uses
// that person's Jellyfin user.
import { AsyncLocalStorage } from 'node:async_hooks';
import crypto from 'node:crypto';
import { getSettings, saveSettings } from './store.js';

const ctx = new AsyncLocalStorage();

export function list() { return getSettings().profiles || []; }
export function find(id) { return list().find((p) => p.id === id) || null; }
/** The profile this request is for (null = the main/original one). */
export function current() { return ctx.getStore()?.profile || null; }
export function key() { return current()?.id || 'main'; }

export function middleware(req, res, next) {
  const id = req.get('x-profile') || req.query.profile || '';
  const profile = id && id !== 'main' ? find(id) : null;
  ctx.run({ profile }, next);
}

const hashPin = (pin) => crypto.createHash('sha256').update('piratetv-profile|' + pin).digest('hex');

/** What the app sees (never the PIN itself). */
export function publicList() {
  const main = getSettings().mainProfile || {};
  return [
    { id: 'main', name: main.name || 'Me', color: main.color || 'teal', kids: false, hasPin: !!main.pinHash },
    ...list().map((p) => ({ id: p.id, name: p.name, color: p.color || 'purple', kids: !!p.kids, hasPin: !!p.pinHash })),
  ];
}

export function checkPin(id, pin) {
  const p = id === 'main' ? getSettings().mainProfile || {} : find(id);
  if (!p) return false;
  return !p.pinHash || p.pinHash === hashPin(String(pin || ''));
}

export async function create({ name, color, kids, pin }, jf) {
  name = String(name || '').trim().slice(0, 30);
  if (!name) throw new Error('Give the profile a name');
  // A Jellyfin user of its own (a tidy name Jellyfin accepts), with no password, hidden from
  // Jellyfin's login screen. Kids: only titles rated for children.
  const userName = `PirateTV ${name}`.replace(/[^\w .-]/g, '').slice(0, 40) + ' ' + crypto.randomBytes(2).toString('hex');
  const user = await jf('/Users/New', { method: 'POST', body: JSON.stringify({ Name: userName }) });
  const policy = await jf(`/Users/${user.Id}`).then((u) => u.Policy).catch(() => ({}));
  await jf(`/Users/${user.Id}/Policy`, { method: 'POST', body: JSON.stringify({
    ...policy, IsHidden: true, IsAdministrator: false, EnableAllFolders: true,
    ...(kids ? { MaxParentalRating: 7, BlockUnratedItems: ['Movie', 'Series', 'Trailer', 'Book', 'Program', 'ChannelContent', 'LiveTvChannel', 'LiveTvProgram'] } : {}),
  }) }).catch((e) => console.warn('Profile policy:', e.message));
  const p = { id: crypto.randomBytes(5).toString('hex'), name, color: color || 'purple', kids: !!kids, jfUserId: user.Id, pinHash: pin ? hashPin(pin) : null };
  saveSettings({ profiles: [...list(), p] });
  return p;
}

export function update(id, { name, color, pin, clearPin }) {
  if (id === 'main') {
    const m = getSettings().mainProfile || {};
    saveSettings({ mainProfile: { ...m, ...(name ? { name: String(name).slice(0, 30) } : {}), ...(color ? { color } : {}), ...(pin ? { pinHash: hashPin(pin) } : {}), ...(clearPin ? { pinHash: null } : {}) } });
    return;
  }
  saveSettings({ profiles: list().map((p) => (p.id !== id ? p : { ...p, ...(name ? { name: String(name).slice(0, 30) } : {}), ...(color ? { color } : {}), ...(pin ? { pinHash: hashPin(pin) } : {}), ...(clearPin ? { pinHash: null } : {}) })) });
}

export async function remove(id, jf) {
  const p = find(id);
  if (!p) return;
  saveSettings({ profiles: list().filter((x) => x.id !== id) });
  if (p.jfUserId) await jf(`/Users/${p.jfUserId}`, { method: 'DELETE' }).catch((e) => console.warn('Removing profile user:', e.message));
}
