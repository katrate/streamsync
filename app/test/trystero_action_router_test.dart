import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:streamsync_app/services/trystero/action_router.dart';

void main() {
  group('TrysteroActionCodec', () {
    test('round-trips action and payload', () {
      final bytes = TrysteroActionCodec.encode('room_action', {
        'type': 'play',
        'position': 12.5,
      });
      final frame = TrysteroActionCodec.decode(bytes);
      expect(frame, isNotNull);
      expect(frame!.action, 'room_action');
      expect(frame.payload, {'type': 'play', 'position': 12.5});
    });

    test('supports null payloads and rejects malformed frames', () {
      final frame = TrysteroActionCodec.decode(
        TrysteroActionCodec.encode('ping', null),
      );
      expect(frame?.action, 'ping');
      expect(frame?.payload, isNull);

      expect(TrysteroActionCodec.decode(utf8.encode('not json')), isNull);
      expect(TrysteroActionCodec.decode(utf8.encode('[]')), isNull);
      expect(TrysteroActionCodec.decode(utf8.encode('{}')), isNull);
      expect(TrysteroActionCodec.decode(utf8.encode('{"a":"x"}')), isNull);
      expect(TrysteroActionCodec.decode(utf8.encode('{"a":"","d":1}')), isNull);
      expect(TrysteroActionCodec.decode(utf8.encode('{"a":5,"d":1}')), isNull);
      expect(
        TrysteroActionCodec.decode(Uint8List.fromList([0xff, 0xfe])),
        isNull,
      );
    });

    test('rejects empty action names', () {
      expect(() => TrysteroActionCodec.encode('  ', null), throwsArgumentError);
    });
  });

  group('TrysteroActionRouter', () {
    test('send routes through the mesh sender, with optional peer target', () {
      final sent = <(String, Object?, String?)>[];
      final router = TrysteroActionRouter(
        (action, payload, toPeerId) => sent.add((action, payload, toPeerId)),
      );

      router.send(' room_state ', {'x': 1});
      router.send('ping', null, toPeerId: 'peer2');

      expect(sent, hasLength(2));
      expect(sent[0].$1, 'room_state');
      expect(sent[0].$2, {'x': 1});
      expect(sent[0].$3, isNull);
      expect(sent[1].$1, 'ping');
      expect(sent[1].$2, isNull);
      expect(sent[1].$3, 'peer2');
      expect(() => router.send('   ', null), throwsArgumentError);
    });

    test('dispatches frames to every handler with the sending peer', () {
      final received = <(Object?, String)>[];
      final router = TrysteroActionRouter((_, _, _) {});
      final unsubscribe = router.register(
        'chat',
        (payload, from) => received.add((payload, from)),
      );
      router.register(
        'chat',
        (payload, from) => received.add(('second', from)),
      );

      final handled = router.handleFrame(
        'peer1',
        TrysteroActionCodec.encode('chat', {'text': 'hi'}),
      );

      expect(handled, isTrue);
      expect(received, hasLength(2));
      expect(received[0].$1, {'text': 'hi'});
      expect(received[0].$2, 'peer1');
      expect(received[1].$1, 'second');
      expect(received[1].$2, 'peer1');

      unsubscribe();
      received.clear();
      expect(
        router.handleFrame('peer1', TrysteroActionCodec.encode('chat', null)),
        isTrue,
      );
      expect(received, [('second', 'peer1')]);
    });

    test('ignores unknown or malformed frames without throwing', () {
      final router = TrysteroActionRouter((_, _, _) {});
      expect(
        router.handleFrame('peer1', TrysteroActionCodec.encode('unknown', 1)),
        isFalse,
      );
      expect(router.handleFrame('peer1', utf8.encode('garbage')), isFalse);
    });

    test('a handler may unregister itself while handling a frame', () {
      final router = TrysteroActionRouter((_, _, _) {});
      var calls = 0;
      late void Function() unsubscribe;
      unsubscribe = router.register('once', (_, _) {
        calls++;
        unsubscribe();
      });

      expect(
        router.handleFrame('peer1', TrysteroActionCodec.encode('once', null)),
        isTrue,
      );
      expect(calls, 1);
      expect(
        router.handleFrame('peer1', TrysteroActionCodec.encode('once', null)),
        isFalse,
      );
    });
  });

  group('TrysteroPeerRegistry', () {
    test('tracks join and leave lifecycle events', () async {
      final registry = TrysteroPeerRegistry();
      final events = <TrysteroPeerEvent>[];
      final sub = registry.events.listen(events.add);

      expect(registry.addPeer('peer1'), isTrue);
      expect(registry.addPeer('peer1'), isFalse);
      expect(registry.addPeer(''), isFalse);
      expect(registry.contains('peer1'), isTrue);
      expect(registry.length, 1);
      expect(registry.peerIds, {'peer1'});

      expect(registry.removePeer('peer1'), isTrue);
      expect(registry.removePeer('peer1'), isFalse);
      expect(registry.length, 0);

      await Future<void>.delayed(Duration.zero);
      expect(events.map((event) => (event.type, event.peerId)), [
        (TrysteroPeerEventType.joined, 'peer1'),
        (TrysteroPeerEventType.left, 'peer1'),
      ]);

      await sub.cancel();
      await registry.dispose();
    });
  });
}
