# PirateTV for Apple TV

The Apple TV app. The server lives on the `main` branch.

## Get it onto your Apple TV

1. Every push to this branch builds the app on GitHub. When the **Build Apple TV app** action finishes, download the newest `PirateTV-tvOS-….ipa` from the **Releases** page.
2. Open atvloadly, pick your Apple TV, upload the .ipa, and install. To get updates automatically, use atvloadly's **More › Track updates** with `PixlPirate-Studio/PirateTV` and turn on "Install updates automatically".
3. Open PirateTV and enter your server address, like `http://192.168.0.185:8790`.

## Build it yourself on the MacBook (optional)

```sh
brew install xcodegen
cd appletv
xcodegen generate
open PirateTV.xcodeproj
```

Pick your Apple TV as the run target and press Run. Xcode will ask you to choose your Apple ID team the first time.

## What's in it

- **Home**: a rotating banner (trailers and live channels play behind it), with Netflix-style rows for Continue Watching, Next Up, favorite channels, On Now, recordings, each Jellyfin library, add-on catalogs and downloads.
- **Live TV**: a live preview at the top and the TV guide below. Filter by favorites, channel groups or hidden channels. Hold the clickpad to favorite, hide or record a show, or record every episode.
- **Player**: Apple's own player plus Skip Intro / Skip Credits / Next Episode, subtitles drawn by the app (timing and size adjustable in the top bar), Find Subtitles Online, audio tracks, playback speed, and Record while watching live TV.
- **Details**: trailer, seasons and episodes, cast, More Like This, Get It on Server, Get This Season, My List, Hide.
- **Add-ons**: pick a stream. "Instant" streams play while they load. Hold on one to keep it on the server.
- **Movies / Shows / Music**: grids with sorting, genres and an unwatched filter.
- **DVR**: recordings, coming up, and series recordings.
- **Settings**: auto-skip, autoplay, trailers, subtitle language, show/hide/refresh/add libraries, hidden titles, download queue.
