# PirateTV

A Netflix-style live TV and media app for Apple TV, with a self-hosted server that runs on Unraid.

- **`main` branch** — the server (this branch). It runs in Docker.
- **`appletv` branch** — the Apple TV app. You sideload it with atvloadly.

## What the server does

| Feature | How |
|---|---|
| Live TV + TV guide | Your IPTV provider (M3U link or Xtream Codes login) plus the XMLTV guide |
| Favorite and hidden channels | Saved on the server |
| "Switchboard" | Opens one provider connection per channel and shares it between watching and recording. Respects your "channels at once" limit |
| DVR | Record now, record a show from the guide, scheduled times, and "record every airing" series rules. Recordings stay in PirateTV (nothing is added to Jellyfin) |
| Jellyfin | Your movies and shows, Continue Watching, Next Up, watch progress, favorites, and show/hide/refresh libraries. Nothing new is added to Jellyfin |
| Music | Read straight from your music folder: tags, album art and FLAC conversion done by PirateTV |
| Skip intro/credits | Intro/credits times Jellyfin already has, then the file's chapters, then IntroDB (free, no key) |
| Subtitles | Drawn by the app (adjustable timing and size). Search and download from OpenSubtitles built in, with no Jellyfin plugins (paste your OpenSubtitles app key on the settings page once). Image subtitles get burned in |
| Trailers | Jellyfin trailer files, or YouTube trailers through yt-dlp |
| Add-ons | Stremio add-on links: catalogs become rows, streams become play options |
| Instant streaming | Torrents play while they load. Temporary files clean themselves up |
| Get it on server | Movies → Radarr, shows → Sonarr, torrents → qBittorrent |
| Hide things | Hide any movie, show or add-on title from the whole app |

## Install on Unraid

1. Copy `templates/piratetv.xml` to `/boot/config/plugins/dockerMan/templates-user/` on your Unraid USB, or fill in the same values by hand under **Docker → Add Container**.
2. The image is `ghcr.io/pixlpirate-studio/piratetv:latest`. It's private, so Unraid uses the GitHub login you already set up.
3. Start it, then open `http://YOUR-SERVER:8790` and fill in **Settings**:
   - Live TV provider (M3U link, or Xtream server/username/password) and how many channels you can watch at once
   - Jellyfin address and API key (use the local address, like `http://192.168.0.185:8096`)
   - Radarr, Sonarr and qBittorrent addresses and keys for "Get it on server"
4. Point the **Music** path at your music folder (`/mnt/disks/Music/Music`). PirateTV only reads it.

### Running it through your VPN (optional)

To send instant streaming through NordLynx like qBittorrent, set PirateTV's **Network Type** to `container:nordlynx` and add port 8790 to the NordLynx container. Then use your server's local IP addresses (not `localhost`) for Jellyfin, Radarr and the rest.

### AMD graphics

The template passes `/dev/dri` through. Under **Settings → Video**, pick "Convert with AMD graphics" only if a channel won't play with "Pass through".

## Server API (for the app)

All addresses start with `/api`. If you set an access key, send it as the `X-PirateTV-Key` header or `?key=`.

- `GET /home` — banner slides and rows
- `GET /channels`, `GET /guide?hours=6`, `POST /channels/:id/favorite`, `POST /channels/:id/hidden`
- `POST /play` — `{source: jellyfin|live|recording|stream, …}` → `{url, subtitles, audio, segments, nextUp}`
- `POST /trailer`, `GET /subtitles/search?source=&id=` (or `imdb/season/episode`), `POST /subtitles/download {key, fileId}`
- `GET /dvr`, `POST /dvr/record`, `POST /dvr/schedule`, `POST /dvr/rules`, `DELETE /recordings/:id`
- `GET /libraries`, `POST /libraries/:id/hidden`, `POST /libraries/refresh`
- `GET /library/music`, `GET /item/music/:id`, `GET /music/track/:id/stream`, `GET /music/art/:id`
- `POST /hide`, `GET /hidden`
- `GET /item/jellyfin/:id`, `GET /item/addon/:type/:id`, `GET /streams/:type/:id`, `GET /search?q=`
- `POST /download` — `{kind: movie|series|torrent, …}`, `GET /downloads`
