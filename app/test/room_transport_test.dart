import 'package:flutter_test/flutter_test.dart';
import 'package:streamsync_app/services/room_code_codec.dart';
import 'package:streamsync_app/services/room_transport.dart';
import 'package:streamsync_app/services/room_transport_factory.dart';
import 'package:streamsync_app/services/trystero/room_transport.dart';
import 'package:streamsync_app/services/websocket_room_transport.dart';

const _request = RoomTransportRequest(
  create: false,
  code: 'ABC123',
  clientId: 'client-1234',
  displayName: 'Listener',
  pin: null,
  serverRoom: true,
  endpoint: HostEndpoint('streamsync-9mhl.onrender.com', 443),
);

void main() {
  test('default transport stays on the Render WebSocket path', () {
    expect(configuredRoomTransportKind(), RoomTransportKind.websocket);
    expect(
      defaultRoomTransportFactory()(_request),
      isA<WebSocketRoomTransport>(),
    );
  });

  test('Trystero scaffold reports a clear opt-in error', () async {
    final transport = TrysteroRoomTransport(_request);
    final messages = <Map<String, dynamic>>[];
    final sub = transport.messages.listen(messages.add);

    await transport.connect();
    await Future<void>.delayed(Duration.zero);

    expect(messages, hasLength(1));
    expect(messages.single['type'], 'error');
    expect(
      messages.single['message'],
      contains('Trystero P2P rooms are not enabled in this build yet'),
    );

    await sub.cancel();
    await transport.close();
  });
}
