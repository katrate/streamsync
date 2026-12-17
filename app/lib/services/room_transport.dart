import 'room_code_codec.dart';

/// Everything a transport needs to open one room connection attempt.
class RoomTransportRequest {
  /// True while creating a room; false when joining an existing code.
  final bool create;
  final String? code;
  final String clientId;
  final String displayName;
  final String? pin;
  final bool serverRoom;
  final HostEndpoint? endpoint;

  const RoomTransportRequest({
    required this.create,
    required this.code,
    required this.clientId,
    required this.displayName,
    required this.pin,
    required this.serverRoom,
    required this.endpoint,
  });
}

/// Transport-neutral room connection.
///
/// Messages use the existing room protocol (`joined`, `room_state`, `error`,
/// `pong`, ...) so [RoomController] does not need a separate code path per
/// backend. The WebSocket implementation talks to the Render server; the
/// Trystero implementation is the P2P scaffold in `trystero/`.
abstract class RoomTransport {
  /// Decoded JSON messages from the room.
  Stream<Map<String, dynamic>> get messages;

  /// Emits once if the connection drops unexpectedly.
  Stream<void> get closed;

  Future<void> connect();

  void send(Map<String, dynamic> message);

  void sendBinary(List<int> bytes);

  Future<void> close();
}

typedef RoomTransportFactory = RoomTransport Function(
  RoomTransportRequest request,
);

enum RoomTransportKind { websocket, trystero }
