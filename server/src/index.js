// PirateTV server — the "kitchen" the Apple TV app talks to.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import express from 'express';
import { PORT, DIRS, getSettings, saveSettings, getState, saveState } from './store.js';
import * as iptv from './iptv.js';
import * as nuvio from './nuvio.js';
import * as prefetch from './prefetch.js';
import * as tuner from './tuner.js';
import * as dvr from './dvr.js';
import * as jelly from './jellyfin.js';
import * as profiles from './profiles.js';
import * as addons from './addons.js';
import * as torrent from './torrent.js';
import * as sessions from './sessions.js';
import * as downloads from './downloads.js';
import * as trailers from './trailers.js';
import * as prerolls from './prerolls.js';
import * as nowplaying from './nowplaying.js';
import * as trick from './trick.js';
import * as lyrics from './lyrics.js';
import * as ratings from './ratings.js';
import * as trakt from './trakt.js';
import * as tmdb from './tmdb.js';
import * as music from './music.js';
import * as subs from './subtitles.js';
import * as intros from './intros.js';
import * as frame from './frame.js';
import * as kodi from './kodi.js';
import { Readable } from 'node:stream';

// One bad stream or torrent should never take the whole server down: log it and keep going.
process.on('uncaughtException', (e) => console.error('Kept running after an error:', e?.stack || e));
process.on('unhandledRejection', (e) => console.error('Kept running after an error:', e?.stack || e));

const app = express();
app.disable('x-powered-by');
app.use(express.json({ limit: '1mb' }));
const here = path.dirname(fileURLToPath(import.meta.url));

// ---- access key --------------------------------------------------------
// If you set an access key, every request needs it (header X-PirateTV-Key or ?key=).
function keyOf(req) { return req.get('x-piratetv-key') || req.query.key || ''; }
app.use('/api', (req, res, next) => {
  const k = getSettings().accessKey;
  if (!k || keyOf(req) === k) return next();
  res.status(401).json({ error: 'Wrong or missing access key' });
});

// Which profile is watching (X-Profile header): everything below uses that person's Jellyfin user.
app.use('/api', profiles.middleware);

const wrap = (fn) => (req, res) => Promise.resolve(fn(req, res)).catch((e) => {
  const code = e instanceof tuner.TunerBusyError ? 409 : 500;
  console.warn(`${req.method} ${req.path.slice(0, 80)} failed: ${e.message}`);
  if (!res.headersSent) res.status(code).json({ error: e.message });
});

// Adds the access key to every address inside an HLS playlist, so the Apple TV player can fetch the pieces.
function rewritePlaylist(text, key, extra = '') {
  if (!key && !extra) return text;
  const params = [key ? 'key=' + encodeURIComponent(key) : '', extra].filter(Boolean).join('&');
  const add = (u) => (u.includes('key=') ? u : u + (u.includes('?') ? '&' : '?') + params);
  return text.split('\n').map((line) => {
    const l = line.trim();
    if (!l) return line;
    if (l.startsWith('#')) return line.replace(/URI="([^"]+)"/g, (_, u) => `URI="${add(u)}"`);
    return add(l);
  }).join('\n');
}

function sendPlaylist(res, file, key, extra = '') {
  res.setHeader('Content-Type', 'application/vnd.apple.mpegurl');
  res.setHeader('Cache-Control', 'no-cache');
  res.send(rewritePlaylist(fs.readFileSync(file, 'utf8'), key, extra));
}

function sendPiece(res, dir, name) {
  if (!/^[\w.-]+$/.test(name)) return res.status(400).end();
  const file = path.join(dir, name);
  if (!fs.existsSync(file)) return res.status(404).end();
  res.setHeader('Content-Type', name.endsWith('.ts') ? 'video/mp2t' : name.endsWith('.m3u8') ? 'application/vnd.apple.mpegurl' : 'video/mp4');
  res.sendFile(file);
}

const selfUrl = (p, req) => `http://127.0.0.1:${PORT}${p}${getSettings().accessKey ? `${p.includes('?') ? '&' : '?'}key=${encodeURIComponent(keyOf(req))}` : ''}`;

// ---- status & settings -------------------------------------------------

app.get('/api/status', wrap(async (req, res) => {
  const s = getSettings();
  res.json({
    version: '0.1.0',
    liveTv: iptv.status(),
    tuners: tuner.list(),
    torrents: torrent.status(),
    music: music.status(),
    connected: {
      liveTv: !!(s.iptv.m3uUrl || s.iptv.xtream.server),
      jellyfin: jelly.configured(),
      radarr: !!s.radarr.url, sonarr: !!s.sonarr.url, qbittorrent: !!s.qbittorrent.url,
      addons: s.addons.length,
    },
  });
}));

app.get('/api/settings', (req, res) => res.json(getSettings()));
app.put('/api/settings', wrap(async (req, res) => {
  const before = JSON.stringify(getSettings().iptv);
  const s = saveSettings(req.body || {});
  if (JSON.stringify(s.iptv) !== before) iptv.refresh();
  res.json(s);
}));

// ---- live TV -------------------------------------------------------------

app.post('/api/iptv/refresh', wrap(async (req, res) => { await iptv.refresh(); res.json(iptv.status()); }));

app.get('/api/channels', (req, res) => res.json(iptv.listChannels({ includeHidden: req.query.all === '1' })));

app.get('/api/guide', (req, res) => {
  const hours = Math.min(48, Number(req.query.hours) || 6);
  const start = Number(req.query.start) || Math.floor(Date.now() / 1800000) * 1800000;
  const end = start + hours * 3600e3;
  const list = iptv.listChannels({ includeHidden: req.query.all === '1' }).map((c) => ({ ...c, programmes: iptv.programmesFor(c.id, start, end) }));
  res.json({ start, end, channels: list, sources: iptv.sourceNames() });
});

function toggle(listName) {
  return (req, res) => {
    const st = getState();
    const set = new Set(st[listName]);
    const on = req.body?.on ?? !set.has(req.params.id);
    on ? set.add(req.params.id) : set.delete(req.params.id);
    st[listName] = [...set];
    saveState();
    res.json({ id: req.params.id, [listName === 'favorites' ? 'favorite' : 'hidden']: on });
  };
}
app.post('/api/channels/:id/favorite', toggle('favorites'));
app.post('/api/channels/:id/hidden', toggle('hidden'));

