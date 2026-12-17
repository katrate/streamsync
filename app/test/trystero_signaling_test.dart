import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:streamsync_app/services/trystero/protocol.dart';
import 'package:streamsync_app/services/trystero/signaling.dart';

class _FakeTrysteroSocket implements TrysteroSocket {
  final StreamController<String> _messages =
      StreamController<String>.broadcast();
  final StreamController<void> _closed = StreamController<void>.broadcast();
  final List<String> sent = [];
  bool wasClosed = false;

  @override
  Stream<String> get messages => _messages.stream;

  @override
  Stream<void> get closed => _closed.stream;

  void emit(String raw) => _messages.add(raw);

  @override
  void send(String data) => sent.add(data);

  @override
  Future<void> close() async {
    wasClosed = true;
    if (!_messages.isClosed) await _messages.close();
    if (!_closed.isClosed) await _closed.close();
  }
}

void main() {
  group('TrysteroTrackerSignaler', () {
    test('announces the room info_hash and filters incoming signals', () async {
      final socket = _FakeTrysteroSocket();
      final signaler = TrysteroTrackerSignaler(
        roomCode: 'ABC123',
        peerId: 'peer1',
        trackers: [Uri.parse('wss://tracker.example.com/announce')],
        socketFactory: (uri) async => socket,
      );

      await signaler.start();

      expect(socket.sent, hasLength(1));
      final announce = jsonDecode(socket.sent.single) as Map<String, dynamic>;
      expect(announce['action'], 'announce');
      expect(
        announce['info_hash'],
        'rb3ZdXPrEMSxOfxBPfMoVlM3o_83wPmkvtyoURDaYXI',
      );
      expect(announce['peer_id'], 'peer1');
      expect(announce['offers'], isEmpty);

      final received = <TrysteroTrackerIncoming>[];
      final sub = signaler.incoming.listen(received.add);

      socket.emit(
        jsonEncode({
          'info_hash': signaler.infoHash,
          'peer_id': 'peer2',
          'offer_id': 'offer1',
          'offer': {'type': 'offer', 'sdp': 'v=0 offer'},
        }),
      );
      socket.emit(
        jsonEncode({
          'info_hash': 'some-other-room',
          'peer_id': 'peer3',
          'offer_id': 'offer2',
          'offer': {'type': 'offer', 'sdp': 'v=0 other'},
        }),
      );
      socket.emit('not json');
      await Future<void>.delayed(Duration.zero);

      expect(received, hasLength(1));
      expect(received.single.isOffer, isTrue);
      expect(received.single.peerId, 'peer2');
      expect(received.single.offerSdp, 'v=0 offer');

      signaler.sendAnswer(
        offerId: 'offer1',
        toPeerId: 'peer2',
        sdp: 'v=0 answer',
      );
      final answer = jsonDecode(socket.sent.last) as Map<String, dynamic>;
      expect(answer['action'], 'announce');
      expect(answer['info_hash'], signaler.infoHash);
      expect(answer['peer_id'], 'peer1');
      expect(answer['offer_id'], 'offer1');
      expect(answer['to_peer_id'], 'peer2');
      expect(answer['answer'], {'type': 'answer', 'sdp': 'v=0 answer'});

      await sub.cancel();
      await signaler.close();
      expect(socket.wasClosed, isTrue);
    });

    test(
      'skips unreachable trackers and still announces on the rest',
      () async {
        final healthy = _FakeTrysteroSocket();
        final signaler = TrysteroTrackerSignaler(
          roomCode: 'ABC123',
          peerId: 'peer1',
          trackers: [
            Uri.parse('wss://down.example.com'),
            Uri.parse('wss://up.example.com'),
          ],
          socketFactory: (uri) async {
            if (uri.host == 'down.example.com') {
              throw StateError('offline');
            }
            return healthy;
          },
        );

        await signaler.start();

        expect(healthy.sent, hasLength(1));
        final announce =
            jsonDecode(healthy.sent.single) as Map<String, dynamic>;
        expect(announce['info_hash'], TrysteroProtocol.rootTopic('ABC123'));

        await signaler.close();
        expect(healthy.wasClosed, isTrue);
      },
    );
  });
}
