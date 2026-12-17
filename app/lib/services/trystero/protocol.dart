import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Wire constants and tracker helpers matching Trystero v1's torrent strategy.
///
/// Trystero is JavaScript-only, so the Flutter client mirrors the small part
/// of its protocol needed for room signaling. Keep [appId] stable: changing it
/// changes every room's topic hash and splits the network.
class TrysteroProtocol {
  const TrysteroProtocol._();

  static const String libName = 'Trystero';
  static const String appId = 'com.streamsync.app';

  /// Default relay list from `@trystero-p2p/torrent` v1.
  static const List<String> defaultTrackers = [
    'wss://open.ftorrent.com',
    'wss://tracker.webtorrent.dev',
    'wss://tracker.openwebtorrent.com',
    'wss://tracker.btorrent.xyz',
    'wss://tracker.files.fm:7073/announce',
  ];

  static String topicPath(List<String> parts) => jsonEncode(parts);

  static String hashTopic(String input) {
    final digest = sha256.convert(utf8.encode(input)).bytes;
    return base64Url.encode(digest).replaceAll('=', '');
  }

  /// `["Trystero","com.streamsync.app","<ROOM>"]`
  static String roomTopicPath(String roomCode) =>
      topicPath([libName, appId, roomCode.trim().toUpperCase()]);

  /// The tracker `info_hash` for a room.
  static String rootTopic(String roomCode) =>
      hashTopic(roomTopicPath(roomCode));

  /// Per-peer topic derived from the room topic path and peer ID.
  static String selfTopic(String roomCode, String peerId) =>
      hashTopic(topicPath([roomTopicPath(roomCode), peerId]));

  static Uri? parseTrackerUri(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return null;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'ws' && scheme != 'wss') return null;
    if (uri.host.isEmpty) return null;
    return uri.replace(scheme: scheme, host: uri.host.toLowerCase());
  }

  /// Validates, normalizes and de-duplicates relay URLs, falling back to the
  /// Trystero defaults when no usable override is supplied.
  static List<Uri> resolveTrackers({Iterable<String>? overrides}) {
    final source = overrides == null || overrides.isEmpty
        ? defaultTrackers
        : overrides;
    final seen = <String>{};
    final resolved = <Uri>[];
    for (final raw in source) {
      final uri = parseTrackerUri(raw);
      if (uri == null) continue;
      if (seen.add(uri.toString())) resolved.add(uri);
    }
    if (resolved.isEmpty && source != defaultTrackers) {
      return resolveTrackers();
    }
    return resolved;
  }
}

/// Outgoing tracker announce (`offers` may be empty for a passive announce).
class TrysteroTrackerAnnounce {
  final String infoHash;
  final String peerId;
  final int numwant;
  final List<TrysteroTrackerOffer> offers;

  const TrysteroTrackerAnnounce({
    required this.infoHash,
    required this.peerId,
    this.numwant = 5,
    this.offers = const [],
  });

  Map<String, dynamic> toJson() => {
    'action': 'announce',
    'info_hash': infoHash,
    'peer_id': peerId,
    'numwant': numwant,
    'offers': offers.map((offer) => offer.toJson()).toList(),
  };
}

class TrysteroTrackerOffer {
  final String offerId;
  final String sdp;

  const TrysteroTrackerOffer({required this.offerId, required this.sdp});

  Map<String, dynamic> toJson() => {
    'offer_id': offerId,
    'offer': {'type': 'offer', 'sdp': sdp},
  };
}

class TrysteroTrackerAnswer {
  final String infoHash;
  final String peerId;
  final String offerId;
  final String toPeerId;
  final String sdp;

  const TrysteroTrackerAnswer({
    required this.infoHash,
    required this.peerId,
    required this.offerId,
    required this.toPeerId,
    required this.sdp,
  });

  Map<String, dynamic> toJson() => {
    'action': 'announce',
    'info_hash': infoHash,
    'peer_id': peerId,
    'offer_id': offerId,
    'to_peer_id': toPeerId,
    'answer': {'type': 'answer', 'sdp': sdp},
  };
}

/// A tracker response/relay message. Trystero v1 trackers send JSON.
class TrysteroTrackerIncoming {
  final String infoHash;
  final String? peerId;
  final String? offerId;
  final String? toPeerId;
  final String? offerSdp;
  final String? answerSdp;
  final int? interval;
  final String? failureReason;
  final String? warningMessage;

  const TrysteroTrackerIncoming({
    required this.infoHash,
    this.peerId,
    this.offerId,
    this.toPeerId,
    this.offerSdp,
    this.answerSdp,
    this.interval,
    this.failureReason,
    this.warningMessage,
  });

  bool get isOffer => offerSdp != null && offerId != null && peerId != null;

  bool get isAnswer => answerSdp != null && offerId != null && peerId != null;

  factory TrysteroTrackerIncoming.fromJson(Map<String, dynamic> json) {
    String? stringOf(Object? value) => value is String ? value : null;
    String? sdpOf(Object? value) =>
        value is Map ? stringOf(value['sdp']) : null;
    final rawInterval = json['interval'];
    return TrysteroTrackerIncoming(
      infoHash: stringOf(json['info_hash']) ?? '',
      peerId: stringOf(json['peer_id']),
      offerId: stringOf(json['offer_id']),
      toPeerId: stringOf(json['to_peer_id']),
      offerSdp: sdpOf(json['offer']),
      answerSdp: sdpOf(json['answer']),
      interval: rawInterval is num ? rawInterval.toInt() : null,
      failureReason: stringOf(json['failure reason']),
      warningMessage: stringOf(json['warning message']),
    );
  }
}