// A plain-text check of one live channel, step by step, to see where a channel gets stuck.
// Open in a browser: /api/diagnose?channel=Brazzers
app.get('/api/diagnose', wrap(async (req, res) => {
  const q = String(req.query.channel || '').toLowerCase();
  const all = iptv.listChannels({ includeHidden: true });
  const found = all.find((c) => c.name.toLowerCase() === q) || all.find((c) => c.name.toLowerCase().includes(q));
  const ch = found && iptv.getChannel(found.id); // the full channel, with its link
  res.type('text/plain');
  if (!q || !ch) return res.send('Add ?channel=<name> (part of the name is fine).');
  // Shown line by line as it goes (some providers take a while to answer, or never do).
  res.setHeader('Cache-Control', 'no-cache');
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.write(' '.repeat(1024) + '\n'); // makes the browser start showing text right away
  const say = (l) => res.write(l + '\n');
  say(`Channel: ${ch.name}`); say(`Link: ${ch.url}`); say(`Remembered format: ${tuner.codecOf(ch.id) || 'none yet'}`); say('');
  const players = { VLC: 'VLC/3.0.21 LibVLC/3.0.21', 'web browser (like iPlayTV)': 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36', 'Apple TV': 'AppleCoreMedia/1.0.0.22J357 (Apple TV; U; CPU OS 18_0 like Mac OS X; en_us)', none: '' };
  const get = async (url, ua, bytes = 0) => {
    const t0 = Date.now(); const ctrl = new AbortController(); const timer = setTimeout(() => ctrl.abort(), 8000);
    try {
      const r = await fetch(url, { headers: ua ? { 'User-Agent': ua } : {}, redirect: 'follow', signal: ctrl.signal });
      let body = '';
      if (bytes) {
        const reader = r.body.getReader(); let n = 0; const parts = [];
        while (n < bytes) { const { value, done } = await reader.read(); if (done) break; parts.push(value); n += value.length; }
        try { reader.cancel(); } catch {}
        body = Buffer.concat(parts.map((p) => Buffer.from(p)));
      } else body = await r.text();
      return { status: r.status, url: r.url, ms: Date.now() - t0, body, type: r.headers.get('content-type') || '' };
    } catch (e) { return { error: e.name === 'AbortError' ? 'no answer in 8 s' : (e.cause?.code || e.message), ms: Date.now() - t0 }; }
    finally { clearTimeout(timer); }
  };
  for (const [name, ua] of Object.entries(players)) {
    say(`== Asking as ${name} ==`);
    const m = await get(ch.url, ua);
    if (m.error) { say(`Playlist: failed (${m.error}) after ${m.ms} ms`); continue; }
    say(`Playlist: ${m.status} in ${m.ms} ms${m.url !== ch.url ? ` (moved to ${m.url})` : ''}`);
    say(String(m.body).split('\n').slice(0, 12).map((l) => '   ' + l).join('\n'));
    let list = m;
    const vline = String(m.body).split(/\r?\n/).find((l, i, a) => i > 0 && a[i - 1].startsWith('#EXT-X-STREAM-INF') && l.trim());
    if (vline) {
      const vu = new URL(vline.trim(), m.url).href;
      list = await get(vu, ua);
      if (list.error) { say(`Quality list: failed (${list.error})`); continue; }
      say(`Quality list: ${list.status} in ${list.ms} ms`);
      say(String(list.body).split('\n').slice(0, 10).map((l) => '   ' + l).join('\n'));
      list.url = list.url || vu;
    }
    const segs = String(list.body).split(/\r?\n/).filter((l) => l.trim() && !l.startsWith('#'));
    if (!segs.length) { say('No video pieces listed.'); continue; }
    const su = new URL(segs[segs.length - 1].trim(), list.url).href;
    const sg = await get(su, ua, 200000);
    if (sg.error) { say(`Video piece: failed (${sg.error}) after ${sg.ms} ms`); continue; }
    const b = Buffer.isBuffer(sg.body) ? sg.body : Buffer.from(String(sg.body));
    say(`Video piece: ${sg.status}, ${b.length} bytes in ${sg.ms} ms, type ${sg.type}, starts with ${b.subarray(0, 8).toString('hex')}`);
    say('');
  }
  const { execFile } = await import('node:child_process');
  say("Now asking ffmpeg (up to 15 s)…");
  const probe = await new Promise((r) => execFile('ffprobe', ['-v', 'error', '-user_agent', players.VLC, '-show_entries', 'stream=codec_type,codec_name,width,height', '-of', 'compact', ch.url], { timeout: 15000 }, (e, o, er) => r(e ? `failed: ${(er || e.message).toString().trim().split('\n').slice(-3).join(' | ')}` : o.trim())));
  say(`== ffmpeg's look ==\n${probe}`);
  say('\nDone.');
  res.end();
}));

app.get('/api/live/:id/index.m3u8', wrap(async (req, res) => {
  const preview = req.query.preview === '1';
  const t = tuner.acquire(req.params.id, preview ? 'preview' : 'view');
  const file = await tuner.waitForPlaylist(t);
  sendPlaylist(res, file, keyOf(req), preview ? 'preview=1' : '');
}));
app.get('/api/live/:id/:piece', (req, res) => {
  tuner.touch(req.params.id, req.query.preview === '1');
  const dir = tuner.tunerDir(req.params.id);
  if (!dir) return res.status(404).end();
  sendPiece(res, dir, req.params.piece);
});

// ---- DVR ---------------------------------------------------------------

app.get('/api/dvr', wrap(async (req, res) => {
  const o = dvr.overview();
  const name = (id) => iptv.getChannel(id)?.name || '';
  const logo = (id) => (id && iptv.getChannel(id)?.logo) || null;
  // How full the recordings drive is (for the bar at the top of the DVR page).
  let storage = null;
  try {
    const st = await fs.promises.statfs(DIRS.recordings);
    const total = st.blocks * st.bsize;
    storage = { path: DIRS.recordings, total, used: total - st.bavail * st.bsize };
  } catch {}
  res.json({
    schedules: o.schedules.map((s) => ({ ...s, channelName: name(s.channelId), channelLogo: logo(s.channelId) })).sort((a, b) => a.start - b.start),
    rules: o.rules.map((r) => ({ ...r, channelName: r.channelId ? name(r.channelId) : 'Any channel', channelLogo: logo(r.channelId) })),
    recordings: o.recordings.map((r) => ({ ...r, channelLogo: logo(r.channelId) })),
    storage,
  });
}));
app.post('/api/dvr/record', wrap(async (req, res) => {
  const { channelId, start } = req.body || {};
  if (start && Number(start) > Date.now()) {
    const p = iptv.programmesFor(channelId, Number(start) - 1, Number(start) + 1).find((x) => x.start === Number(start));
    if (!p) throw new Error('That show is not in the guide');
    return res.json(dvr.addSchedule({ channelId, title: p.title, start: p.start, end: p.stop }));
  }
  res.json(dvr.recordNow(channelId, iptv.nowNext(channelId).now));
}));
app.post('/api/dvr/schedule', wrap(async (req, res) => res.json(dvr.addSchedule(req.body || {}))));
app.delete('/api/dvr/schedule/:id', (req, res) => { dvr.removeSchedule(req.params.id); res.json({ ok: true }); });
app.post('/api/dvr/rules', wrap(async (req, res) => res.json(dvr.addRule(req.body || {}))));
app.delete('/api/dvr/rules/:id', (req, res) => { dvr.removeRule(req.params.id); res.json({ ok: true }); });
// Recordings happening right now (the app pops up a note when a scheduled one starts).
app.get('/api/recordings/active', (req, res) => res.json(getState().recordings
  .filter((r) => r.status === 'recording')
  .map((r) => ({ id: r.id, title: r.title, channelName: r.channelName, start: r.start }))));
app.delete('/api/recordings/:id', (req, res) => { dvr.deleteRecording(req.params.id); res.json({ ok: true }); });
app.post('/api/recordings/:id/stop', (req, res) => { dvr.stopNow(req.params.id); res.json({ ok: true }); });
// Stop whatever is recording on a channel right now (the Record/Stop button while watching it).
app.post('/api/dvr/stop', (req, res) => {
  const ch = String(req.body?.channelId || '');
  const st = getState();
  const live = st.recordings.filter((r) => r.status === 'recording' && r.channelId === ch);
  live.forEach((r) => dvr.stopNow(r.id));
  // A "record now" that hasn't quite started yet is dropped too.
  st.schedules.filter((x) => x.channelId === ch && x.start <= Date.now() + 60e3).forEach((x) => dvr.removeSchedule(x.id));
  res.json({ ok: true, stopped: live.length });
});
app.post('/api/recordings/:id/watched', (req, res) => { dvr.markWatched(req.params.id, req.body?.watched ?? true); res.json({ ok: true }); });
app.get('/api/recordings/:id/file', (req, res) => {
  const rec = getState().recordings.find((r) => r.id === req.params.id);
  if (!rec?.file || !fs.existsSync(rec.file)) return res.status(404).end();
  res.sendFile(rec.file);
});
app.get('/api/recordings/:id/live/:piece', (req, res) => {
  const dir = dvr.recordingPlaylistDir(req.params.id);
  if (req.params.piece === 'index.m3u8') {
    const f = path.join(dir, 'index.m3u8');
    if (!fs.existsSync(f)) return res.status(404).end();
    // "Watch from the Start": tell the Apple TV to begin at the first piece, not at the live edge.
    res.setHeader('Content-Type', 'application/vnd.apple.mpegurl');
    res.setHeader('Cache-Control', 'no-cache');
    let text = rewritePlaylist(fs.readFileSync(f, 'utf8'), keyOf(req));
    if (!text.includes('#EXT-X-START')) text = text.replace('#EXTM3U', '#EXTM3U\n#EXT-X-START:TIME-OFFSET=0,PRECISE=YES');
    return res.send(text);
  }
  sendPiece(res, dir, req.params.piece);
});

// ---- Jellyfin ------------------------------------------------------------

app.get('/api/jf/image/:id/:type', wrap(async (req, res) => {
  if (!['Primary', 'Backdrop', 'Thumb', 'Logo'].includes(req.params.type)) return res.status(400).end();
  await jelly.passThrough(req, res, `Items/${req.params.id}/Images/${req.params.type}`);
}));
app.get('/api/jf/proxy/*splat', wrap(async (req, res) => {
  const p = [].concat(req.params.splat).join('/');
  if (/\.m3u8$/i.test(p)) {
    // Playlists get the access key added to every address inside them.
    const up = await jelly.upstream(req, p);
    if (!up.ok) console.warn(`Jellyfin refused ${p.split('?')[0]} (${up.status}): ${(await up.clone().text()).slice(0, 200)}`);
    res.status(up.status).setHeader('Content-Type', 'application/vnd.apple.mpegurl');
    let text = await up.text();
    // A video's main playlist also gets the scrubbing-thumbnail track, when it's ready.
    const m = /^Videos\/([^/]+)\/master\.m3u8$/i.exec(p);
    if (m && up.ok) {
      const line = await trick.masterLine(m[1], String(req.query.MediaSourceId || '')).catch(() => '');
      if (line) text = text.trimEnd() + '\n' + line + '\n';
    }
    return res.send(rewritePlaylist(text, keyOf(req)));
  }
  await jelly.passThrough(req, res, p);
}));
app.post('/api/jf/progress', wrap(async (req, res) => {
  await jelly.reportProgress(req.body || {});
  if (req.body?.event === 'stop') jelly.clearBrowseCache(); // Continue Watching changes after you stop
  res.json({ ok: true });
}));
app.post('/api/jf/delete', wrap(async (req, res) => {
  if (!req.body?.id) return res.status(400).json({ error: 'Nothing to delete' });
  try { await jelly.deleteItem(req.body.id); } catch (e) {
    if (/ 40[13] /.test(e.message)) throw new Error("Jellyfin didn't allow deleting. In Jellyfin › Dashboard › Users › your user, turn on \"Allow media deletion\".");
    throw e;
  }
  jelly.clearBrowseCache();
  res.json({ ok: true });
}));
// ---- Watch Party: two Apple TVs watching the same thing in step -------------------------
// The one that starts it (the host) tells the server where it is every couple of seconds;
// the others follow. A party ends when the host stops or goes quiet for a minute.
const parties = new Map(); // code -> { code, item, stream, position, paused, at, host }
const partyNow = (p) => ({ ...p, position: p.paused ? p.position : p.position + (Date.now() - p.at) / 1000 });
function liveParties() {
  for (const [c, p] of parties) if (Date.now() - p.at > 60e3) parties.delete(c);
  return [...parties.values()];
}
app.post('/api/party/start', (req, res) => {
  const b = req.body || {};
  if (!b.item?.id) return res.status(400).json({ error: 'Nothing to watch' });
  const code = String(Math.floor(1000 + Math.random() * 9000));
  parties.set(code, { code, item: b.item, stream: b.stream || null, position: Number(b.position) || 0, paused: !!b.paused, at: Date.now(), host: String(b.host || '') });
  res.json({ code });
});
app.post('/api/party/:code/state', (req, res) => {
  const p = parties.get(req.params.code);
  if (!p) return res.status(404).json({ error: 'That Watch Party has ended' });
  const b = req.body || {};
  Object.assign(p, { position: Number(b.position) || 0, paused: !!b.paused, at: Date.now() });
  if (b.item?.id) { p.item = b.item; p.stream = b.stream || null; }
  res.json({ ok: true });
});
app.get('/api/party/:code', (req, res) => {
  liveParties();
  const p = parties.get(req.params.code);
  if (!p) return res.status(404).json({ error: 'That Watch Party has ended' });
  res.json(partyNow(p));
});
app.post('/api/party/:code/end', (req, res) => { parties.delete(req.params.code); res.json({ ok: true }); });

// The app's Refresh button: forget what's been kept for quick loading, so everything is fetched fresh.
app.post('/api/refresh', (req, res) => { jelly.clearBrowseCache(); res.json({ ok: true }); });
app.post('/api/jf/played', wrap(async (req, res) => { const p = req.body.played ?? true; await (req.body.scope ? jelly.setPlayedScope(req.body.id, req.body.scope, p) : jelly.setPlayed(req.body.id, p)); jelly.clearBrowseCache(); res.json({ ok: true }); }));
app.post('/api/jf/favorite', wrap(async (req, res) => { await jelly.setFavorite(req.body.id, req.body.favorite ?? true); jelly.clearBrowseCache(); res.json({ ok: true }); }));
// Where each letter starts (A–Z jump bar on the Movies, Shows and Music pages).
app.get('/api/library/:kind/letters', wrap(async (req, res) => res.json(req.params.kind === 'music'
  ? music.artistLetters({ genre: req.query.genre || '' })
  : await jelly.libraryLetters(req.params.kind, { parentId: req.query.parentId || '', genre: req.query.genre || '', unwatched: req.query.unwatched === '1' }))));
app.get('/api/library/:kind', wrap(async (req, res) => req.params.kind === 'music'
  ? res.json(req.query.parentId
    ? music.albums({ sort: req.query.sort || 'SortName', start: Number(req.query.start) || 0, limit: Math.min(200, Number(req.query.limit) || 60), genre: req.query.genre || '', artist: req.query.parentId })
    : req.query.view === 'albums'
      ? music.albums({ sort: req.query.sort || 'SortName', start: Number(req.query.start) || 0, limit: Math.min(200, Number(req.query.limit) || 60), genre: req.query.genre || '' })
      : music.artists({ sort: req.query.sort || 'SortName', start: Number(req.query.start) || 0, limit: Math.min(200, Number(req.query.limit) || 60), genre: req.query.genre || '' }))
  : res.json(await jelly.library(req.params.kind, {
  start: Number(req.query.start) || 0, limit: Math.min(200, Number(req.query.limit) || 60), sort: req.query.sort || 'SortName',
  parentId: req.query.parentId || '', genre: req.query.genre || '', unwatched: req.query.unwatched === '1', order: req.query.order || '',
}))));

// Libraries: show/hide them in the app, refresh them, or add a new one.
app.get('/api/libraries', wrap(async (req, res) => res.json(await jelly.libraries())));
app.post('/api/libraries/:id/hidden', (req, res) => {
  const st = getState();
  const set = new Set(st.hiddenLibraries);
  const on = req.body?.on ?? !set.has(req.params.id);
  on ? set.add(req.params.id) : set.delete(req.params.id);
  st.hiddenLibraries = [...set];
  saveState();
  jelly.clearBrowseCache();
  res.json({ id: req.params.id, hidden: on });
});
app.post('/api/libraries/refresh', wrap(async (req, res) => { await jelly.refreshLibrary(req.body?.id); res.json({ ok: true }); }));

// Hide individual movies, shows or add-on titles from everywhere in the app.
app.get('/api/hidden', (req, res) => res.json(getState().hiddenItems));
app.post('/api/hide', (req, res) => {
  const { id, title = '', source = '', on = true } = req.body || {};
  if (!id) return res.status(400).json({ error: 'id needed' });
  const st = getState();
  st.hiddenItems = st.hiddenItems.filter((h) => h.id !== id);
  if (on) st.hiddenItems.push({ id, title, source, at: Date.now() });
  saveState();
  jelly.clearBrowseCache();
  res.json({ id, hidden: on });
});

// Trailers
app.post('/api/trailer', wrap(async (req, res) => {
  const b = req.body || {};
  if (b.source === 'jellyfin') {
    const t = await jelly.trailerSource(b.id);
    if (!t) return res.status(404).json({ error: 'No trailer for this one' });
    if (t.kind === 'jellyfin') return res.json({ ...(await jelly.playInfo(t.id)), trailer: true });
    return res.json(await trailers.playYouTube(t.url));
  }
  if (b.trailerYt) return res.json(await trailers.playYouTube(b.trailerYt));
  res.status(404).json({ error: 'No trailer for this one' });
}));

app.get('/api/trailers/:file', (req, res) => {
  const f = trailers.filePath(req.params.file);
  if (!f) return res.status(404).end();
  res.sendFile(f);
});

// Subtitles from OpenSubtitles, fetched by PirateTV itself.
// search: ?source=jellyfin&id=… or ?imdb=tt…&season=&episode=&title=   download: { key, fileId, lang, title }
app.get('/api/subtitles/search', wrap(async (req, res) => {
  const q = req.query;
  const lang = q.lang || getSettings().playback.subtitleLanguage || 'eng';
  let ids;
  if (q.source === 'jellyfin' && q.id) ids = await jelly.subtitleIds(q.id);
  else {
    const fromAddon = q.id ? intros.idsFromAddonId(q.id, q.type) : null;
    ids = {
      imdb: q.imdb || fromAddon?.imdb || null, tmdb: q.tmdb || null,
      season: q.season ?? fromAddon?.season ?? null, episode: q.episode ?? fromAddon?.episode ?? null,
      query: q.title || '',
    };
    ids.isEpisode = ids.season != null && ids.episode != null;
  }
  res.json(await subs.search(ids, lang));
}));
app.post('/api/subtitles/download', wrap(async (req, res) => {
  const b = req.body || {};
  if (!b.key || !b.fileId) return res.status(400).json({ error: 'key and fileId needed' });
  res.json(await subs.download(b.key, b.fileId, b.lang || 'eng', b.title || ''));
}));
app.get('/api/subs/:key/:file', (req, res) => {
  const f = subs.filePath(req.params.key, req.params.file);
  if (!f) return res.status(404).end();
  res.setHeader('Content-Type', 'text/vtt; charset=utf-8');
  res.sendFile(f);
});

// Music from your music folder
app.get('/api/item/music/:id', wrap(async (req, res) => res.json(music.album(req.params.id))));
app.get('/api/music/track/:id/stream', wrap(async (req, res) => music.stream(req, res, req.params.id)));
app.get('/api/music/art/:id', wrap(async (req, res) => music.art(req, res, req.params.id)));
app.post('/api/music/rescan', (req, res) => { music.scan(); res.json({ ok: true }); });
app.get('/api/genreart/:kind', wrap(async (req, res) => res.json(jelly.configured() ? await jelly.genreArt(req.params.kind === 'all' ? 'home' : req.params.kind) : [])));
app.get('/api/genres/:kind', wrap(async (req, res) => res.json(req.params.kind === 'music' ? music.genres() : jelly.configured() ? await jelly.allGenres(req.params.kind === 'all' ? 'home' : req.params.kind) : [])));
app.get('/api/genre/:kind/:genre', wrap(async (req, res) => res.json(await jelly.byGenre(req.params.kind, req.params.genre))));
app.get('/api/item/jellyfin/:id', wrap(async (req, res) => {
  const d = await jelly.detail(req.params.id);
  d.ratings = await ratings.forItem(d.item).catch(() => null);
  // Opening a movie's page starts its scrubbing thumbnails, so they're likely ready when you press Play.
  if (d.item?.type === 'movie' || d.item?.type === 'episode') trick.prepare(req.params.id, '');
  res.json(d);
}));
app.get('/api/resume/jellyfin/:id', wrap(async (req, res) => res.json({ seconds: await jelly.resumeSeconds(req.params.id) })));
// A person's page: their whole career from TMDB when a key is set (your copies of titles swapped in
// so they play), otherwise just what's in your library.
app.get('/api/person/:id', wrap(async (req, res) => {
  const id = req.params.id;
  const inLibrary = (list) => (jelly.configured() ? jelly.libraryByTmdb(list).catch(() => new Map()) : new Map());
  if (id.startsWith('tmdb:')) return res.json(await tmdb.person(id.slice(5), inLibrary));
  if (tmdb.configured()) {
    const tid = await jelly.personTmdbId(id).catch(() => null);
    if (tid) { try { return res.json(await tmdb.person(tid, inLibrary)); } catch (e) { console.warn('TMDB person:', e.message); } }
  }
  res.json(await jelly.person(id));
}));
// Details for a title from TMDB (one you may not have yet). id: movie:123 or tv:456
app.get('/api/item/tmdb/:id', wrap(async (req, res) => {
  const [kind, id] = req.params.id.split(':');
  const d = await tmdb.detail(kind, id);
  const own = jelly.configured() ? (await jelly.libraryByTmdb([{ type: d.item.type, tmdb: d.item.providerIds.tmdb }]).catch(() => new Map())).get(`${d.item.type}:${d.item.providerIds.tmdb}`) : null;
  d.inLibrary = own || null;
  d.ratings = await ratings.forItem(d.item).catch(() => null);
  res.json(d);
}));

// ---- add-ons -------------------------------------------------------------

app.get('/api/addons', wrap(async (req, res) => res.json(await addons.list())));
app.post('/api/addons', wrap(async (req, res) => res.json(await addons.install(req.body.url))));
app.delete('/api/addons', (req, res) => { addons.uninstall(req.query.url); res.json({ ok: true }); });
app.get('/api/item/addon/:type/:id', wrap(async (req, res) => res.json(await addons.meta(req.params.type, req.params.id))));
app.get('/api/streams/:type/:id', wrap(async (req, res) => {
  // Stremio add-ons and Nuvio providers, asked at the same time.
  const [a, n] = await Promise.all([
    addons.streams(req.params.type, req.params.id).catch(() => []),
    nuvio.streams(req.params.type, req.params.id).catch(() => []),
  ]);
  res.json([...a, ...n]);
}));
// Nuvio providers: the list (from the provider lists you added) and switching one on or off.
app.get('/api/nuvio/providers', wrap(async (req, res) => res.json(await nuvio.allProviders())));
app.post('/api/nuvio/toggle', wrap(async (req, res) => {
  const cfg = getSettings().nuvio || {};
  const off = new Set(cfg.disabled || []);
  if (req.body?.enabled === false) off.add(String(req.body.id)); else off.delete(String(req.body?.id));
  saveSettings({ nuvio: { ...cfg, disabled: [...off] } });
  res.json({ ok: true });
}));

// ---- playback ------------------------------------------------------------
// The app asks "how do I play this?" and gets back one address it can hand to the player.

// Sound changes asked for by the app (Night Mode, Volume Boost, Audio Delay): played through the server.
const audioFx = (b) => ({ night: !!b.nightMode, boost: Number(b.boost) || 0, delayMs: Number(b.delayMs) || 0, dialogue: !!b.dialogue });
const wantsFx = (b) => { const f = audioFx(b); return f.night || f.dialogue || f.boost > 0 || f.delayMs !== 0; };

const directChannels = new Set(); // live channels played straight from the provider (until restart)
// The Apple TV can play a channel's own link only when it's an HLS link in H.264. (HEVC in those
// links plays sound with a black picture, so HEVC channels always go through the server.)
const canDirect = (ch) => /^https?:\/\//i.test(ch.url) && /\.m3u8?(\?|$)/i.test(ch.url)
  && tuner.codecOf(ch.id) !== 'hevc' && !/hevc|h265|x265/i.test(ch.url);
app.post('/api/play', wrap(async (req, res) => {
  const b = req.body || {};
  if (b.source === 'jellyfin') {
    const info = await jelly.playInfo(b.id, { audioIndex: b.audioIndex ?? null, burnSubtitleIndex: b.burnSubtitleIndex ?? null, startTicks: b.startTicks || 0, forceVlc: !!b.forceVlc });
    if (!info.isAudio) trick.prepare(b.id, info.mediaSourceId); // scrubbing thumbnails, ready by the time the video loads
    if (!b.vlc || (!b.forceVlc && (wantsFx(b) || b.burnSubtitleIndex != null))) delete info.vlc;
    if (wantsFx(b) && !info.isAudio) {
      // Night mode: PirateTV evens out the sound itself, starting where you are in the movie.
      const { url, auth } = jelly.connection();
      const from = Math.max(0, Number(b.startSeconds) || 0);
      const sess = await sessions.start(`${url}/Videos/${b.id}/stream?static=true&MediaSourceId=${info.mediaSourceId}`, { headers: `Authorization: ${auth}\r\n`, audio: audioFx(b), seconds: from });
      return res.json({ ...info, url: `/api/session/${sess.id}/index.m3u8`, session: sess.id, offset: from, nightMode: true });
    }
    return res.json(info);
  }
  if (b.source === 'music') return res.json(await music.playInfo(b.id));
  if (b.source === 'live') {
    const ch = iptv.getChannel(b.id);
    if (!ch) throw new Error('Channel not found');
    // Start the channel now, so a problem comes back as a clear message instead of a player error.
    const preview = !!b.preview;
    // Channels the server couldn't start before go straight to the Apple TV (no 12-second wait).
    // Guide previews of ordinary channels (H.264 links from M3U lists) play the channel's own link
    // right on the Apple TV, like other IPTV apps — no waiting for the server to start a tuner.
    // (Not for Xtream logins, which usually allow one connection; not for HEVC, which shows black.)
    const src = iptv.sources().find((x) => x.id === (ch.source || 'main'));
    if (preview && canDirect(ch) && src?.type !== 'xtream') {
      tuner.learn(ch); // works out the channel's format in the background, for next time
      return res.json({ url: ch.url, live: true, direct: true, title: ch.name });
    }
    // The app's VLC player can play HEVC (and other formats the Apple TV can't) straight from the
    // provider in about a second, so those channels skip the server entirely. (No rewind that way.)
    const codec = tuner.codecOf(ch.id);
    if (b.vlc && !preview && /^https?:\/\//i.test(ch.url) && ((codec && codec !== 'h264') || directChannels.has(ch.id) || /hevc|h265|x265/i.test(ch.url))) {
      return res.json({ url: ch.url, live: true, title: ch.name, vlc: { url: ch.url, headers: { 'User-Agent': tuner.uaFor(ch) || 'VLC/3.0.21 LibVLC/3.0.21' } } });
    }
    if (directChannels.has(ch.id) && canDirect(ch)) return res.json({ url: ch.url, live: true, direct: true, title: ch.name });
    const t = tuner.acquire(ch.id, preview ? 'preview' : 'view');
    try {
      // Quick channels start in a second or two. If the server can't get one going fast, hand the
      // Apple TV the channel's own link instead (the way other IPTV apps play it), rather than
      // leaving you on a spinner. Rewinding isn't available that way.
      await tuner.waitForPlaylist(t, canDirect(ch) ? 15000 : 30000);
    } catch (e) {
      console.warn(`Channel ${ch.name} failed to start on the server: ${e.message} ${t.error || ''}`);
      if (canDirect(ch)) {
        tuner.drop(ch.id); // free the provider connection for the Apple TV
        directChannels.add(ch.id);
        return res.json({ url: ch.url, live: true, direct: true, title: ch.name });
      }
      throw new Error(`${ch.name} didn't start. ${e.message}`);
    }
    return res.json({ url: `/api/live/${ch.id}/index.m3u8${preview ? '?preview=1' : ''}`, live: true, title: ch.name });
  }
  if (b.source === 'catchup') {
    // Start Over: watch a show from its beginning using the provider's catch-up.
    const ch = iptv.getChannel(b.id);
    if (!ch) throw new Error('Channel not found');
    const sess = await sessions.start(iptv.catchupUrl(ch.id, Number(b.start), Number(b.stop)), { userAgent: getSettings().iptv.userAgent });
    return res.json({ url: `/api/session/${sess.id}/index.m3u8`, session: sess.id, title: b.title || ch.name });
  }
  if (b.source === 'recording') {
    const rec = getState().recordings.find((r) => r.id === b.id);
    if (!rec) throw new Error('Recording not found');
    return res.json({ url: rec.status === 'recording' ? `/api/recordings/${rec.id}/live/index.m3u8` : `/api/recordings/${rec.id}/file`, title: rec.title });
  }
  if (b.source === 'stream') {
    const s = b.stream || {};
    // Downloaded subtitles and skip-intro times for add-on titles (keyed by the title's id, like tt0903747:1:2).
    const extras = async (info) => {
      if (!b.key) return info;
      const ids = intros.idsFromAddonId(b.key, b.type);
      return { ...info, subtitles: subs.localTracks(b.key), segments: ids ? await intros.lookup(ids) : [] };
    };
    const from = Math.max(0, Number(b.startSeconds) || 0);
    // forceVlc: the app's own player couldn't decode this video, so VLC gets the original.
    if (wantsFx(b) && !b.forceVlc && (s.kind === 'url' || s.kind === 'torrent')) {
      let src = s.url;
      if (s.kind === 'torrent') {
        const f = await torrent.prepare(s.infoHash, { fileIdx: s.fileIdx, sources: s.sources, filename: s.filename });
        src = selfUrl(`/api/torrent/${f.infoHash}/${f.fileIdx}`, req);
      }
      const hdr = s.kind === 'url' ? Object.entries(streamHeaders(s)).map(([k, v]) => `${k}: ${v}\r\n`).join('') : '';
      const sess = await sessions.start(src, { audio: audioFx(b), seconds: from, headers: hdr, audioTrack: b.audioIndex ?? null });
      return res.json(await extras({ url: `/api/session/${sess.id}/index.m3u8`, session: sess.id, offset: from, nightMode: true, audio: sess.audio }));
    }
    if (s.kind === 'url') {
      // Many video sites refuse a link unless the request looks like it came from their own page,
      // so the server fetches it (with the site as the Referer and any headers the add-on gave).
      const hdrs = streamHeaders(s);
      // Playlists (HLS) with no special headers can go straight to the Apple TV, except Kodi add-on
      // links, which often only work from the server's own connection.
      if (/\.m3u8(\?|$)/i.test(s.url) && !s.headers && !/^plugin\./.test(s.addon || "") && !b.forceVlc) return res.json(await extras({ url: s.url }));
      // Peek at the start of the link first: is it really a video, and what kind?
      const peek = await peekStream(s.url, hdrs);
      if (peek.refused) return res.status(502).json({ error: peek.refused });
      if (b.forceVlc) {
        const h = peek.headers || hdrs, u = peek.url || s.url;
        const via = peek.kind === 'hls' ? `/api/hlsfix/list.m3u8?${hq(u, h)}` : `/api/addonproxy?u=${encodeURIComponent(u)}&raw=1&h=${encodeURIComponent(JSON.stringify(h))}`;
        return res.json(await extras({ url: via, vlc: { url: via } }));
      }
      if (peek.kind === 'mp4') {
        const h = peek.headers || hdrs;
        const direct = `/api/addonproxy?u=${encodeURIComponent(peek.url)}&raw=1&h=${encodeURIComponent(JSON.stringify(h))}`;
        // More than one sound track: play English (or the one you picked) — through the server
        // when that isn't the file's first track, since Apple's player would pick the first.
        const tracks = await sessions.probeAudio(peek.url, Object.entries(h).map(([k, v]) => `${k}: ${v}\r\n`).join(''));
        const pick = sessions.pickAudio(tracks, b.audioIndex ?? null);
        if (tracks.length > 1 && pick !== tracks[0].index) {
          const sess = await sessions.start(selfUrl(direct, req), { audioTrack: pick, seconds: from });
          return res.json(await extras({ url: `/api/session/${sess.id}/index.m3u8`, session: sess.id, offset: from, audio: sess.audio }));
        }
        return res.json(await extras({ url: direct, audio: tracks.length > 1 ? tracks.map((t) => ({ ...t, isDefault: t.index === pick })) : undefined }));
      }
      s.url = peek.url || s.url;
      if (peek.kind === 'hls') {
        // Playlists go through the cleaner (see /api/hlsfix), which also adds the site's headers.
        const clean = `/api/hlsfix/list.m3u8?${hq(s.url, peek.headers || hdrs)}`;
        if (b.vlc) return res.json(await extras({ url: clean, vlc: { url: clean } })); // VLC plays it as-is
        const sess = await sessions.start(selfUrl(`/api/hlsfix/list.m3u8?${hq(s.url, peek.headers || hdrs)}`, req), { audioTrack: b.audioIndex ?? null });
        return res.json(await extras({ url: `/api/session/${sess.id}/index.m3u8`, session: sess.id, audio: sess.audio }));
      }
      // A format the Apple TV can't play (MKV, WebM, FLV, AVI…): VLC plays the original instead of converting.
      if (b.vlc) {
        const raw = `/api/addonproxy?u=${encodeURIComponent(s.url)}&raw=1&h=${encodeURIComponent(JSON.stringify(peek.headers || hdrs))}`;
        return res.json(await extras({ url: raw, vlc: { url: raw } }));
      }
      const sess = await sessions.start(s.url, { headers: Object.entries(peek.headers || hdrs).map(([k, v]) => `${k}: ${v}\r\n`).join(''), audioTrack: b.audioIndex ?? null });
      return res.json(await extras({ url: `/api/session/${sess.id}/index.m3u8`, session: sess.id, audio: sess.audio }));
    }
    if (s.kind === 'torrent') {
      const f = await torrent.prepare(s.infoHash, { fileIdx: s.fileIdx, sources: s.sources, filename: s.filename });
      const raw = `/api/torrent/${f.infoHash}/${f.fileIdx}`;
      if (b.forceVlc) return res.json(await extras({ url: raw, name: f.name, vlc: { url: raw } }));
      if (f.mp4) {
        // Several sound tracks and English isn't the first (or you picked another): through the server.
        const tracks = await sessions.probeAudio(selfUrl(raw, req));
        const pick = sessions.pickAudio(tracks, b.audioIndex ?? null);
        if (tracks.length > 1 && pick !== tracks[0].index) {
          const sess = await sessions.start(selfUrl(raw, req), { audioTrack: pick, seconds: from });
          return res.json(await extras({ url: `/api/session/${sess.id}/index.m3u8`, session: sess.id, offset: from, name: f.name, audio: sess.audio }));
        }
        return res.json(await extras({ url: raw, name: f.name, audio: tracks.length > 1 ? tracks.map((t) => ({ ...t, isDefault: t.index === pick })) : undefined }));
      }
      if (b.vlc) return res.json(await extras({ url: raw, name: f.name, vlc: { url: raw } })); // MKV etc. straight to VLC
      const sess = await sessions.start(selfUrl(raw, req), { audioTrack: b.audioIndex ?? null });
      return res.json(await extras({ url: `/api/session/${sess.id}/index.m3u8`, session: sess.id, name: f.name, audio: sess.audio }));
    }
  }
  res.status(400).json({ error: 'Unknown thing to play' });
}));

// Headers for fetching an add-on's video link: a normal browser, coming from the site's own page.
const BROWSER_UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15';
// Kodi add-ons: send exactly what the add-on asked for, like Kodi does (Kodi's own browser name,
// and no made-up Referer — some sites refuse a video when the Referer is wrong, which gave "403").
const KODI_UA = 'Kodi/21.1 (X11; Linux x86_64) App_Bitness/64 Version/21.1-Git:20240831-c3d5a1a6f0';
function streamHeaders(s) {
  if (/^plugin\./.test(s.addon || '')) {
    const h = { ...(s.headers || {}) };
    if (!Object.keys(h).some((k) => k.toLowerCase() === 'user-agent')) h['User-Agent'] = KODI_UA;
    return h;
  }
  let origin = '';
  try { origin = new URL(s.url).origin + '/'; } catch {}
  return { 'User-Agent': BROWSER_UA, ...(origin ? { Referer: origin } : {}), ...(s.headers || {}) };
}

// Looks at the first few KB of an add-on's link. Sites often answer a link they won't serve with a
// web page instead of the video, which the Apple TV reports as "Cannot Decode".
async function peekStream(url, headers) {
  // If the site refuses, try again the other ways a player might ask (no Referer, a browser's name,
  // the site itself as the Referer) and remember whichever worked.
  let origin = '';
  try { origin = new URL(url).origin + '/'; } catch {}
  const noRef = Object.fromEntries(Object.entries(headers).filter(([k]) => k.toLowerCase() !== 'referer'));
  const tries = [headers, noRef, { ...noRef, 'User-Agent': BROWSER_UA }, { ...noRef, 'User-Agent': BROWSER_UA, ...(origin ? { Referer: origin } : {}) }];
  let last = null;
  for (const [i, h] of tries.entries()) {
    const r = await peekOnce(url, h, i > 0);
    if (!r.status) return { ...r, headers: h };
    last = r;
    if (![401, 403, 404, 410, 451].includes(r.status)) break;
  }
  return { refused: `The site wouldn't send this video (it answered ${last.status}). The link may have expired — go back and pick the video again.` };
}
async function peekOnce(url, headers, noRange) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 15000);
  try {
    const r = await fetch(url, { headers: noRange ? headers : { ...headers, Range: 'bytes=0-4095' }, redirect: 'follow', signal: ctrl.signal });
    const finalUrl = r.url || url;
    if (r.status >= 400) { try { r.body?.cancel(); } catch {} return { status: r.status }; }
    const reader = r.body?.getReader();
    const { value } = reader ? await reader.read() : { value: null };
    try { reader?.cancel(); } catch {}
    const head = Buffer.from(value || []);
    const text = head.subarray(0, 512).toString('latin1');
    const type = r.headers.get('content-type') || '';
    if (/^\s*#EXTM3U/.test(text)) return { kind: 'hls', url: finalUrl };
    if (/text\/html/i.test(type) || /^\s*</.test(text)) {
      return { refused: "The site sent a web page instead of the video (it's blocking outside players or the link has expired). Try another stream or search again." };
    }
    if (head.subarray(4, 8).toString('latin1') === 'ftyp') return { kind: 'mp4', url: finalUrl };
    return { kind: 'other', url: finalUrl }; // webm, flv, ts…: converted on the server
  } catch {
    return { kind: 'other', url }; // couldn't peek; let the converter try
  } finally { clearTimeout(timer); }
}

