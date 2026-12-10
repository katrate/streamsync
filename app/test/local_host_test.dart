import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:streamsync_app/services/host_server.dart';
import 'package:streamsync_app/services/room_code_codec.dart';
import 'package:streamsync_app/services/youtube_service.dart';

void main() {
  test('local host accepts a guest and recreates with a new code', () async {
    final host = HostServer();
    final firstCode = await host.start(
      hostClientId: 's_host_0000000000000000',
      youtubeService: YouTubeService(),
    );

    final endpoint = RoomCodeCodec.decode(firstCode);
    expect(endpoint, isNotNull);
    expect(endpoint!.port, host.port);
    expect(firstCode.length, greaterThan(6));

    final socket = await WebSocket.connect('ws://127.0.0.1:${host.port}/ws');
    final messages = StreamController<Map<String, dynamic>>();
    final subscription = socket.listen((raw) {
      try {
        messages.add(Map<String, dynamic>.from(jsonDecode(raw as String) as Map));
      } catch (_) {}
    });

    socket.add(jsonEncode({
      'type': 'join_room',
      'clientId': 's_guest_000000000000000',
      'name': 'Guest',
    }));

    final state = await messages.stream
        .firstWhere((m) => m['type'] == 'room_state' || m['type'] == 'joined')
        .timeout(const Duration(seconds: 5));
    expect(state['state']['code'], firstCode);

    await socket.close();
    await subscription.cancel();
    await messages.close();
    await host.stop();
    expect(host.roomCode, isNull);
    expect(host.isRunning, isFalse);

    final secondCode = await host.start(
      hostClientId: 's_host_0000000000000000',
      youtubeService: YouTubeService(),
    );
    expect(secondCode, isNot(firstCode));
    await host.stop();
  });
}
