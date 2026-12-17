import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'room_transport.dart';

/// The existing Render WebSocket room connection, behind [RoomTransport].
class WebSocketRoomTransport implements RoomTransport {
  final RoomTransportRequest request;

  final StreamController<Map<String, dynamic>> _messages =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<void> _closed = StreamController<void>.broadcast();

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  bool _closedEmitted = false;
  bool _disposed = false;

  WebSocketRoomTransport(this.request);

  @override
  Stream<Map<String, dynamic>> get messages => _messages.stream;

  @override
  Stream<void> get closed => _closed.stream;

  @override
  Future<void> connect() async {
    final endpoint = request.endpoint;
    if (endpoint == null) {
      throw StateError('WebSocket room transport needs a host endpoint.');
    }

    final useWss =
        endpoint.port == 443 || (kIsWeb && Uri.base.scheme == 'https');
    final scheme = useWss ? 'wss' : 'ws';
    final portPart = (endpoint.port == 443 || endpoint.port == 80)
        ? ''
        : ':${endpoint.port}';
    final uri = Uri.parse('$scheme://${endpoint.ip}$portPart/ws');

    final channel = WebSocketChannel.connect(uri);
    _channel = channel;
    _subscription = channel.stream.listen(
      _onData,
      onDone: _emitClosed,
      onError: (_) => _emitClosed(),
      cancelOnError: true,
    );
  }

  void _onData(dynamic raw) {
    if (raw is! String) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        _messages.add(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      // Ignore malformed frames, matching the old socket listener.
    }
  }

  void _emitClosed() {
    if (_closedEmitted || _disposed) return;
    _closedEmitted = true;
    if (!_closed.isClosed) _closed.add(null);
  }

  @override
  void send(Map<String, dynamic> message) {
    try {
      _channel?.sink.add(jsonEncode(message));
    } catch (_) {}
  }

  @override
  void sendBinary(List<int> bytes) {
    try {
      _channel?.sink.add(bytes);
    } catch (_) {}
  }

  @override
  Future<void> close() async {
    final subscription = _subscription;
    final channel = _channel;
    _subscription = null;
    _channel = null;
    try {
      await subscription?.cancel();
    } catch (_) {}
    try {
      await channel?.sink.close();
    } catch (_) {}
    if (_disposed) return;
    _disposed = true;
    if (!_messages.isClosed) await _messages.close();
    if (!_closed.isClosed) await _closed.close();
  }
}
