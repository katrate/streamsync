import 'dart:async';

import '../room_transport.dart';

/// P2P room transport scaffold.
///
/// The protocol primitives live in this directory (`protocol.dart`,
/// `signaling.dart`, `action_router.dart`, `peer_mesh.dart`). Two pieces are
/// still required before this transport can replace the Render WebSocket:
///
/// 1. A WebRTC data-channel adapter implementing `TrysteroPeerLinkFactory`.
/// 2. The host-authoritative room engine that maps the existing room messages
///    onto multiplexed P2P actions.
///
/// Until then an explicit opt-in reports a clear error instead of hanging on
/// a connection that can never complete. See `docs/trystero-migration.md`.
class TrysteroRoomTransport implements RoomTransport {
  final RoomTransportRequest request;

  final StreamController<Map<String, dynamic>> _messages =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<void> _closed = StreamController<void>.broadcast();
  bool _disposed = false;

  TrysteroRoomTransport(this.request);

  @override
  Stream<Map<String, dynamic>> get messages => _messages.stream;

  @override
  Stream<void> get closed => _closed.stream;

  @override
  Future<void> connect() async {
    // Keep the error asynchronous, like a failed network connect, so the
    // controller has finished wiring its listeners before it receives it.
    scheduleMicrotask(() {
      if (_disposed || _messages.isClosed) return;
      _messages.add({
        'type': 'error',
        'message':
            'Trystero P2P rooms are not enabled in this build yet. '
            'Use the default WebSocket transport.',
      });
    });
  }

  @override
  void send(Map<String, dynamic> message) {
    // Outgoing room actions will be routed through TrysteroActionRouter.
  }

  @override
  void sendBinary(List<int> bytes) {
    // Audio relay over data channels is a later migration phase.
  }

  @override
  Future<void> close() async {
    if (_disposed) return;
    _disposed = true;
    if (!_messages.isClosed) await _messages.close();
    if (!_closed.isClosed) await _closed.close();
  }
}
