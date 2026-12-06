// DVR: records live TV to the recordings folder, where Jellyfin can pick it up.
// A recording borrows the channel's tuner, so watching and recording the same channel uses one connection.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawn } from 'node:child_process';
import { DIRS, getSettings, getState, saveState, base } from './store.js';
import { getChannel, allProgrammes } from './iptv.js';
import * as tuner from './tuner.js';

const active = new Map(); // scheduleId -> { proc, channelId, recId }
const TMP = path.join(DIRS.recordings, '.inprogress');
fs.mkdirSync(TMP, { recursive: true });

const newId = () => crypto.randomBytes(6).toString('hex');
const safe = (s) => String(s || 'Recording').replace(/[\\/:*?"<>|]+/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 120);

function stamp(ms) {
  const d = new Date(ms);
  const p = (n) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(d.getHours())}${p(d.getMinutes())}`;
}

// ---- schedules ---------------------------------------------------------

export function addSchedule({ channelId, title, start, end, ruleId = null }) {
  const st = getState();
  if (!getChannel(channelId)) throw new Error('Channel not found');
  start = Number(start); end = Number(end);
  if (!(end > start)) throw new Error('End time must be after start time');
  const dup = st.schedules.find((s) => s.channelId === channelId && Math.abs(s.start - start) < 60000);
  if (dup) return dup;
  const s = { id: newId(), channelId, title: title || 'Recording', start, end, ruleId, status: 'scheduled' };
  st.schedules.push(s);
  saveState();
  return s;
}

export function removeSchedule(id) {
  const st = getState();
  if (active.has(id)) stopRecording(id);
  st.schedules = st.schedules.filter((s) => s.id !== id);
  saveState();
}

// A rule records every airing that matches: a series title (any time), or a fixed time slot that repeats.
export function addRule(rule) {
  const st = getState();
  const r = {
    id: newId(),
    kind: rule.kind === 'slot' ? 'slot' : 'series',
    channelId: rule.channelId || null,
    title: rule.title || '',
    days: Array.isArray(rule.days) ? rule.days : [0, 1, 2, 3, 4, 5, 6],
    startTime: rule.startTime || '', // "19:30" for slot rules
    minutes: Number(rule.minutes) || 60,
    keep: Number(rule.keep) || 0, // 0 = keep everything
  };
  if (r.kind === 'series' && !r.title) throw new Error('A series rule needs a title');
  if (r.kind === 'slot' && (!r.channelId || !/^\d{1,2}:\d{2}$/.test(r.startTime))) throw new Error('A time-slot rule needs a channel and a start time');
  st.rules.push(r);
  saveState();
  expandRules();
  return r;
}

export function removeRule(id) {
  const st = getState();
  st.rules = st.rules.filter((r) => r.id !== id);
  st.schedules = st.schedules.filter((s) => s.ruleId !== id || active.has(s.id));
  saveState();
}

function expandRules() {
  const st = getState();
  const guide = allProgrammes();
  const now = Date.now();
  const horizon = now + 36 * 3600e3;
  for (const r of st.rules) {
    if (r.kind === 'series') {
      for (const [channelId, progs] of Object.entries(guide)) {
        if (r.channelId && r.channelId !== channelId) continue;
        for (const p of progs) {
          if (p.start > now - 60000 && p.start < horizon && p.title.toLowerCase() === r.title.toLowerCase()) {
            addSchedule({ channelId, title: p.title, start: p.start, end: p.stop, ruleId: r.id });
          }
        }
      }
    } else {
      const [h, m] = r.startTime.split(':').map(Number);
      for (let dayOffset = 0; dayOffset < 2; dayOffset++) {
        const d = new Date(now);
        d.setDate(d.getDate() + dayOffset);
        d.setHours(h, m, 0, 0);
        if (!r.days.includes(d.getDay())) continue;
        if (d.getTime() + r.minutes * 60000 < now) continue;
        if (!getChannel(r.channelId)) continue;
        addSchedule({ channelId: r.channelId, title: r.title || getChannel(r.channelId).name, start: d.getTime(), end: d.getTime() + r.minutes * 60000, ruleId: r.id });
      }
    }
  }
}

// ---- recording ---------------------------------------------------------

async function startRecording(s) {
  const ch = getChannel(s.channelId);
  if (!ch) { s.status = 'failed'; s.error = 'Channel no longer exists'; saveState(); return; }
  const holder = 'rec:' + s.id;
  let t;
  try {
    t = tuner.acquire(s.channelId, holder);
    await tuner.waitForPlaylist(t);
  } catch (e) {
    tuner.release(s.channelId, holder);
    s.status = 'failed'; s.error = e.message; saveState();
    console.warn(`Recording "${s.title}" could not start: ${e.message}`);
    return;
  }
  const st = getState();
  const recId = newId();
  const work = path.join(TMP, recId);
  fs.mkdirSync(work, { recursive: true });
  const args = [
    '-hide_banner', '-loglevel', 'error', '-live_start_index', '-1',
    '-i', path.join(t.dir, 'index.m3u8'),
    '-map', '0', '-c', 'copy',
    '-f', 'hls', '-hls_time', '6', '-hls_playlist_type', 'event',
    '-hls_segment_filename', path.join(work, 'seg%06d.ts'),
    path.join(work, 'index.m3u8'),
  ];
  const proc = spawn('ffmpeg', args, { stdio: ['pipe', 'ignore', 'pipe'] });
  let err = '';
  proc.stderr.on('data', (d) => { err = String(d).slice(-400); });
  const rec = { id: recId, scheduleId: s.id, title: s.title, channelId: ch.id, channelName: ch.name, start: Date.now(), end: s.end, status: 'recording', file: '', size: 0, watched: false };
  st.recordings.unshift(rec);
  s.status = 'recording';
  saveState();
  active.set(s.id, { proc, channelId: ch.id, recId });
  proc.on('exit', () => finish(s.id, rec, work, err));
  console.log(`Recording started: ${s.title} on ${ch.name}`);
}

function stopRecording(scheduleId) {
  const a = active.get(scheduleId);
  if (!a) return;
  try { a.proc.stdin.write('q'); } catch {}
  setTimeout(() => { try { a.proc.kill('SIGTERM'); } catch {} }, 8000);
}

async function finish(scheduleId, rec, work, err) {
  const a = active.get(scheduleId);
  active.delete(scheduleId);
  if (a) tuner.release(a.channelId, 'rec:' + scheduleId);
  const st = getState();
  const s = st.schedules.find((x) => x.id === scheduleId);
  const folder = path.join(DIRS.recordings, safe(rec.title));
  fs.mkdirSync(folder, { recursive: true });
  const out = path.join(folder, `${safe(rec.title)} (${stamp(rec.start)}).mp4`);
  // If ffmpeg was stopped hard, close the playlist so the joining step knows where it ends.
  const pl = path.join(work, 'index.m3u8');
  try {
    const text = fs.readFileSync(pl, 'utf8');
    if (!text.includes('#EXT-X-ENDLIST')) fs.appendFileSync(pl, '\n#EXT-X-ENDLIST\n');
  } catch {}
  // Join the pieces into one MP4 that Jellyfin and the Apple TV both play.
  const ok = await new Promise((resolve) => {
    const p = spawn('ffmpeg', ['-hide_banner', '-loglevel', 'error', '-y', '-i', path.join(work, 'index.m3u8'), '-map', '0', '-c', 'copy', '-bsf:a', 'aac_adtstoasc', '-movflags', '+faststart', out]);
    p.on('exit', (code) => resolve(code === 0));
  });
  if (ok) {
    rec.file = out;
    rec.size = fs.statSync(out).size;
    rec.status = 'done';
    fs.rmSync(work, { recursive: true, force: true });
  } else {
    rec.status = 'failed';
    rec.error = err || 'Could not save the recording';
  }
  rec.end = Date.now();
  if (s) s.status = rec.status === 'done' ? 'done' : 'failed';
  st.schedules = st.schedules.filter((x) => x.status === 'scheduled' || x.status === 'recording');
  applyKeepLimits();
  saveState();
  console.log(`Recording ${rec.status}: ${rec.title}`);
  if (rec.status === 'done' && getSettings().dvr.refreshJellyfin) refreshJellyfin();
}

function applyKeepLimits() {
  const st = getState();
  for (const r of st.rules.filter((x) => x.keep > 0)) {
    // Recordings are newest first, so everything past "keep" is the oldest.
    const mine = st.recordings.filter((rec) => rec.status === 'done' && rec.title.toLowerCase() === (r.title || '').toLowerCase());
    for (const old of mine.slice(r.keep)) deleteRecording(old.id, { save: false });
  }
}

async function refreshJellyfin() {
  const jf = getSettings().jellyfin;
  if (!jf.url || !jf.apiKey) return;
  try { await fetch(`${base(jf.url)}/Library/Refresh`, { method: 'POST', headers: { 'X-Emby-Token': jf.apiKey } }); } catch {}
}

export function deleteRecording(id, { save = true } = {}) {
  const st = getState();
  const rec = st.recordings.find((r) => r.id === id);
  if (!rec) return;
  if (rec.status === 'recording') {
    const entry = [...active.entries()].find(([, a]) => a.recId === id);
    if (entry) stopRecording(entry[0]);
    return;
  }
  if (rec.file) {
    try { fs.rmSync(rec.file, { force: true }); } catch {}
    try { fs.rmdirSync(path.dirname(rec.file)); } catch {}
  }
  st.recordings = st.recordings.filter((r) => r.id !== id);
  if (save) saveState();
}

export function stopNow(recId) {
  const entry = [...active.entries()].find(([, a]) => a.recId === recId);
  if (entry) {
    const s = getState().schedules.find((x) => x.id === entry[0]);
    if (s) s.end = Date.now();
    stopRecording(entry[0]);
  }
}

// While a show is still recording you can watch it from the start.
export function recordingPlaylistDir(recId) {
  return path.join(TMP, recId);
}

export function recordNow(channelId, programme) {
  const now = Date.now();
  const end = programme?.stop && programme.stop > now ? programme.stop : now + 60 * 60000;
  return addSchedule({ channelId, title: programme?.title || getChannel(channelId)?.name, start: now, end });
}

function tick() {
  const st = getState();
  const { paddingBeforeMin = 1, paddingAfterMin = 5 } = getSettings().dvr;
  const now = Date.now();
  for (const s of st.schedules) {
    const from = s.start - paddingBeforeMin * 60000;
    const to = s.end + paddingAfterMin * 60000;
    if (s.status === 'scheduled' && now >= from && now < to && !active.has(s.id)) startRecording(s);
    else if (active.has(s.id) && now >= to) stopRecording(s.id);
    else if (s.status === 'scheduled' && now >= to) s.status = 'missed';
  }
  const before = st.schedules.length;
  st.schedules = st.schedules.filter((s) => s.status !== 'missed');
  if (st.schedules.length !== before) saveState();
}

export function start() {
  // Anything left "recording" from before a restart gets marked as failed.
  const st = getState();
  for (const r of st.recordings) if (r.status === 'recording') { r.status = 'failed'; r.error = 'Server restarted during recording'; }
  for (const s of st.schedules) if (s.status === 'recording') s.status = 'scheduled';
  saveState();
  expandRules();
  setInterval(tick, 10_000);
  setInterval(expandRules, 15 * 60_000);
}

export function overview() {
  const st = getState();
  return { schedules: st.schedules, rules: st.rules, recordings: st.recordings };
}

export function markWatched(id, watched = true) {
  const rec = getState().recordings.find((r) => r.id === id);
  if (rec) { rec.watched = watched; saveState(); }
}

export { expandRules };
