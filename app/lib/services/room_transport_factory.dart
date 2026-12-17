import 'room_transport.dart';
import 'trystero/room_transport.dart';
import 'websocket_room_transport.dart';

/// Build-time switch for the room transport migration.
///
/// `--dart-define=STREAMSSYNC_ROOM_TRANSPORT=trystero` selects the P2P
/// scaffold; the default stays on the Render WebSocket server so flipping the
/// flag back is the rollback path. See `docs/trystero-migration.md`.
const String _transportMode = String.fromEnvironment(
  'STREAMSSYNC_ROOM_TRANSPORT',
  defaultValue: 'websocket',
);

RoomTransportKind configuredRoomTransportKind() =>
    _transportMode.trim().toLowerCase() == 'trystero'
    ? RoomTransportKind.trystero
    : RoomTransportKind.websocket;

RoomTransportFactory defaultRoomTransportFactory() {
  switch (configuredRoomTransportKind()) {
    case RoomTransportKind.trystero:
      return TrysteroRoomTransport.new;
    case RoomTransportKind.websocket:
      return WebSocketRoomTransport.new;
  }
}