// ---- HLS cleaner for add-on videos -------------------------------------------
// Some sites disguise their video pieces (a fake picture header in front, a .png/.jpg name) so only
// their own player can use them. Kodi shrugs that off; ffmpeg doesn't ("obu_forbidden_bit…").
// This passes the playlist and its pieces through the server and cuts the disguise off.
const hq = (u, h, extra = '') => `u=${encodeURIComponent(u)}&h=${encodeURIComponent(JSON.stringify(h || {}))}${extra}`;
const fetchPiece = async (u, h) => Buffer.from(await (await fetchWith(u, h)).arrayBuffer());
async function fetchWith(u, h) {
  const r = await fetch(u, { headers: h, redirect: 'follow' });
  if (!r.ok) throw Object.assign(new Error(`The site answered ${r.status}`), { status: r.status });
  return r;
}
app.get('/api/hlsfix/list.m3u8', wrap(async (req, res) => {
  const u = String(req.query.u || '');
  let h = {}; try { h = JSON.parse(String(req.query.h || '{}')); } catch {}
  const r = await fetchWith(u, h).catch((e) => { res.status(e.status || 502).end(); return null; });
  if (!r) return;
  const base = r.url || u;
  const key = req.query.key ? `&key=${encodeURIComponent(String(req.query.key))}` : '';
  const abs = (x) => { try { return new URL(x, base).href; } catch { return x; } };
  let text = await r.text();
  // A list of qualities: keep only the best one. (Video converters take the first in the list,
  // which is usually the lowest — why videos looked like 480p instead of 1080p or 4K.)
  if (/#EXT-X-STREAM-INF/.test(text)) {
    const lines = text.split(/\r?\n/);
    let best = null;
    for (let i = 0; i < lines.length; i++) {
      if (!lines[i].startsWith('#EXT-X-STREAM-INF')) continue;
      const uri = lines.slice(i + 1).find((l) => l.trim() && !l.startsWith('#'));
      const res = (lines[i].match(/RESOLUTION=(\d+)x(\d+)/) || []).slice(1).map(Number);
      const score = (res[0] || 0) * (res[1] || 0) * 1e6 + Number((lines[i].match(/[^-]BANDWIDTH=(\d+)/) || [])[1] || 0);
      if (uri && (!best || score > best.score)) best = { score, inf: lines[i], uri };
    }
    if (best) {
      const keep = lines.filter((l) => l.startsWith('#EXTM3U') || l.startsWith('#EXT-X-VERSION') || l.startsWith('#EXT-X-MEDIA') || l.startsWith('#EXT-X-INDEPENDENT') || l.startsWith('#EXT-X-SESSION'));
      text = [...keep, best.inf, best.uri.trim()].join('\n') + '\n';
    }
  }
  let nextIsVariant = false;
  const out = text.split(/\r?\n/).map((line) => {
    const t = line.trim();
    if (!t) return line;
    if (t.startsWith('#')) {
      if (t.startsWith('#EXT-X-STREAM-INF')) nextIsVariant = true;
      // Keys, init pieces and other playlists named inside tags.
      return line.replace(/URI="([^"]+)"/g, (m, x) => {
        const isList = /#EXT-X-(MEDIA|I-FRAME-STREAM-INF)/.test(t);
        const route = isList ? '/api/hlsfix/list.m3u8' : '/api/hlsfix/seg.ts';
        return `URI="${route}?${hq(abs(x), h, (t.startsWith('#EXT-X-KEY') ? '&raw=1' : '') + key)}"`;
      });
    }
    const route = nextIsVariant || /\.m3u8(\?|$)/i.test(t) ? '/api/hlsfix/list.m3u8' : '/api/hlsfix/seg.ts';
    nextIsVariant = false;
    return `${route}?${hq(abs(t), h, key)}`;
  }).join('\n');
  // A finished video (not live): load all its pieces ahead on the server.
  if (/#EXT-X-ENDLIST/.test(text)) {
    const segs = text.split(/\r?\n/).map((l) => l.trim()).filter((l) => l && !l.startsWith('#') && !/\.m3u8?(\?|$)/i.test(l)).map(abs);
    if (segs.length) prefetch.aheadPieces(segs, h, fetchPiece);
  }
  res.setHeader('Content-Type', 'application/vnd.apple.mpegurl');
  res.send(out);
}));
app.get('/api/hlsfix/seg.ts', wrap(async (req, res) => {
  const u = String(req.query.u || '');
  let h = {}; try { h = JSON.parse(String(req.query.h || '{}')); } catch {}
  let buf = await prefetch.piece(u, h, fetchPiece).catch((e) => { res.status(e.status || 502).end(); return null; });
  if (!buf) return;
  if (!req.query.raw) {
    // A real video piece starts with 0x47 every 188 bytes (MPEG-TS); skip anything in front of that.
    if (buf[0] !== 0x47 || buf[188] !== 0x47) {
      for (let i = 1; i < Math.min(buf.length - 376, 65536); i++) {
        if (buf[i] === 0x47 && buf[i + 188] === 0x47 && buf[i + 376] === 0x47) { buf = buf.subarray(i); break; }
      }
    }
    // MP4-style pieces: cut to the first real box (ftyp / styp / moof).
    if (buf[0] !== 0x47) {
      const head = buf.subarray(0, 65536).toString('latin1');
      const at = ['ftyp', 'styp', 'moof'].map((b) => head.indexOf(b)).filter((i) => i >= 4).sort((a, b) => a - b)[0];
      if (at > 4) buf = buf.subarray(at - 4);
    }
    if (buf[0] === 0x47) res.setHeader('Content-Type', 'video/mp2t');
    else res.setHeader('Content-Type', 'application/octet-stream');
  }
  res.setHeader('Content-Length', buf.length);
  res.end(buf);
}));

