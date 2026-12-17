import 'dart:async';

import 'invite_link.dart';

/// One source of invite URIs (app_links, the Android activity channel, ...).
class InviteLinkSource {
  const InviteLinkSource({required this.links, required this.initialLink});

  final Stream<Uri> links;
  final Future<Uri?> Function() initialLink;
}

/// Collects invite links from the first moments of the process and holds them
/// until the [RoomController] is ready.
///
/// A cold start can hand the link to the native side before Dart has finished
/// starting audio_service and the controller. Listening only after that work
/// risks losing the link entirely, so [start] subscribes immediately and
/// [bind] replays whatever arrived in the meantime.
class InviteLinkInbox {
  InviteLinkInbox(
    this._sources, {
    this.dedupeWindow = const Duration(seconds: 4),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final List<InviteLinkSource> _sources;
  final Duration dedupeWindow;
  final DateTime Function() _clock;

  final List<String> _pending = [];
  final List<StreamSubscription<Uri>> _subscriptions = [];
  Future<void> Function(String code)? _onCode;
  Future<void> _chain = Future<void>.value();
  String? _lastCode;
  DateTime? _lastAt;
  bool _started = false;

  void start() {
    if (_started) return;
    _started = true;
    for (final source in _sources) {
      _subscriptions.add(source.links.listen(_receive, onError: (_) {}));
      source.initialLink().then((uri) {
        if (uri != null) _receive(uri);
      }, onError: (_) {});
    }
  }

  /// Starts delivering links. Anything received before this call is replayed
  /// in arrival order.
  void bind(Future<void> Function(String code) onCode) {
    _onCode = onCode;
    final queued = List<String>.of(_pending);
    _pending.clear();
    for (final code in queued) {
      _enqueue(code);
    }
  }

  void _receive(Uri uri) {
    final code = InviteLink.codeFromUri(uri);
    if (code == null) return;
    if (_onCode == null) {
      if (!_pending.contains(code)) _pending.add(code);
      return;
    }
    _enqueue(code);
  }

  void _enqueue(String code) {
    final handler = _onCode;
    if (handler == null) return;

    final now = _clock();
    final lastAt = _lastAt;
    if (code == _lastCode &&
        lastAt != null &&
        now.difference(lastAt) < dedupeWindow) {
      return;
    }
    _lastCode = code;
    _lastAt = now;

    // app_links can report the same cold-start link on both its stream and its
    // initial-link future. Keep one join at a time so leave/join cannot race.
    _chain = _chain.then((_) => handler(code)).catchError((Object _) {});
  }

  Future<void> dispose() async {
    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    _subscriptions.clear();
    _onCode = null;
  }
}
