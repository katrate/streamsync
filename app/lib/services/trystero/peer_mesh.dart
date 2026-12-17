import 'dart:async';
import 'dart:typed_data';

import 'action_router.dart';
import 'protocol.dart';
import 'signaling.dart';

/// A single WebRTC data channel to one peer.
abstract class TrysteroDataChannel {
  String get peerId;
  Stream<Uint8List> get incoming;
  void send(Uint8List data);
  Future<void> close();
}

/// Creates WebRTC data channels from tracker offers/answers.
///
/// The concrete adapter (for example `flutter_webrtc`) is the next migration
/// step. Keeping this boundary explicit lets signaling, action routing and
/// peer lifecycle be tested without native WebRTC plugins.
abstract class TrysteroPeerLinkFactory {
  Future<TrysteroDataChannel> acceptOffer({
    required String peerId,
    required String offerId,
    required String sdp,
    required void Function(String offerId, String toPeerId, String sdp)
    sendAnswer,
    required Stream<TrysteroTrackerIncoming> signals,
  });

  Future<void> close();
}

class UnsupportedTrysteroPeerLinkFactory implements TrysteroPeerLinkFactory {
  const UnsupportedTrysteroPeerLinkFactory();

  @override
  Future<TrysteroDataChannel> acceptOffer({
    required String peerId,
    required String offerId,
    required String sdp,
    required void Function(String offerId, String toPeerId, String sdp)
    sendAnswer,
    required Stream<TrysteroTrackerIncoming> signals,
  }) {
    throw UnsupportedError(
      'No WebRTC data-channel adapter is wired yet. '
      'See docs/trystero-migration.md.',
    );
  }

  @override
  Future<void> close() async {}
}

/// Peer mesh scaffold: tracker signaling + data channels + action routing.
class TrysteroPeerMesh {
  final TrysteroTrackerSignaler signaler;
  final TrysteroPeerLinkFactory linkFactory;
  final TrysteroPeerRegistry peers = TrysteroPeerRegistry();
  final Map<String, TrysteroDataChannel> _channels = {};
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  late final TrysteroActionRouter actions = TrysteroActionRouter(_sendAction);

  bool _closed = false;

  TrysteroPeerMesh({
    required this.signaler,
    TrysteroPeerLinkFactory? linkFactory,
  }) : linkFactory = linkFactory ?? const UnsupportedTrysteroPeerLinkFactory();

  Set<String> get peerIds => peers.peerIds;

  Future<void> start() async {
    if (_closed) return;
    _subscriptions.add(signaler.incoming.listen(_onSignal));
    await signaler.start();
  }

  void _onSignal(TrysteroTrackerIncoming signal) {
    if (_closed || !signal.isOffer) return;
    // Scaffold: offer handling delegates to the injected WebRTC adapter.
    // Answer/ICE completion and initiator-side offer generation follow once
    // the adapter lands (docs/trystero-migration.md, phase 2).
    unawaited(_acceptOffer(signal));
  }

  Future<void> _acceptOffer(TrysteroTrackerIncoming signal) async {
    try {
      final channel = await linkFactory.acceptOffer(
        peerId: signal.peerId!,
        offerId: signal.offerId!,
        sdp: signal.offerSdp!,
        sendAnswer: (offerId, toPeerId, sdp) {
          signaler.sendAnswer(offerId: offerId, toPeerId: toPeerId, sdp: sdp);
        },
        signals: signaler.incoming,
      );
      _attachChannel(channel);
    } on UnsupportedError {
      // Expected while the transport is a scaffold.
    }
  }

  void _attachChannel(TrysteroDataChannel channel) {
    if (_closed || _channels.containsKey(channel.peerId)) {
      unawaited(channel.close());
      return;
    }
    _channels[channel.peerId] = channel;
    peers.addPeer(channel.peerId);
    _subscriptions.add(
      channel.incoming.listen(
        (bytes) => actions.handleFrame(channel.peerId, bytes),
        onDone: () => _dropChannel(channel.peerId),
        onError: (_) => _dropChannel(channel.peerId),
        cancelOnError: true,
      ),
    );
  }

  void _dropChannel(String peerId) {
    final channel = _channels.remove(peerId);
    if (channel == null) return;
    peers.removePeer(peerId);
    unawaited(channel.close());
  }

  void _sendAction(String action, Object? payload, String? toPeerId) {
    final frame = TrysteroActionCodec.encode(action, payload);
    if (toPeerId != null) {
      _channels[toPeerId]?.send(frame);
      return;
    }
    for (final channel in _channels.values) {
      channel.send(frame);
    }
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
    for (final channel in _channels.values) {
      try {
        await channel.close();
      } catch (_) {}
    }
    _channels.clear();
    await linkFactory.close();
    await signaler.close();
    await peers.dispose();
  }
}