// Passes an add-on's video file through the server with the right headers (seeking works too).
// Profiles ("Who's watching?").
app.get('/api/profiles', (req, res) => res.json(profiles.publicList()));
app.post('/api/profiles', wrap(async (req, res) => { const p = await profiles.create(req.body || {}, jelly.jf); jelly.clearBrowseCache(); res.json({ id: p.id }); }));
app.post('/api/profiles/:id', wrap(async (req, res) => { profiles.update(req.params.id, req.body || {}); res.json({ ok: true }); }));
app.delete('/api/profiles/:id', wrap(async (req, res) => { await profiles.remove(req.params.id, jelly.jf); res.json({ ok: true }); }));
app.post('/api/profiles/:id/check', (req, res) => res.json({ ok: profiles.checkPin(req.params.id, req.body?.pin) }));

app.get('/api/calendar', wrap(async (req, res) => res.json(await jelly.calendar())));
app.get('/api/ambient', wrap(async (req, res) => res.json(await jelly.ambient().catch(() => []))));
app.get('/api/suggest/:id', wrap(async (req, res) => res.json({ item: await jelly.suggestAfter(req.params.id).catch(() => null) })));

app.get('/api/kodi/img', wrap(async (req, res) => {
  let extra = {};
  try { extra = JSON.parse(String(req.query.h || '{}')) || {}; } catch {}
  const img = await kodi.image(String(req.query.u || ''), extra);
  if (!img) return res.status(404).end();
  res.setHeader('Content-Type', img.type);
  res.setHeader('Cache-Control', 'public, max-age=86400');
  res.end(img.buf);
}));

