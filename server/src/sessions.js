// Play sessions for things the Apple TV can't play directly (MKV files from add-ons or torrents).
// ffmpeg repackages them into HLS on the fly. Video is copied when it's H.264/HEVC, so it's light on the CPU.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawn, execFile } from 'node:child_process';
import { DIRS, getSettings } from './store.js';
import { inputArgs, hasGpu } from './tuner.js';

const ROOT = path.join(DIRS.cache, 'sessions');
fs.rmSync(ROOT, { recursive: true, force: true });
fs.mkdirSync(ROOT, { recursive: true });
const sessions = new Map();
const IDLE_MS = 2 * 60_000;

// Night mode: evens out the sound (loud explosions come down, quiet talking comes up)
// and lifts the voice range a little.
export const NIGHT_MODE = 'acompressor=threshold=0.06:ratio=5:attack=8:release=250:makeup=3,equalizer=f=2500:t=q:w=1.2:g=4,dynaudnorm=f=250:g=13:m=8,alimiter=limit=0.95';

function probe(url, headers = '') {
  return new Promise((resolve) => {
    execFile('ffprobe', ['-v', 'error', ...(headers ? ['-headers', headers] : []), '-select_streams', 'v:0', '-show_entries', 'stream=codec_name,pix_fmt', '-of', 'csv=p=0', url], { timeout: 30000 }, (err, out) => {
      const [codec = '', pix = ''] = err ? [] : String(out).trim().split('\n')[0].split(',');
      // The Apple TV can't decode 10-bit H.264 or unusual colour formats, so those get converted.
      const okPix = codec === 'h264' ? ['yuv420p', 'yuvj420p'] : codec === 'hevc' ? ['yuv420p', 'yuv420p10le'] : [];
      resolve(okPix.includes(pix) ? codec : codec ? `${codec}:convert` : '');
    });
  });
}

// headers: extra request headers (like Jellyfin's sign-in); nightMode: evened-out sound with clearer voices.
// The sound changes PirateTV can make: night mode, volume boost (+% louder) and delay (ms; + = later).
// Dialogue Boost: pulls voices forward (from the centre of the mix) so speech is easy to follow
// without turning up the explosions.
export const DIALOGUE = 'aformat=channel_layouts=stereo,dialoguenhance=original=0.8:enhance=2.2:voice=6,equalizer=f=2000:t=q:w=1.4:g=2.5,alimiter=limit=0.95';
export function audioFilter({ night = false, boost = 0, delayMs = 0, dialogue = false } = {}) {
  const f = [];
  const d = Math.round(Number(delayMs) || 0);
  if (d > 0) f.push(`adelay=${d}:all=1`);
  if (d < 0) f.push(`atrim=start=${(-d / 1000).toFixed(3)}`, 'asetpts=PTS-STARTPTS');
  if (dialogue) f.push(DIALOGUE);
  if (night) f.push(NIGHT_MODE);
  const g = 1 + Math.max(0, Math.min(300, Number(boost) || 0)) / 100;
  if (g > 1) f.push(`volume=${g.toFixed(2)}`, 'alimiter=limit=0.97');
  return f.join(',');
}

// ---- sound tracks ---------------------------------------------------------------
const isEnglish = (t) => /^(en|eng|english)$/i.test(t.language || '') || /\benglish\b/i.test(t.title || '');
const LANGS = { eng: 'English', en: 'English', spa: 'Spanish', es: 'Spanish', fre: 'French', fra: 'French', fr: 'French', ger: 'German', deu: 'German', de: 'German',
  ita: 'Italian', it: 'Italian', por: 'Portuguese', pt: 'Portuguese', rus: 'Russian', ru: 'Russian', jpn: 'Japanese', ja: 'Japanese', kor: 'Korean', ko: 'Korean',
  chi: 'Chinese', zho: 'Chinese', zh: 'Chinese', hin: 'Hindi', hi: 'Hindi', ara: 'Arabic', ar: 'Arabic', tur: 'Turkish', tr: 'Turkish', pol: 'Polish', pl: 'Polish',
  dut: 'Dutch', nld: 'Dutch', nl: 'Dutch', swe: 'Swedish', sv: 'Swedish', tha: 'Thai', th: 'Thai', vie: 'Vietnamese', vi: 'Vietnamese', ukr: 'Ukrainian', uk: 'Ukrainian' };
