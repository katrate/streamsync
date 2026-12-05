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

## Get started

```bash
npm install
npm start
```

Point your browser at the printed URL. Share that URL with the people you want in the room.

## How it works (short)

1. Client connects to the server over WebSocket.
2. Host adds tracks; `yt-dlp` resolves the stream URL.
3. Server streams audio out and broadcasts playback state.
4. Each client plays the same stream locally and stays synced to the host's position.

## How to Fix Streaming

YouTube sometimes blocks Render's datacenter IP, so audio stops resolving after a while. You can fix it by giving the server a logged-in YouTube session.

### Website (https://streamsync-9mhl.onrender.com)

1. Export a Netscape `cookies.txt` from YouTube.
   - The simplest way is the **Get cookies.txt LOCALLY** browser extension on a logged-in YouTube tab.
   - Prefer a burner/alt account.
2. In the Render Dashboard, open **streamsync → Environment**.
3. Add an environment variable:
   - **Key:** `YOUTUBE_COOKIES`
   - **Value:** the full contents of the `cookies.txt` file.
4. Redeploy (Render usually picks up env var changes on the next deploy; a manual redeploy is safest).

`server.js` reads `YOUTUBE_COOKIES` and writes it to a temp cookies file that `yt-dlp` uses, which bypasses the datacenter IP block.

### Native apps (.apk, .exe, .ipa, macOS)

Native apps resolve YouTube audio directly on each device's own Wi-Fi/mobile connection — not on Render's IP — while still using Render only for room sync. They are **not** affected by Render's datacenter IP block, so this step is only for the hosted website.

## Limitations

- This is a personal project, not a polished product. Edge cases, mobile support, and abuse resistance are best-effort.
- Streaming copyrighted material may be restricted by the source or by your local laws — use only what you're allowed to.
- Cookie-based YouTube auth is a workaround for a datacenter IP block, not a long-term guarantee. YouTube can change behavior at any time.