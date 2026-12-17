# Room connection migration: Render WebSocket → Trystero P2P

Status: **scaffold only**. The app still defaults to the existing Render
WebSocket transport. This change adds the transport boundary, the Trystero
protocol primitives, tests, and this migration plan. It does not bump the app
version or publish a release.

## Why a scaffold first

Trystero is a JavaScript library (current packages are `@trystero-p2p/*`), so
the Flutter app cannot import it directly. The Dart side mirrors the small
wire-protocol pieces the room needs, behind a transport interface, while the
current server path stays untouched and rollback-safe.

```
RoomController
   │  room protocol messages (joined / room_state / error / pong)
   ▼
RoomTransport (abstract)
   ├── WebSocketRoomTransport  → Render /ws + /api/room-audio (current default)
   └── TrysteroRoomTransport   → P2P scaffold (opt-in only; not wired for use yet)
```

### Files added

| File | Purpose |
| --- | --- |
| `app/lib/services/room_transport.dart` | `RoomTransport` interface, request object, factory typedef |
| `app/lib/services/room_transport_factory.dart` | `STREAMSSYNC_ROOM_TRANSPORT` build-time switch (default `websocket`) |
| `app/lib/services/websocket_room_transport.dart` | Existing Render WebSocket connection wrapped behind `RoomTransport` |
| `app/lib/services/trystero/protocol.dart` | App ID, topic hashing, tracker URLs, tracker JSON messages |
| `app/lib/services/trystero/bencode.dart` | Binary-safe bencode codec for BitTorrent/legacy tracker payloads |
| `app/lib/services/trystero/signaling.dart` | Tracker announce/offer/answer signaling over WebSocket |
| `app/lib/services/trystero/action_router.dart` | Multiplexed action frames + peer join/leave registry |
| `app/lib/services/trystero/peer_mesh.dart` | Peer mesh scaffold; WebRTC adapter boundary |
| `app/lib/services/trystero/room_transport.dart` | `RoomTransport` scaffold placeholder (reports opt-in errors clearly) |

`RoomController` now creates and drives a `RoomTransport` instead of owning a
`WebSocketChannel` directly. The protocol it speaks is unchanged, so the
WebSocket behavior (create/join, reconnect backoff, PIN prompt, sync timers,
audio upload frames, leave deletion) stays the same.

## Target Trystero protocol

These values match Trystero v1's `torrent` strategy.

- `libName`: `Trystero`
- `appId`: `com.streamsync.app` (stable; changing it splits the network)
- Room topic path: `["Trystero","com.streamsync.app","<ROOM>"]` with the room
  code uppercased
- Tracker `info_hash`: base64url (unpadded) SHA-256 of the room topic path.
  For `ABC123`:
  `rb3ZdXPrEMSxOfxBPfMoVlM3o_83wPmkvtyoURDaYXI`
- Per-peer topic: hash of `[<room topic path>, <peerId>]`
- Default trackers (from `@trystero-p2p/torrent`):
  - `wss://open.ftorrent.com`
  - `wss://tracker.webtorrent.dev`
  - `wss://tracker.openwebtorrent.com`
  - `wss://tracker.btorrent.xyz`
  - `wss://tracker.files.fm:7073/announce`

Tracker signaling is JSON over WebSocket in Trystero v1:

```json
{
  "action": "announce",
  "info_hash": "rb3ZdXPrEMSxOfxBPfMoVlM3o_83wPmkvtyoURDaYXI",
  "peer_id": "peer1",
  "numwant": 5,
  "offers": [
    {
      "offer_id": "offer1",
      "offer": {"type": "offer", "sdp": "..."}
    }
  ]
}
```

Answers use the same `announce` envelope with `answer`, `offer_id`, and
`to_peer_id`. The bencode codec is retained for BitTorrent tracker
compatibility and future bridge use; it is not on the v1 JSON tracker wire.

### Action multiplexing

Room actions share WebRTC data channels using a compact JSON envelope:

```json
{"a": "room_action", "d": {"type": "play", "position": 12.5}}
```

`TrysteroActionRouter` registers handlers per action, dispatches incoming
frames with the sending peer ID, ignores malformed/unknown frames, and routes
sends either to one peer or to every connected peer. `TrysteroPeerRegistry`
tracks peer join/leave events independently of the WebRTC implementation.

## Host-authority model

The Render server is currently authoritative for room state. In P2P there is
no server, so the room host becomes the authoritative peer:

1. **Join handshake** — a joiner opens data channels to known peers, sends a
   `join_request` action with display name and optional PIN, and waits for the
   host's `joined` / `room_state` response (or `error` with
   `PIN_REQUIRED` / `INVALID_PIN`, matching today's server protocol).
2. **State ownership** — the host owns the `RoomState`: current track, queue,
   playback state/position, loop mode, autoplay, host-only lock, member list,
   PIN hash, and audio readiness flags. Joiners keep a local cache only.
3. **Action flow** — clients send existing actions (`play_track`,
   `add_to_queue`, `play`, `pause`, `seek`, `track_ready`, ...) to the host.
   The host validates permissions/rate limits, mutates state, and broadcasts
   `room_state` to all peers. Clients do not apply local authoritative
   changes.
