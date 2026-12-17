import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

import 'protocol.dart';

/// Minimal WebSocket surface so tracker signaling can be tested without I/O.
abstract class TrysteroSocket {
  Stream<String> get messages;
  Stream<void> get closed;
  void send(String data);
  Future<void> close();
}

typedef TrysteroSocketFactory = Future<TrysteroSocket> Function(Uri uri);

class WebSocketTrysteroSocket implements TrysteroSocket {
  final WebSocketChannel _channel;
  final StreamController<String> _messages =
      StreamController<String>.broadcast();
  final StreamController<void> _closed = StreamController<void>.broadcast();
  StreamSubscription<dynamic>? _subscription;
  bool _closedEmitted = false;

  WebSocketTrysteroSocket._(this._channel) {
    _subscription = _channel.stream.listen(
      (raw) {
        if (raw is String) _messages.add(raw);
      },
      onDone: _emitClosed,
      onError: (_) => _emitClosed(),
      cancelOnError: true,
    );
  }

  static Future<TrysteroSocket> connect(Uri uri) async {
    final channel = WebSocketChannel.connect(uri);
    try {
      await channel.ready.timeout(const Duration(seconds: 8));
    } catch (_) {
      try {
        await channel.sink.close();
      } catch (_) {}
      rethrow;
    }
    return WebSocketTrysteroSocket._(channel);
  }

  @override
  Stream<String> get messages => _messages.stream;

  @override
  Stream<void> get closed => _closed.stream;

  void _emitClosed() {
    if (_closedEmitted) return;
    _closedEmitted = true;
    if (!_closed.isClosed) _closed.add(null);
  }

  @override
  void send(String data) {
    try {
      _channel.sink.add(data);
    } catch (_) {}
  }

  @override
  Future<void> close() async {
    try {
      await _subscription?.cancel();
    } catch (_) {}
    _subscription = null;
    try {
      await _channel.sink.close();
    } catch (_) {}
    if (!_messages.isClosed) await _messages.close();
    if (!_closed.isClosed) await _closed.close();
  }
}

/// Joins a room topic on Trystero-compatible WebSocket trackers.
///
/// This is the signaling half of the P2P scaffold: it computes the room's
/// `info_hash`, announces to the configured trackers, and forwards offer and
/// answer signals. WebRTC data-channel negotiation is handled by the peer mesh.
class TrysteroTrackerSignaler {
  final String roomCode;
  final String peerId;
  final List<Uri> trackers;
  final TrysteroSocketFactory _socketFactory;

  final StreamController<TrysteroTrackerIncoming> _incoming =
      StreamController<TrysteroTrackerIncoming>.broadcast();
  final Map<Uri, TrysteroSocket> _sockets = {};
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  late final String infoHash = TrysteroProtocol.rootTopic(roomCode);
  bool _started = false;
  bool _closed = false;

  TrysteroTrackerSignaler({
    required this.roomCode,
    required this.peerId,
    Iterable<Uri>? trackers,
    TrysteroSocketFactory? socketFactory,
  }) : trackers = List<Uri>.unmodifiable(
         trackers ?? TrysteroProtocol.resolveTrackers(),
       ),
       _socketFactory = socketFactory ?? WebSocketTrysteroSocket.connect;

  Stream<TrysteroTrackerIncoming> get incoming => _incoming.stream;

  Future<void> start() async {
    if (_started || _closed) return;
    _started = true;
    for (final tracker in trackers) {
      try {
        final socket = await _socketFactory(tracker);
        if (_closed) {
          await socket.close();
          return;
        }
        _sockets[tracker] = socket;
        _subscriptions.add(
          socket.messages.listen((raw) => _handleRaw(raw), onError: (_) {}),
        );
        _subscriptions.add(
          socket.closed.listen((_) => _sockets.remove(tracker)),
        );
      } catch (_) {
        // One unreachable tracker must not block the remaining relays.
      }
    }
    if (_sockets.isNotEmpty) announce();
  }

  void _handleRaw(String raw) {
    if (_closed) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final message = TrysteroTrackerIncoming.fromJson(
        Map<String, dynamic>.from(decoded),
      );
      if (message.infoHash.isNotEmpty && message.infoHash != infoHash) return;
      if (message.infoHash.isEmpty && message.failureReason == null) return;
      _incoming.add(message);
    } catch (_) {
      // Ignore malformed tracker frames.
    }
  }

  void _broadcast(String payload) {
    for (final socket in _sockets.values) {
      socket.send(payload);
    }
  }

  void announce({
    List<TrysteroTrackerOffer> offers = const [],
    int numwant = 5,
  }) {
    if (_closed) return;
    _broadcast(
      jsonEncode(
        TrysteroTrackerAnnounce(
          infoHash: infoHash,
          peerId: peerId,
          numwant: numwant,
          offers: offers,
        ).toJson(),
      ),
    );
  }

  void sendAnswer({
    required String offerId,
    required String toPeerId,
    required String sdp,
  }) {
    if (_closed) return;
    _broadcast(
      jsonEncode(
        TrysteroTrackerAnswer(
          infoHash: infoHash,
          peerId: peerId,
          offerId: offerId,
          toPeerId: toPeerId,
          sdp: sdp,
        ).toJson(),
      ),
    );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final subscription in _subscriptions) {
      try {
        await subscription.cancel();
      } catch (_) {}
    }
    _subscriptions.clear();
    for (final socket in _sockets.values) {
      try {
        await socket.close();
      } catch (_) {}
    }
    _sockets.clear();
    if (!_incoming.isClosed) await _incoming.close();
  }
}
