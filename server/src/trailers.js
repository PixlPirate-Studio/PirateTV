// Trailers: Jellyfin's own trailer files, or YouTube trailers fetched with yt-dlp and played through the server.
import { execFile } from 'node:child_process';
import * as sessions from './sessions.js';

const cache = new Map(); // youtube url -> { url, at }

function ytDirect(url) {
  const hit = cache.get(url);
  if (hit && Date.now() - hit.at < 3 * 3600e3) return Promise.resolve(hit.url);
  return new Promise((resolve, reject) => {
    execFile('yt-dlp', ['-q', '--no-warnings', '--no-playlist', '-f', 'b[ext=mp4][height<=1080]/b[ext=mp4]/b', '-g', url], { timeout: 45000 }, (err, out) => {
      if (err) return reject(new Error('Could not load the trailer from YouTube'));
      const direct = String(out).trim().split('\n')[0];
      cache.set(url, { url: direct, at: Date.now() });
      resolve(direct);
    });
  });
}

export async function playYouTube(urlOrId) {
  const url = /^https?:/.test(urlOrId) ? urlOrId : `https://www.youtube.com/watch?v=${urlOrId}`;
  const direct = await ytDirect(url);
  // Played through the server so it works even when the server's internet goes through a VPN.
  const s = await sessions.start(direct);
  return { url: `/api/session/${s.id}/index.m3u8`, session: s.id, trailer: true };
}