/** The video's sound tracks, with readable names ("English · 5.1 · AC3"), in file order. */
export function probeAudio(url, headers = '') {
  return new Promise((resolve) => {
    execFile('ffprobe', ['-v', 'error', ...(headers ? ['-headers', headers] : []), '-select_streams', 'a',
      '-show_entries', 'stream=codec_name,channels:stream_tags=language,title', '-of', 'json', url], { timeout: 15000 }, (err, out) => {
      if (err) return resolve([]);
      try {
        const list = (JSON.parse(out).streams || []).map((st, n) => {
          const language = st.tags?.language && st.tags.language !== 'und' ? st.tags.language : '';
          const name = LANGS[language.toLowerCase()] || (language ? language.toUpperCase() : '');
          const ch = st.channels >= 8 ? '7.1' : st.channels >= 6 ? '5.1' : st.channels === 2 ? 'Stereo' : st.channels === 1 ? 'Mono' : '';
          const title = [st.tags?.title || name || `Track ${n + 1}`, ch, (st.codec_name || '').toUpperCase()].filter(Boolean).join(' · ');
          return { index: n, language, title };
        });
        resolve(list);
      } catch { resolve([]); }
    });
  });
}
/** Which track to play: the one asked for, otherwise English, otherwise the first. */
export function pickAudio(list, wanted = null) {
  if (wanted != null && list.some((t) => t.index === Number(wanted))) return Number(wanted);
  return (list.find(isEnglish) || list[0])?.index ?? 0;
}

export async function start(url, { seconds = 0, audioUrl = null, userAgent = '', headers = '', nightMode = false, audio = null, audioTrack = null } = {}) {
  const af = audioFilter(audio || { night: nightMode });
  const id = crypto.randomBytes(6).toString('hex');
  const dir = path.join(ROOT, id);
  fs.mkdirSync(dir, { recursive: true });
  const [codec, tracks] = await Promise.all([probe(url, headers), audioUrl ? [] : probeAudio(url, headers)]);
  const pick = pickAudio(tracks, audioTrack);
  const mode = getSettings().iptv.videoMode;
  let video = ['-c:v', 'copy'];
  if (!['h264', 'hevc'].includes(codec)) {
    video = mode !== 'cpu' && hasGpu()
      ? ['-vaapi_device', '/dev/dri/renderD128', '-vf', 'format=nv12,hwupload', '-c:v', 'h264_vaapi', '-b:v', '8M']
      : ['-c:v', 'libx264', '-preset', 'veryfast', '-crf', '20'];
  }
  const args = [
    ...(seconds ? ['-ss', String(seconds)] : []),
    ...(headers ? ['-headers', headers] : []),
    ...inputArgs(url, userAgent),
    // A second input when video and sound come as separate files (YouTube trailers).
    ...(audioUrl ? ['-reconnect', '1', '-reconnect_streamed', '1', '-reconnect_delay_max', '5', '-i', audioUrl] : []),
    '-map', '0:v:0?', '-map', audioUrl ? '1:a:0' : `0:a:${pick}?`, ...video,
    ...(codec === 'hevc' ? ['-tag:v', 'hvc1'] : []),
    ...(af ? ['-af', af] : []),
    '-c:a', 'aac', '-b:a', '256k', '-ac', '2',
    '-f', 'hls', '-hls_time', '6', '-hls_playlist_type', 'event',
    // Apple TV needs HEVC in fMP4 pieces; everything else uses plain .ts pieces.
    '-hls_segment_type', codec === 'hevc' ? 'fmp4' : 'mpegts',
    '-hls_segment_filename', path.join(dir, codec === 'hevc' ? 'seg%06d.m4s' : 'seg%06d.ts'),
    path.join(dir, 'index.m3u8'),
  ];
  const proc = spawn('ffmpeg', args, { stdio: ['ignore', 'ignore', 'pipe'] });
  // The sound tracks go back to the app for its Audio menu (the one playing is marked).
  const s = { id, dir, proc, last: Date.now(), error: '', audio: tracks.map((t) => ({ ...t, isDefault: t.index === pick })) };
  proc.stderr.on('data', (d) => { s.error = String(d).slice(-500); });
  sessions.set(id, s);
  // Wait for the first piece so the player has something to start with.
  const until = Date.now() + 30000;
  while (Date.now() < until) {
    try { if (fs.readFileSync(path.join(dir, 'index.m3u8'), 'utf8').includes('#EXTINF')) return s; } catch {}
    if (proc.exitCode !== null && proc.exitCode !== 0) break;
    await new Promise((r) => setTimeout(r, 300));
  }
  if (proc.exitCode === 0) return s;
  stop(id);
  throw new Error('Could not start playback: ' + (s.error || 'timed out'));
}

export function get(id) {
  const s = sessions.get(id);
  if (s) s.last = Date.now();
  return s;
}

export function stop(id) {
  const s = sessions.get(id);
  if (!s) return;
  sessions.delete(id);
  try { s.proc.kill('SIGTERM'); } catch {}
  setTimeout(() => fs.rmSync(s.dir, { recursive: true, force: true }), 2000);
}

setInterval(() => {
  for (const s of sessions.values()) if (Date.now() - s.last > IDLE_MS) stop(s.id);
}, 30_000);