app.get('/api/addonproxy', wrap(async (req, res) => {
  const u = String(req.query.u || '');
  if (!/^https?:\/\//i.test(u)) return res.status(400).end();
  let extra = {};
  try { extra = JSON.parse(String(req.query.h || '{}')) || {}; } catch {}
  const headers = req.query.raw ? { ...extra } : streamHeaders({ url: u, headers: extra });
  // The whole video loads on the server in the background (so pausing lets it build up), and
  // what's already loaded is sent from here.
  prefetch.startFile(u, headers);
  if (prefetch.serveFile(u, req, res)) return;
  if (req.headers.range) headers.Range = req.headers.range;
  const ctrl = new AbortController();
  res.on('close', () => ctrl.abort());
  let up;
  try { up = await fetch(u, { headers, redirect: 'follow', signal: ctrl.signal }); } catch (e) { return res.status(502).end(); }
  res.status(up.status);
  for (const k of ['content-type', 'content-length', 'content-range', 'accept-ranges', 'last-modified', 'etag']) {
    const v = up.headers.get(k);
    if (v) res.setHeader(k, v);
  }
  if (req.method === 'HEAD' || !up.body) return res.end();
  const body = Readable.fromWeb(up.body);
  body.on('error', () => res.destroy());
  body.pipe(res);
}));

app.post('/api/live/:id/keepalive', (req, res) => { tuner.keepAlive(req.params.id); res.json({ ok: true }); });

app.get('/api/lyrics/:id', wrap(async (req, res) => res.json(await lyrics.forTrack(music.track(req.params.id)))));

// ---- scrubbing thumbnails --------------------------------------------------
app.get('/api/trick/:id/:file', (req, res) => {
  const p = trick.file(req.params.id, req.params.file);
  if (!p) return res.status(404).end();
  if (req.params.file.endsWith('.m3u8')) return sendPlaylist(res, p, keyOf(req));
  res.sendFile(p);
});

// ---- home automation & poster frames ----------------------------------------
app.post('/api/nowplaying', wrap(async (req, res) => {
  const snap = nowplaying.report(req.body, req.get('host'));
  // Trakt keeps your watch history (not for prerolls).
  if (snap.event && !req.body?.preroll) trakt.scrobble(snap.event, req.body?.item, snap.progress);
  res.json(snap);
}));
app.post('/api/trakt/connect', wrap(async (req, res) => res.json(await trakt.connect())));
app.get('/api/trakt/status', (req, res) => res.json(trakt.status()));
app.post('/api/trakt/disconnect', (req, res) => { trakt.disconnect(); res.json({ ok: true }); });
// The Apple TV home screen's top row (Top Shelf): Continue Watching and Next Up.
app.get('/api/topshelf', wrap(async (req, res) => {
  const b = jelly.configured() ? await jelly.browse('home').catch(() => ({ rows: [] })) : { rows: [] };
  const pick = (id) => (b.rows.find((r) => r.id === id)?.items || []).slice(0, 12);
  res.json({ continue: pick('continue'), nextup: pick('nextup') });
}));
app.get('/api/nowplaying', (req, res) => res.json(nowplaying.snapshot()));
app.get('/api/automation/webhooks', (req, res) => res.json(nowplaying.listWebhooks()));
app.post('/api/automation/webhooks', wrap(async (req, res) => res.json(nowplaying.saveWebhook(req.body || {}))));
app.delete('/api/automation/webhooks/:id', (req, res) => { nowplaying.removeWebhook(req.params.id); res.json({ ok: true }); });
app.post('/api/automation/webhooks/:id/test', wrap(async (req, res) => res.json(await nowplaying.testWebhook(req.params.id, req.body?.event))));
// ---- Kodi video add-ons (Cumination etc.) ----
app.get('/api/kodi/addons', (req, res) => res.json({ installed: kodi.installed(), installing: kodi.installing() }));
app.get('/api/kodi/catalog', wrap(async (req, res) => res.json(await kodi.catalog())));
app.post('/api/kodi/install', wrap(async (req, res) => { await kodi.install(String(req.body?.id || '')); res.json({ ok: true, installed: kodi.installed() }); }));
app.post('/api/kodi/update', wrap(async (req, res) => res.json(await kodi.update())));
app.delete('/api/kodi/addons/:id', (req, res) => { kodi.remove(req.params.id); res.json({ ok: true }); });
app.post('/api/kodi/repos', (req, res) => { kodi.addRepo(req.body?.link); res.json({ ok: true }); });
app.post('/api/kodi/run', wrap(async (req, res) => {
  const b = req.body || {};
  const addon = String(b.addon || '');
  const r = await kodi.run(addon, String(b.url || `plugin://${addon}/`), Array.isArray(b.answers) ? b.answers : [], b.context || {});
  // Things you've hidden on this add-on (sites you never watch…) are left out unless asked for.
  const hidden = new Set(getState().kodiHidden?.[addon] || []);
  const items = r.items.map((i) => ({ ...i, hidden: hidden.has(i.url) }));
  const hiddenCount = items.filter((i) => i.hidden).length;
  // Favorites (sites or videos you saved) are marked, and listed on the add-on's first page.
  const favs = getState().kodiFavorites?.[addon] || [];
  const favSet = new Set(favs.map((f) => f.url));
  let list = (b.showHidden ? items : items.filter((i) => !i.hidden)).map((i) => ({ ...i, favorite: favSet.has(i.url) }));
  const runUrl = String(b.url || `plugin://${addon}/`);
  const isFirstPage = !runUrl.split('?')[1];
  if (isFirstPage && !b.showHidden) {
    const shown = new Set(list.map((i) => i.url));
    list = [...list, ...favs.filter((f) => !shown.has(f.url)).map((f) => ({ ...f, favorite: true, hidden: false }))];
  }
  res.json({ ...r, items: list, hiddenCount });
}));
app.post('/api/kodi/favorite', (req, res) => {
  const addon = String(req.body?.addon || '');
  const it = req.body?.item || {};
  if (!addon || !it.url) return res.status(400).json({ error: 'Nothing to save' });
  const st = getState();
  st.kodiFavorites ||= {};
  const list = (st.kodiFavorites[addon] || []).filter((f) => f.url !== it.url);
  if (req.body?.on !== false) {
    list.push({ label: String(it.label || 'Favorite'), label2: it.label2 || null, url: String(it.url), folder: !!it.folder, playable: !!it.playable,
      thumb: it.thumb || null, fanart: it.fanart || null, plot: it.plot || null, duration: it.duration || null });
  }
  st.kodiFavorites[addon] = list;
  saveState();
  res.json({ ok: true, count: list.length });
});
app.post('/api/kodi/hide', (req, res) => {
  const addon = String(req.body?.addon || '');
  const urls = (Array.isArray(req.body?.urls) ? req.body.urls : []).map(String);
  const st = getState();
  st.kodiHidden ||= {};
  const set = new Set(st.kodiHidden[addon] || []);
  for (const u of urls) req.body?.on === false ? set.delete(u) : set.add(u);
  st.kodiHidden[addon] = [...set];
  saveState();
  res.json({ ok: true, hidden: set.size });
});
app.get('/api/kodi/file', (req, res) => {
  const f = kodi.filePath(req.query.p);
  if (!f) return res.status(404).end();
  res.setHeader('Cache-Control', 'public, max-age=86400');
  res.sendFile(f);
});

// ---- poster frame ("Now Showing") ----
app.get('/api/frame/state', wrap(async (req, res) => res.json(await frame.state(req.query.profile))));
app.get('/api/frame/idle', wrap(async (req, res) => res.json(await frame.idle(req.query.profile))));
app.get('/api/frame/profiles', (req, res) => res.json({ profiles: frame.profiles(), defaults: frame.DEFAULTS }));
app.put('/api/frame/profiles/:id', (req, res) => { const r = frame.saveProfile(req.params.id, req.body); frame.clearIdle(); res.json(r); });
app.delete('/api/frame/profiles/:id', wrap(async (req, res) => { frame.removeProfile(req.params.id); res.json({ ok: true }); }));
app.get('/api/frame/media', (req, res) => res.json(frame.listMedia()));
app.put('/api/frame/media/upload', wrap(async (req, res) => { const r = await frame.upload(req, req.query.name); frame.clearIdle(); res.json(r); }));
app.patch('/api/frame/media/:id', wrap(async (req, res) => { const r = frame.updateMedia(req.params.id, req.body); frame.clearIdle(); res.json(r); }));
app.delete('/api/frame/media/:id', (req, res) => { frame.removeMedia(req.params.id); frame.clearIdle(); res.json({ ok: true }); });
app.get('/api/frame/media/:id/file', (req, res) => {
  const f = frame.mediaFile(req.params.id);
  if (!f || !fs.existsSync(f)) return res.status(404).end();
  res.setHeader('Cache-Control', 'public, max-age=86400');
  res.sendFile(f);
});
// The old address still works.
app.get('/api/nowshowing/idle', wrap(async (req, res) => res.json(await frame.idle(req.query.profile))));
app.get('/nowshowing', (req, res) => res.sendFile(path.join(here, '..', 'public', 'nowshowing.html')));

// The dice button.
app.get('/api/random', wrap(async (req, res) => res.json(await jelly.random({
  kind: String(req.query.kind || 'any'), genre: String(req.query.genre || ''),
  unwatched: req.query.unwatched === '1', decade: String(req.query.decade || ''),
  maxMin: Number(req.query.maxMin) || 0, together: String(req.query.with || '').split(',').filter(Boolean),
}))));

// ---- prerolls -------------------------------------------------------------
app.get('/api/prerolls', (req, res) => res.json({ mode: getSettings().prerolls?.mode || 'off', items: prerolls.list() }));
app.put('/api/prerolls/upload', wrap(async (req, res) => res.json(await prerolls.upload(req, req.query.name))));
app.post('/api/prerolls/link', wrap(async (req, res) => res.json(prerolls.fromLink(req.body?.url, req.body?.title))));
app.post('/api/prerolls/:name/rename', wrap(async (req, res) => res.json(prerolls.rename(req.params.name, req.body?.to))));
app.delete('/api/prerolls/:name', (req, res) => { prerolls.remove(req.params.name); res.json({ ok: true }); });
app.get('/api/prerolls/file/:name', (req, res) => {
  const p = prerolls.filePath(req.params.name);
  if (!p) return res.status(404).end();
  res.sendFile(p);
});
// The app asks this right before starting a movie. type: movie | episode
app.get('/api/preroll', (req, res) => res.json(prerolls.pick(String(req.query.type || ''), String(req.query.genres || '').split(',').filter(Boolean)) || {}));
app.post('/api/prerolls/:name/rules', wrap(async (req, res) => res.json(prerolls.setRules(req.params.name, req.body || {}))));

app.get('/api/session/:id/:piece', (req, res) => {
  const s = sessions.get(req.params.id);
  if (!s) return res.status(404).end();
  if (req.params.piece === 'index.m3u8') return sendPlaylist(res, path.join(s.dir, 'index.m3u8'), keyOf(req));
  sendPiece(res, s.dir, req.params.piece);
});
app.delete('/api/session/:id', (req, res) => { sessions.stop(req.params.id); res.json({ ok: true }); });
app.all('/api/torrent/:hash/:idx', wrap(async (req, res) => torrent.serve(req, res, req.params.hash.toLowerCase(), req.params.idx)));

// ---- downloads ("Get it on server") -----------------------------------

app.post('/api/download', wrap(async (req, res) => {
  const b = req.body || {};
  const ids = b.providerIds || {};
  if (b.kind === 'movie') return res.json(await downloads.addMovie({ imdb: ids.imdb, tmdb: ids.tmdb, title: b.title }));
  if (b.kind === 'series') return res.json(await downloads.addSeries({ tvdb: ids.tvdb, imdb: ids.imdb, title: b.title, seasons: b.seasons || 'all' }));
  if (b.kind === 'torrent') return res.json(await downloads.keepTorrent({ infoHash: b.infoHash, sources: b.sources, name: b.title }));
  res.status(400).json({ error: 'kind must be movie, series or torrent' });
}));
app.get('/api/downloads', wrap(async (req, res) => res.json(await downloads.queue())));

// ---- home screen & search ----------------------------------------------

function liveSlide(c) {
  return {
    id: c.id, source: 'live', type: 'live', title: c.now?.title || c.name, overview: c.now?.desc || `Live on ${c.name}`,
    backdrop: c.now?.icon || null, logo: c.logo || null, poster: c.logo || null, thumb: c.now?.icon || c.logo || null,
    channel: { id: c.id, num: c.num, name: c.name, logo: c.logo }, now: c.now, next: c.next,
    progress: c.now ? (Date.now() - c.now.start) / (c.now.stop - c.now.start) : 0,
  };
}

// Home works like Netflix's: a banner of movies and shows (no live channels), then rows.
async function bannerFor(kind, addonRows) {
  const prefs = getSettings().playback || {};
  const list = await jelly.banner(prefs, kind).catch(() => []);
  if (prefs.bannerAddons && kind === 'home') {
    const picks = addonRows.flatMap((r) => r.items).filter((i) => i.backdrop && (i.type === 'movie' || i.type === 'series'));
    if (picks.length) list.splice(2, 0, picks[Math.floor(Math.random() * picks.length)]);
  }
  return list;
}

app.get('/api/home', wrap(async (req, res) => {
  const hiddenIds = new Set(getState().hiddenItems.map((h) => h.id));
  const [browse, addonRowsRaw, queue] = await Promise.all([
    jelly.browse('home').catch((e) => { console.warn('Home (Jellyfin):', e.message); return { rows: [] }; }),
    // Add-on rows are kept ready; the very first time, Home waits at most 4 seconds for them.
    Promise.race([addons.rows(), new Promise((r) => setTimeout(() => r([]), 4000))]).catch(() => []),
    // Home doesn't wait more than a couple of seconds for Radarr, Sonarr and qBittorrent.
    Promise.race([downloads.queue(), new Promise((r) => setTimeout(() => r([]), 2500))]).catch(() => []),
  ]);
  const addonRows = addonRowsRaw.map((r) => ({ ...r, items: r.items.filter((i) => !hiddenIds.has(i.id)) })).filter((r) => r.items.length);
  const billboard = jelly.addRankBadges(await bannerFor('home', addonRows), browse.ranks);
  const favs = iptv.listChannels().filter((c) => c.favorite);
  const st = getState();
  const recs = st.recordings.filter((r) => r.status === 'done' || r.status === 'recording').slice(0, 24).map((r) => ({
    id: r.id, source: 'recording', type: 'recording', title: r.title, overview: `${r.channelName} · ${new Date(r.start).toLocaleString()}`,
    recording: r.status === 'recording', watched: r.watched, channel: { id: r.channelId, name: r.channelName, logo: iptv.getChannel(r.channelId)?.logo || null },
    thumb: iptv.getChannel(r.channelId)?.logo || null,
  }));

  const rows = [...browse.rows];
  // Your Trakt Watchlist, for the titles you have.
  const wl = trakt.configured() ? await trakt.watchlist().then((l) => jelly.findByIds(l)).catch(() => []) : [];
  if (wl.length) rows.splice(Math.min(2, rows.length), 0, { id: 'trakt-watchlist', title: 'From Your Trakt Watchlist', style: 'expand', items: wl.slice(0, 30) });
  // Your live channels and recordings sit a few rows down, after the "keep watching" rows.
  const extra = [];
  if (favs.length) extra.push({ id: 'fav-live', title: 'Live Now on Your Channels', style: 'live', items: favs.map(liveSlide) });
  if (recs.length) extra.push({ id: 'recordings', title: 'Your Recordings', style: 'wide', items: recs });
  rows.splice(Math.min(3, rows.length), 0, ...extra);
  // A Watch Party going on another Apple TV: join it from the top of Home.
  const partyRow = liveParties().map((p) => ({ ...p.item, party: p.code, partyHost: p.host, overview: `Watch Party · started on another Apple TV · click to join` }));
  if (partyRow.length) rows.unshift({ id: 'watch-party', title: 'Join the Watch Party', style: 'wide', items: partyRow });
  // Tonight's Double Feature and the theme of the week, from your own movies.
  const curated = jelly.configured() ? await jelly.curatedRows().catch(() => []) : [];
  rows.splice(Math.min(3 + extra.length, rows.length), 0, ...curated);
  const newMusic = music.recentAlbums(24);
  if (newMusic.length) rows.push({ id: 'music', title: 'Recently Added Music', style: 'square', items: newMusic });
  rows.push(...addonRows.map((r) => ({ ...r, style: 'expand' })));
  if (queue.length) rows.push({ id: 'downloads', title: 'Coming to Your Server', style: 'download', items: queue.map((q, i) => ({ id: 'dl' + i, source: 'download', type: 'download', title: q.title, overview: `${q.source} · ${Math.round((q.progress || 0) * 100)}%`, progress: q.progress || 0 })) });
  if (req.query.options === '1') return res.json(rowOptions('home', rows));
  res.json({ billboard, rows: visibleRows('home', rows) });
}));

// The Add-ons tab: every catalog from every add-on you've added, with a banner of their titles.
app.get('/api/browse/addons', wrap(async (req, res) => {
  const hiddenIds = new Set(getState().hiddenItems.map((h) => h.id));
  const raw = await addons.rows({ max: 40 }).catch(() => []);
  const rows = raw.map((r) => ({ ...r, style: 'expand', items: r.items.filter((i) => !hiddenIds.has(i.id)) })).filter((r) => r.items.length);
  // Banner: a few titles that have big background pictures, from different rows.
  const seen = new Set();
  const picks = [];
  for (const r of [...rows].sort(() => Math.random() - 0.5)) {
    const i = r.items.find((x) => x.backdrop && (x.type === 'movie' || x.type === 'series') && !seen.has(x.id));
    if (i) { seen.add(i.id); picks.push(i); }
    if (picks.length >= 6) break;
  }
  if (req.query.options === '1') return res.json(rowOptions('addons', rows));
  res.json({ page: 'addons', billboard: picks, rows: visibleRows('addons', rows) });
}));

// ---- Which rows show on each page (Settings › Rows in the app) ----
// "Because You Watched" rows count as one, whatever the title.
const rowKey = (id) => (/^because\d*$/.test(id) ? 'because' : id);
const hiddenRowSet = (page) => new Set(getSettings().hiddenRows?.[page] || []);
function visibleRows(page, rows) {
  const hidden = hiddenRowSet(page);
  return hidden.size ? rows.filter((r) => !hidden.has(rowKey(r.id))) : rows;
}
// Rows that can appear on a page (including ones that happen to be empty right now), and whether they're hidden.
const USUAL_ROWS = {
  home: [['continue', 'Continue Watching'], ['nextup', 'Next Up'], ['mylist', 'My List'], ['trakt-watchlist', 'From Your Trakt Watchlist'], ['fav-live', 'Live Now on Your Channels'], ['recordings', 'Your Recordings'], ['double-feature', "Tonight's Double Feature"], ['theme-week', 'This Week: (theme)'], ['new', 'New on PirateTV'], ['top-shows', 'Top 10 TV Shows'], ['top-movies', 'Top 10 Movies'], ['because', 'Because You Watched…'], ['again', 'Watch It Again'], ['acclaimed', 'Critically Acclaimed'], ['music', 'Recently Added Music'], ['downloads', 'Coming to Your Server']],
  movies: [['continue', 'Continue Watching'], ['mylist', 'My List'], ['new', 'New Movies'], ['top', 'Top 10 Movies'], ['because', 'Because You Watched…'], ['again', 'Watch It Again'], ['acclaimed', 'Critically Acclaimed'], ['collections', 'Collections']],
  shows: [['continue', 'Continue Watching'], ['nextup', 'Next Up'], ['mylist', 'My List'], ['new', 'New TV Shows'], ['top', 'Top 10 TV Shows'], ['because', 'Because You Watched…'], ['again', 'Watch It Again'], ['acclaimed', 'Critically Acclaimed']],
  addons: [],
};
function rowOptions(page, rows) {
  const hidden = hiddenRowSet(page);
  const out = new Map(USUAL_ROWS[page]?.map(([id, title]) => [id, { id, title, kind: 'row' }]) || []);
  for (const r of rows) {
    const id = rowKey(r.id);
    if (out.has(id)) continue;
    const kind = id.startsWith('genre:') ? 'genre' : id.startsWith('addon:') ? 'addon' : id.startsWith('lib:') ? 'library' : 'row';
    out.set(id, { id, title: id === 'because' ? 'Because You Watched…' : r.title, subtitle: r.subtitle || null, kind });
  }
  // Hidden rows aren't built into the page, but should still be listed so they can be turned back on.
  for (const id of hidden) if (!out.has(id)) out.set(id, { id, title: id.replace(/^(genre|addon|lib):/, '').replace(/:.*$/, ''), kind: id.split(':')[0] === id ? 'row' : id.split(':')[0] });
  return [...out.values()].map((o) => ({ ...o, hidden: hidden.has(o.id) }));
}
app.put('/api/rows/:page', (req, res) => {
  const page = ['home', 'movies', 'shows', 'addons'].includes(req.params.page) ? req.params.page : null;
  if (!page) return res.status(400).json({ error: 'Unknown page' });
  const ids = Array.isArray(req.body?.hidden) ? req.body.hidden.map(String) : [];
  const s = getSettings();
  s.hiddenRows = { ...(s.hiddenRows || {}), [page]: ids };
  saveSettings({});
  res.json({ ok: true });
});

// Movies and Shows pages: their own banner and rows, like Netflix's tabs.
app.get('/api/browse/:kind', wrap(async (req, res) => {
  const kind = req.params.kind === 'shows' ? 'shows' : 'movies';
  const [billboard, browse, addonRaw] = await Promise.all([
    bannerFor(kind, []), jelly.browse(kind),
    // Add-on lists of this kind (Popular Movies, Trending Shows…) go under your own rows.
    Promise.race([addons.rows({ max: 40 }), new Promise((r) => setTimeout(() => r([]), 4000))]).catch(() => []),
  ]);
  const type = kind === 'shows' ? 'series' : 'movie';
  const hiddenIds = new Set(getState().hiddenItems.map((h) => h.id));
  const addonRows = addonRaw
    .map((r) => ({ ...r, style: 'expand', items: r.items.filter((i) => i.type === type && !hiddenIds.has(i.id)) }))
    .filter((r) => r.items.length >= 4);
  const rows = [...browse.rows, ...addonRows];
  if (req.query.options === '1') return res.json(rowOptions(kind, rows));
  res.json({ billboard: jelly.addRankBadges(billboard, browse.ranks), rows: visibleRows(kind, rows) });
}));

app.get('/api/mylist', wrap(async (req, res) => res.json(jelly.configured() ? await jelly.myList(req.query.kind || 'home', 200) : [])));

app.get('/api/search', wrap(async (req, res) => {
  const q = String(req.query.q || '').trim();
  if (!q) return res.json({ channels: [], library: [], addons: [], addonGroups: [] });
  const needle = q.toLowerCase();
  const channels = iptv.listChannels().filter((c) => c.name.toLowerCase().includes(needle) || c.now?.title?.toLowerCase().includes(needle)).slice(0, 30).map(liveSlide);
  const [library, addonResults] = await Promise.all([
    jelly.configured() ? jelly.search(q).catch(() => []) : [],
    addons.searchGroups(q).catch(() => []),
  ]);
  const hiddenIds = new Set(getState().hiddenItems.map((h) => h.id));
  // One row per add-on, under its own name.
  const addonGroups = addonResults.map((g) => ({ ...g, items: g.items.filter((i) => !hiddenIds.has(i.id)) })).filter((g) => g.items.length);
  const seen = new Set();
  const flat = addonGroups.flatMap((g) => g.items).filter((r) => (seen.has(r.type + r.id) ? false : seen.add(r.type + r.id)));
  res.json({ channels, library: [...library, ...music.search(q)], addons: flat, addonGroups });
}));

// ---- web pages -----------------------------------------------------------

app.use(express.static(path.join(here, '..', 'public')));
app.get('/', (req, res) => res.sendFile(path.join(here, '..', 'public', 'index.html')));

app.listen(PORT, () => {
  console.log(`PirateTV server is running on port ${PORT}`);
  iptv.startAutoRefresh();
  dvr.start();
  music.startAutoScan();
  jelly.keepPagesWarm();
  setTimeout(() => { addons.rows().catch(() => {}); addons.rows({ max: 40 }).catch(() => {}); }, 3000);
});
