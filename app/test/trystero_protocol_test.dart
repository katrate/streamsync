import 'package:flutter_test/flutter_test.dart';
import 'package:streamsync_app/services/trystero/protocol.dart';

void main() {
  group('TrysteroProtocol topics', () {
    test('root topic matches Trystero hashTopic for a room', () {
      expect(
        TrysteroProtocol.rootTopic('ABC123'),
        'rb3ZdXPrEMSxOfxBPfMoVlM3o_83wPmkvtyoURDaYXI',
      );
      expect(
        TrysteroProtocol.rootTopic('abc123'),
        'rb3ZdXPrEMSxOfxBPfMoVlM3o_83wPmkvtyoURDaYXI',
      );
      expect(
        TrysteroProtocol.rootTopic('1HGE14A'),
        'Y8ItHHq_JloibLVWrcMfMBgfVicW56vShhdKsIq4sJ4',
      );
    });

    test('self topic derives from the room topic path and peer id', () {
      expect(
        TrysteroProtocol.selfTopic('ABC123', 'peer1'),
        'ma87x_gSUPZNiCJhChriYOpclui4aFx7Fv13Gb98txQ',
      );
    });

    test('topic path is the compact JSON array Trystero hashes', () {
      expect(
        TrysteroProtocol.roomTopicPath('ABC123'),
        '["Trystero","com.streamsync.app","ABC123"]',
      );
    });
  });

  group('Trystero tracker URLs', () {
    test('ships the five default Trystero v1 torrent relays', () {
      expect(TrysteroProtocol.defaultTrackers, hasLength(5));
      expect(TrysteroProtocol.defaultTrackers.first, 'wss://open.ftorrent.com');
      expect(
        TrysteroProtocol.resolveTrackers().map((uri) => uri.toString()),
        TrysteroProtocol.defaultTrackers,
      );
    });

    test('normalizes case and accepts ws and wss only', () {
      final uri = TrysteroProtocol.parseTrackerUri(
        ' WSS://Tracker.Example.COM/announce ',
      );
      expect(uri, isNotNull);
      expect(uri!.scheme, 'wss');
      expect(uri.host, 'tracker.example.com');
      expect(uri.path, '/announce');

      expect(
        TrysteroProtocol.parseTrackerUri('ws://localhost:9000'),
        isNotNull,
      );
      expect(TrysteroProtocol.parseTrackerUri('https://example.com'), isNull);
      expect(TrysteroProtocol.parseTrackerUri('http://example.com'), isNull);
      expect(TrysteroProtocol.parseTrackerUri('not a url'), isNull);
      expect(TrysteroProtocol.parseTrackerUri('wss:///announce'), isNull);
      expect(TrysteroProtocol.parseTrackerUri('   '), isNull);
    });

    test('de-duplicates overrides and falls back when none are usable', () {
      final resolved = TrysteroProtocol.resolveTrackers(
        overrides: [
          'wss://tracker.example.com',
          'WSS://TRACKER.EXAMPLE.COM',
          'https://ignored.example.com',
          'ws://second.example.com/announce',
        ],
      );
      expect(resolved.map((uri) => uri.toString()), [
        'wss://tracker.example.com',
        'ws://second.example.com/announce',
      ]);

      final fallback = TrysteroProtocol.resolveTrackers(
        overrides: ['https://ignored.example.com'],
      );
      expect(
        fallback.map((uri) => uri.toString()),
        TrysteroProtocol.defaultTrackers,
      );
    });
  });

  group('Trystero tracker messages', () {
    test('announce includes action, info_hash, peer_id and offers', () {
      final json = TrysteroTrackerAnnounce(
        infoHash: 'hash',
        peerId: 'peer1',
        offers: const [TrysteroTrackerOffer(offerId: 'offer1', sdp: 'v=0')],
      ).toJson();

      expect(json['action'], 'announce');
      expect(json['info_hash'], 'hash');
      expect(json['peer_id'], 'peer1');
      expect(json['numwant'], 5);
      expect(json['offers'], [
        {
          'offer_id': 'offer1',
          'offer': {'type': 'offer', 'sdp': 'v=0'},
        },
      ]);
    });

    test('answer targets the offering peer', () {
      final json = TrysteroTrackerAnswer(
        infoHash: 'hash',
        peerId: 'peer2',
        offerId: 'offer1',
        toPeerId: 'peer1',
        sdp: 'v=0 answer',
      ).toJson();

      expect(json['action'], 'announce');
      expect(json['offer_id'], 'offer1');
      expect(json['to_peer_id'], 'peer1');
      expect(json['answer'], {'type': 'answer', 'sdp': 'v=0 answer'});
    });

    test('parses incoming offers, answers and tracker failures', () {
      final offer = TrysteroTrackerIncoming.fromJson({
        'info_hash': 'hash',
        'peer_id': 'peer1',
        'offer_id': 'offer1',
        'offer': {'type': 'offer', 'sdp': 'v=0 offer'},
      });
      expect(offer.isOffer, isTrue);
      expect(offer.isAnswer, isFalse);
      expect(offer.offerSdp, 'v=0 offer');

      final answer = TrysteroTrackerIncoming.fromJson({
        'info_hash': 'hash',
        'peer_id': 'peer2',
        'offer_id': 'offer1',
        'to_peer_id': 'peer1',
        'answer': {'type': 'answer', 'sdp': 'v=0 answer'},
        'interval': 30,
      });
      expect(answer.isAnswer, isTrue);
      expect(answer.toPeerId, 'peer1');
      expect(answer.answerSdp, 'v=0 answer');
      expect(answer.interval, 30);

      final failure = TrysteroTrackerIncoming.fromJson({
        'failure reason': 'tracker full',
      });
      expect(failure.infoHash, isEmpty);
      expect(failure.failureReason, 'tracker full');
      expect(failure.isOffer, isFalse);
      expect(failure.isAnswer, isFalse);
    });
  });
}
