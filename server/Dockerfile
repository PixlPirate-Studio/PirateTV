FROM node:22-bookworm-slim

# ffmpeg does the live TV / DVR / playback work; mesa drivers let it use AMD graphics (VA-API).
RUN apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg mesa-va-drivers ca-certificates curl tini \
    python3 python3-six python3-requests python3-websocket python3-pip \
 && pip3 install --no-cache-dir --break-system-packages cloudscraper \
 && rm -rf /var/lib/apt/lists/* \
 && curl -L -o /usr/local/bin/yt-dlp https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_linux \
 && chmod +x /usr/local/bin/yt-dlp

WORKDIR /app
COPY package*.json ./
RUN npm ci --omit=dev && npm cache clean --force
COPY src ./src
COPY public ./public
# Kodi video add-ons (like Cumination) run under PirateTV's small pretend-Kodi.
COPY kodi ./kodi

ENV PORT=8790 CONFIG_DIR=/config RECORDINGS_DIR=/recordings CACHE_DIR=/cache MUSIC_DIR=/music NODE_ENV=production
VOLUME ["/config", "/recordings", "/cache"]
EXPOSE 8790
HEALTHCHECK --interval=60s --timeout=5s CMD curl -fs http://127.0.0.1:8790/ >/dev/null || exit 1

# Keep yt-dlp current (YouTube changes often), then start the server.
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["sh", "-c", "(yt-dlp -U >/dev/null 2>&1 &) ; exec node src/index.js"]
