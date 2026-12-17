import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

/// One multiplexed action frame sent over a peer data channel.
class TrysteroActionFrame {
  final String action;
  final Object? payload;

  const TrysteroActionFrame(this.action, this.payload);
}

class TrysteroActionCodec {
  const TrysteroActionCodec._();

  static Uint8List encode(String action, Object? payload) {
    final name = action.trim();
    if (name.isEmpty) {
      throw ArgumentError.value(
        action,
        'action',
        'Action name cannot be empty.',
      );
    }
    return Uint8List.fromList(
      utf8.encode(jsonEncode({'a': name, 'd': payload})),
    );
  }

  static TrysteroActionFrame? decode(List<int> bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map || !decoded.containsKey('d')) return null;
      final action = decoded['a'];
      if (action is! String || action.isEmpty) return null;
      return TrysteroActionFrame(action, decoded['d']);
    } catch (_) {
      return null;
    }
  }
}

typedef TrysteroActionHandler = void Function(
  Object? payload,
  String fromPeerId,
);

typedef TrysteroActionSender = void Function(
  String action,
  Object? payload,
  String? toPeerId,
);

/// Trystero-style `makeAction` multiplexer.
///
/// Multiple actions share one data channel; a frame is a small JSON envelope
/// `{"a":"action","d":payload}`. The router only handles dispatch, so it can
/// be unit tested without WebRTC.
class TrysteroActionRouter {
  final TrysteroActionSender _sender;
  final Map<String, List<TrysteroActionHandler>> _handlers = {};

  TrysteroActionRouter(this._sender);

  /// Registers [handler] for [action] and returns an unsubscribe callback.
  void Function() register(String action, TrysteroActionHandler handler) {
    final name = action.trim();
    if (name.isEmpty) {
      throw ArgumentError.value(
        action,
        'action',
        'Action name cannot be empty.',
      );
    }
    final handlers = _handlers.putIfAbsent(name, () => []);
    handlers.add(handler);
    return () {
      handlers.remove(handler);
      if (handlers.isEmpty) _handlers.remove(name);
    };
  }

  /// Sends to one peer when [toPeerId] is set, otherwise broadcasts.
  void send(String action, Object? payload, {String? toPeerId}) {
    final name = action.trim();
    if (name.isEmpty) {
      throw ArgumentError.value(
        action,
        'action',
        'Action name cannot be empty.',
      );
    }
    _sender(name, payload, toPeerId);
  }

  /// Dispatches one incoming frame. Returns false for malformed or unknown
  /// actions instead of throwing into the data-channel listener.
  bool handleFrame(String fromPeerId, List<int> bytes) {
    final frame = TrysteroActionCodec.decode(bytes);
    if (frame == null) return false;
    final handlers = _handlers[frame.action];
    if (handlers == null || handlers.isEmpty) return false;
    for (final handler in List<TrysteroActionHandler>.of(handlers)) {
      handler(frame.payload, fromPeerId);
    }
    return true;
  }
}

enum TrysteroPeerEventType { joined, left }

class TrysteroPeerEvent {
  final TrysteroPeerEventType type;
  final String peerId;

  const TrysteroPeerEvent(this.type, this.peerId);
}

/// Tracks peer join/leave lifecycle independently from transport details.
class TrysteroPeerRegistry {
  final Map<String, DateTime> _peers = {};
  final StreamController<TrysteroPeerEvent> _events =
      StreamController<TrysteroPeerEvent>.broadcast();

  Stream<TrysteroPeerEvent> get events => _events.stream;

  Set<String> get peerIds => Set<String>.unmodifiable(_peers.keys);

  int get length => _peers.length;

  bool contains(String peerId) => _peers.containsKey(peerId);

  bool addPeer(String peerId) {
    if (peerId.isEmpty || _peers.containsKey(peerId)) return false;
    _peers[peerId] = DateTime.now();
    if (!_events.isClosed) {
      _events.add(TrysteroPeerEvent(TrysteroPeerEventType.joined, peerId));
    }
    return true;
  }

  bool removePeer(String peerId) {
    if (_peers.remove(peerId) == null) return false;
    if (!_events.isClosed) {
      _events.add(TrysteroPeerEvent(TrysteroPeerEventType.left, peerId));
    }
    return true;
  }

  Future<void> dispose() async {
    _peers.clear();
    if (!_events.isClosed) await _events.close();
  }
}