4. **Leaving** — an explicit `leave_room` action removes the member
   immediately; when the last member leaves, the room is gone (preserving the
   current full-deletion behavior). Abrupt drops use the existing grace
   window, then remove the member.
5. **Host migration** — if the host disappears permanently, the remaining
   peers deterministically promote the oldest connected peer and transfer the
   latest state. The host device is also the audio source, so migration must
   reset `audioReady` until the new host can relay.
6. **Clock sync** — `ping` / `pong` actions over the data channel measure RTT
   and offset, using host timestamps for `updatedAt` and `serverTime`.
7. **Security/validation** — keep the server's input sanitization, queue and
   room limits, host-only checks, and PIN hashing. Room codes remain
   capability tokens; avoid leaking them through tracker metadata beyond the
   hashed topic. Signaling encryption/password options can be layered on
   top of Trystero signaling in a later phase.

## Audio transfer decision

The Render server also relays audio: the host uploads the current track's
bytes over binary WebSocket frames, and clients play
`/api/room-audio/:code` with HTTP Range support. Two phases keep this
manageable:

- **Phase 1 (control plane first): keep audio on Render.** Move only room
  presence/state/actions to Trystero. `/api/room-audio/:code`,
  `/api/stream/:videoId`, `/api/search`, and the invite landing page stay on
  Render. This de-risks the P2P control plane and keeps iOS/Windows codec
  behavior (including Windows resolving Opus/WebM locally) unchanged.
- **Phase 2 (optional media over P2P): chunked transfer over data channels.**
  Host splits AAC bytes into bounded chunks (for example 16 KiB), sends them
  with sequence numbers and backpressure/ACK, and joiners reassemble to a
  temp file served locally (or loaded directly). Keep direct YouTube
  resolution as fallback, keep the 32 MiB cap, and verify a SHA-256 before
  marking `audioReady`. Do not reuse the old binary WebSocket framing.

Open question for phase 2: whether mobile background playback and symmetric
NATs make P2P audio transfer worthwhile versus keeping a small HTTP relay.
The migration can stop after phase 1 if audio relay cost is acceptable.

## Feature flag and rollback

- Default: `--dart-define=STREAMSSYNC_ROOM_TRANSPORT=websocket` (or omitted).
- Opt-in: `--dart-define=STREAMSSYNC_ROOM_TRANSPORT=trystero`.
- Today the Trystero opt-in reports a clear error instead of hanging because
  the WebRTC adapter and host-authority engine are not wired yet.
- Rollback is flipping the define back to `websocket` and rebuilding. The
  Render server, invite links (`https://streamsync-9mhl.onrender.com/?room=...`),
  and deep-link handling are unchanged. No room data needs migration.

## Phased rollout

1. **Scaffold (this change)**
   - Transport abstraction; existing WebSocket path behind it.
   - Trystero protocol hashing, tracker URL normalization, bencode codec,
     tracker signaling, action router, peer lifecycle, peer mesh boundary.
   - Unit tests for bencode, topic hashes, tracker URLs/messages, action
     routing, peer lifecycle, and tracker signaling with a fake socket.
2. **Data channels + host authority (next)**
   - Add a WebRTC adapter implementing `TrysteroPeerLinkFactory` (evaluate
     `flutter_webrtc` or platform channels; confirm Android/Windows/macOS/iOS
     support and data-channel message limits).
   - Implement offer creation/answer handling/ICE, plus the host-authoritative
     room engine mapping existing messages to actions.
   - Add integration tests with an in-memory/fake peer network: create, join,
     PIN, queue/play/pause/seek, leave deletion, reconnect, host migration.
3. **Opt-in beta**
   - Enable via the dart-define on Android/Windows first; keep WebSocket as
     fallback and report which transport is active.
   - Verify invite deep links still join, sync drift stays within bounds, and
     leave still deletes the room.
4. **Media decision**
   - Either keep Render audio relay (phase 1) or implement chunked P2P audio
     with fallback. Measure NAT traversal success and TURN needs.
5. **Default switch and cleanup**
   - Make Trystero the default after a soak period; keep the WebSocket
     implementation for one release as rollback.
   - Only then remove the `/ws` room server from `server.js` while keeping
     REST/search/landing endpoints (or move them if desired).

## Known gaps / risks

- No WebRTC dependency or native permissions are added yet; the scaffold
  intentionally stops at `TrysteroPeerLinkFactory`.
- TURN/relay fallback is required for peers behind restrictive NATs; public
  trackers are best-effort signaling only.
- Mobile background execution, sleep, and network changes affect WebRTC
  connectivity more than a single server WebSocket; reconnect/grace logic
  must be revalidated on device.
- Host authority means the host device must stay online for reliable control;
  host migration needs careful conflict handling.
- No Android device/emulator or Windows toolchain is available in this
  environment, so on-device P2P and Windows builds are not verified here.

## Verification commands

```powershell
cd app
flutter pub get
dart format lib test
flutter analyze
flutter test
```
