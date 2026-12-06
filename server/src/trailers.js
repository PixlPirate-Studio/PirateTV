// Trailers: Jellyfin's own trailer files, or YouTube trailers fetched with yt-dlp and played through the server.
import { execFile } from 'node:child_process';
import * as sessions from './sessions.js';

const cache = new Map(); // youtube url -> { url, at }

// YouTube now makes yt-dlp solve a JavaScript puzzle, so it borrows the server's own Node.js to do it.
// It asks for separate HD video and audio (YouTube only offers low quality as one combined file).
function ytDirect(url) {
  const hit = cache.get(url);
  if (hit && Date.now() - hit.at < 3 * 3600e3) return Promise.resolve(hit);
  return new Promise((resolve, reject) => {
    const args = ['--no-warnings', '--no-playlist', '--js-runtimes', `node:${process.execPath}`,
      '-f', 'bv*[height<=1080][vcodec^=avc1]+ba[ext=m4a]/bv*[height<=1080]+ba/b[ext=mp4]/b', '-g', url];
    execFile('yt-dlp', args, { timeout: 60000 }, (err, out, stderr) => {
      if (err) {
        const why = String(stderr || err.message).trim().split('\n').filter((l) => /ERROR/.test(l)).pop() || String(stderr).trim().split('\n').pop() || err.message;
        console.warn('Trailer (yt-dlp) failed:', why);
        if (/sign in|bot/i.test(why)) return reject(new Error("YouTube is blocking the server right now (it asked to confirm it's not a bot). If PirateTV runs through your VPN, YouTube often does this."));
        return reject(new Error('Could not load the trailer from YouTube: ' + why.replace(/^ERROR:\s*/, '').slice(0, 160)));
      }
      const lines = String(out).trim().split('\n').filter(Boolean);
      const result = { video: lines[0], audio: lines[1] || null, at: Date.now() };
      cache.set(url, result);
      resolve(result);
    });
  });
}

export async function playYouTube(urlOrId) {
  const url = /^https?:/.test(urlOrId) ? urlOrId : `https://www.youtube.com/watch?v=${urlOrId}`;
  const direct = await ytDirect(url);
  // Played through the server so it works even when the server's internet goes through a VPN.
  const s = await sessions.start(direct.video, { audioUrl: direct.audio });
  return { url: `/api/session/${s.id}/index.m3u8`, session: s.id, trailer: true };
}
