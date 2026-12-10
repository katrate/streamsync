<p align="center">
  <img src="app/assets/branding/logo.png" width="120" alt="StreamSync logo">
</p>

# streamsync

Synchronized group music player.

One person queues and plays; everyone else listens in lockstep. Built on `yt-dlp` for fetching and WebSockets for keeping every client on the same track, timestamp, and playback state.

## What it does

- Host a room, share the link, and anyone who joins hears the same song at the same time.
- Playlist queue is shared: anyone can add a track, and the host controls playback.
- Playback state (playing/paused, position) is mirrored across clients so people don't drift.

## Stack

- Node.js server with `express` (HTTP) + `ws` (WebSockets).
- `yt-dlp` for resolving and streaming audio from supported sources.
- Browser client connects over WebSocket and plays audio locally.

## How it works (short)

1. Client connects to the server over WebSocket.
2. Host adds tracks; `yt-dlp` resolves the stream URL.
3. Server streams audio out and broadcasts playback state.
4. Each client plays the same stream locally and stays synced to the host's position.

## Limitations
- Windows and Android are working and tested, but macOS/iOS aren't tested yet due to the unavailability of devices — they may have bugs/errors.
- On Windows, install v1.9.1 or later. v1.8 had a playback bug on some machines and an updater that kept offering the same release; v1.9 fixed both. v1.9.1 fixes Local Wi-Fi rooms (hotspot address detection, codes reset on recreate) and makes Leave delete the room everywhere. If you're on an older build, install v1.9.1 once manually — updates after that are one click.
- This is a personal project, not a polished product. Edge cases, mobile support, and abuse resistance are best-effort.
- Streaming copyrighted material may be restricted by the source or by your local laws — use only what you're allowed to.
