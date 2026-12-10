import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:network_info_plus/network_info_plus.dart';
import '../models/track.dart';
import 'local_ip_picker.dart';
import 'room_code_codec.dart';
import 'youtube_service.dart';

class _HostMember {
  final String clientId;
  String name;
  bool connected;
  WebSocket? socket;
  Timer? graceTimer;

  _HostMember({
    required this.clientId,
    required this.name,
    required this.connected,
    this.socket,
  });
}

/// One track's audio, downloaded from YouTube exactly once and then served
/// from memory to every client of the local room — so only the host device
/// ever talks to YouTube, and joiners start instantly.
class _StreamCache {
  _StreamCache(this.videoId);

  final String videoId;
  final List<Uint8List> parts = <Uint8List>[];
  int received = 0;
  int total = -1; // -1 until the upstream response headers arrive
  String contentType = 'audio/mp4';
  bool done = false;
  bool failed = false;
  HttpClient? client;

  final StreamController<void> _changed = StreamController<void>.broadcast();

  bool get terminal => done || failed;

  void notify() {
    if (!_changed.isClosed) _changed.add(null);
  }

  /// Resolves when new bytes arrive or the fill finishes/fails. Subscribes
  /// before re-checking the state so an event landing in between cannot be
  /// missed.
  Future<void> changed() async {
    if (terminal) return;
    final gate = Completer<void>();
    final sub = _changed.stream.listen((_) {
      if (!gate.isCompleted) gate.complete();
    });
    if (terminal) {
      await sub.cancel();
      return;
    }
    await gate.future;
    await sub.cancel();
  }

  /// Stops a fill that has been superseded by another track.
  void abort() {
    failed = true;
    notify();
    client?.close(force: true);
    client = null;
  }
}

/// Runs on the room creator's device (Android, iOS, Windows, macOS, Linux)
/// to coordinate room state, sync timestamps, and proxy search/audio for web clients.
class HostServer {
  static const Duration memberGraceDuration = Duration(minutes: 15);

  HttpServer? _server;
  String? _roomCode;
  String? _hostClientId;
  String? _localIp;
  int _port = RoomCodeCodec.defaultPort;
  YouTubeService? _youtubeService;
  String? _pin;
  bool _hostOnlyControls = false;
  String _loopMode = 'off';
  bool _autoplay = false;
  _StreamCache? _streamCache;

  TrackItem? _currentTrack;
  final List<TrackItem> _queue = [];
  bool _isPlaying = false;
  double _positionSec = 0.0;
  int _updatedAtMs = DateTime.now().millisecondsSinceEpoch;
  Timer? _autoAdvanceTimer;
  Timer? _prepareTimer;
  String? _preparingTrackId;
  Set<String>? _readyClients;

  final Map<String, _HostMember> _members = {};

  bool get isRunning => _server != null;
  String? get roomCode => _roomCode;
  String? get localIp => _localIp;
  int get port => _port;

  Future<String> _detectLocalIp() async {
    final candidates = <LocalAddressCandidate>[];
    try {
      final wifiIp = await NetworkInfo().getWifiIP();
      if (wifiIp != null && wifiIp.isNotEmpty) {
        candidates.add(LocalAddressCandidate('wi-fi', wifiIp));
      }
    } catch (_) {}

    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          candidates.add(LocalAddressCandidate(iface.name, addr.address));
        }
      }
    } catch (_) {}

    return pickLocalRoomAddress(candidates) ?? '127.0.0.1';
  }

  void _addCors(HttpResponse res) {
    res.headers.set('Access-Control-Allow-Origin', '*');
    res.headers.set('Access-Control-Allow-Methods', 'GET, OPTIONS');
    res.headers.set('Access-Control-Allow-Headers', 'Range, Content-Type');
  }

  Future<String> start({
    required String hostClientId,
    required YouTubeService youtubeService,
    String? pin,
  }) async {
    await stop();
    _hostClientId = hostClientId;
    _youtubeService = youtubeService;
    final cleanPin = (pin ?? '').trim();
    _pin = cleanPin.isEmpty ? null : cleanPin;
    _hostOnlyControls = false;
    _loopMode = 'off';
    _autoplay = false;
    _localIp = await _detectLocalIp();

    // A fresh port every time, so recreating a room produces a new code.
    // It also stops two app instances from sharing one port: with
    // `shared: true` the OS would hand incoming clients to either instance.
    _server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    _port = _server!.port;

    _roomCode = RoomCodeCodec.encode(_localIp!, port: _port);

    _server!.listen((HttpRequest req) async {
      _addCors(req.response);
      if (req.method == 'OPTIONS') {
        req.response.statusCode = HttpStatus.noContent;
        await req.response.close();
        return;
      }

      if (req.uri.path == '/ws' && WebSocketTransformer.isUpgradeRequest(req)) {
        final socket = await WebSocketTransformer.upgrade(req);
        _handleSocket(socket);
        return;
      }

      if (req.uri.path == '/health') {
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'ok': true, 'code': _roomCode}));
        await req.response.close();
        return;
      }

      if (req.uri.path == '/api/search') {
        final q = req.uri.queryParameters['q'] ?? '';
        try {
          final results = await (_youtubeService?.search(q) ?? Future.value(<TrackItem>[]));
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'results': results.map((e) => e.toJson()).toList()}));
        } catch (e) {
          req.response
            ..statusCode = HttpStatus.internalServerError
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'error': e.toString()}));
        }
        await req.response.close();
        return;
      }

      if (req.uri.path.startsWith('/api/stream/')) {
        final videoId = req.uri.path.substring('/api/stream/'.length);
        await _proxyStream(req, videoId);
        return;
      }

      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    });

    return _roomCode!;
  }

  Future<void> _proxyStream(HttpRequest req, String videoId) async {
    if (!RegExp(r'^[a-zA-Z0-9_-]{6,20}$').hasMatch(videoId) || _youtubeService == null) {
      req.response.statusCode = HttpStatus.badRequest;
      await req.response.close();
      return;
    }

    final rawRange = req.headers.value(HttpHeaders.rangeHeader);
    final range =
        (rawRange != null && RegExp(r'^bytes=\d*-\d*$').hasMatch(rawRange))
        ? rawRange
        : null;

    // Wait for the fill's upstream headers, which carry the total length we
    // need before we can answer a range request.
    final cache = _cacheFor(videoId);
    while (cache.total < 0 && !cache.terminal) {
      await cache.changed();
    }
    if (cache.failed || cache.total < 0) {
      // The one-shot download failed — fall back to proxying this request
      // straight through, exactly as before.
      await _liveProxy(req, videoId, range);
      return;
    }

    try {
      await _serveCached(cache, req, range);
    } catch (_) {
      // The client hung up mid-stream; there is nothing left to send.
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  _StreamCache _cacheFor(String videoId) {
    final existing = _streamCache;
    if (existing == null || existing.videoId != videoId) {
      existing?.abort();
      final fresh = _StreamCache(videoId);
      _streamCache = fresh;
      unawaited(_fillCache(fresh));
    }
    return _streamCache!;
  }

  /// Downloads the whole track once, appending into [cache] as it goes so
  /// clients can start serving before the download finishes.
  Future<void> _fillCache(_StreamCache cache) async {
    final client = HttpClient();
    cache.client = client;
    try {
      // The LAN proxy feeds every other device in the room, so it stays on
      // AAC even when the host is Windows (iOS cannot play WebM).
      final streamUrl =
          await _youtubeService!.resolveAudioUrl(cache.videoId, preferAac: true);
      final upstreamReq = await client.getUrl(Uri.parse(streamUrl));
      upstreamReq.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
      final upstreamRes = await upstreamReq.close();
      if (upstreamRes.statusCode != 200 && upstreamRes.statusCode != 206) {
        throw Exception('upstream HTTP ${upstreamRes.statusCode}');
      }
      cache.contentType =
          upstreamRes.headers.contentType?.toString() ?? 'audio/mp4';
      cache.total = _upstreamTotal(upstreamRes) ?? -1;
      cache.notify();

      await for (final chunk in upstreamRes) {
        if (cache.failed) return;
        final bytes = Uint8List.fromList(chunk);
        cache.parts.add(bytes);
        cache.received += bytes.length;
        cache.notify();
      }
      if (cache.failed) return;
      if (cache.total < 0) cache.total = cache.received;
      if (cache.received >= cache.total) {
        cache.done = true;
      } else {
        cache.failed = true; // stream ended early
      }
    } catch (_) {
      cache.failed = true;
    } finally {
      cache.notify();
      client.close(force: true);
      cache.client = null;
    }
  }

  int? _upstreamTotal(HttpClientResponse res) {
    final contentRange = res.headers.value(HttpHeaders.contentRangeHeader);
    if (contentRange != null && contentRange.contains('/')) {
      final total = int.tryParse(contentRange.split('/').last.trim());
      if (total != null && total > 0) return total;
    }
    final length = res.headers.contentLength;
    return length > 0 ? length : null;
  }

  Future<void> _serveCached(
    _StreamCache cache,
    HttpRequest req,
    String? range,
  ) async {
    final total = cache.total;
    var start = 0;
    var end = total - 1;
    var partial = false;
    if (range != null) {
      final m = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range)!;
      partial = true;
      if (m.group(1)!.isNotEmpty) start = int.parse(m.group(1)!);
      if (m.group(2)!.isNotEmpty) end = int.parse(m.group(2)!);
    }
    if (start >= total || start > end) {
      req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
      await req.response.close();
      return;
    }
    end = min(end, total - 1);

    req.response.statusCode = partial
        ? HttpStatus.partialContent
        : HttpStatus.ok;
    req.response.headers.set(
      HttpHeaders.contentTypeHeader,
      cache.contentType,
    );
    req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    if (partial) {
      req.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/$total',
      );
    }
    req.response.headers.set(
      HttpHeaders.contentLengthHeader,
      '${end - start + 1}',
    );

    var cursor = start;
    while (cursor <= end) {
      while (cache.received <= cursor && !cache.terminal) {
        await cache.changed();
      }
      if (cache.received <= cursor) break; // failed mid-download
      final available = min(end, cache.received - 1);
      var acc = 0;
      for (final part in cache.parts) {
        final partStart = acc;
        final partEnd = acc + part.length - 1;
        acc = partEnd + 1;
        if (partEnd < cursor) continue;
        if (partStart > available) break;
        final from = max(0, cursor - partStart);
        final to = min(part.length - 1, available - partStart);
        req.response.add(part.sublist(from, to + 1));
        cursor = partStart + to + 1;
      }
      await req.response.flush();
    }
    await req.response.close();
  }

  /// The original pass-through proxy, used when the one-shot cache fill
  /// fails so playback is never worse than it was before caching.
  Future<void> _liveProxy(HttpRequest req, String videoId, String? range) async {
    final client = HttpClient();
    try {
      final streamUrl =
          await _youtubeService!.resolveAudioUrl(videoId, preferAac: true);
      final upstreamReq = await client.getUrl(Uri.parse(streamUrl));
      if (range != null) {
        upstreamReq.headers.set(HttpHeaders.rangeHeader, range);
      }
      final upstreamRes = await upstreamReq.close();

      req.response.statusCode = upstreamRes.statusCode;
      req.response.headers.set(
        HttpHeaders.contentTypeHeader,
        upstreamRes.headers.contentType?.toString() ?? 'audio/mp4',
      );
      final acceptRanges = upstreamRes.headers.value(HttpHeaders.acceptRangesHeader);
      if (acceptRanges != null) {
        req.response.headers.set(HttpHeaders.acceptRangesHeader, acceptRanges);
      }
      final contentLength = upstreamRes.headers.value(HttpHeaders.contentLengthHeader);
      if (contentLength != null) {
        req.response.headers.set(HttpHeaders.contentLengthHeader, contentLength);
      }
      final contentRange = upstreamRes.headers.value(HttpHeaders.contentRangeHeader);
      if (contentRange != null) {
        req.response.headers.set(HttpHeaders.contentRangeHeader, contentRange);
      }

      await upstreamRes.pipe(req.response);
    } catch (_) {
      req.response.statusCode = HttpStatus.internalServerError;
      await req.response.close();
    } finally {
      client.close();
    }
  }

  double _livePosition() {
    if (_currentTrack == null) return 0.0;
    if (!_isPlaying) return _positionSec;
    final elapsed = (DateTime.now().millisecondsSinceEpoch - _updatedAtMs) / 1000.0;
    final pos = _positionSec + elapsed;
    if (_currentTrack!.durationSec > 0) {
      return pos.clamp(0.0, _currentTrack!.durationSec.toDouble());
    }
    return pos;
  }

  void _scheduleAutoAdvance() {
    _autoAdvanceTimer?.cancel();
    _autoAdvanceTimer = null;
    if (!_isPlaying || _currentTrack == null || _currentTrack!.durationSec <= 0) return;

    final remaining = (_currentTrack!.durationSec - _livePosition()).clamp(0.0, 86400.0);
    _autoAdvanceTimer = Timer(
      Duration(milliseconds: ((remaining + 1.5) * 1000).ceil()),
      () => _advanceTrack('Auto-advance'),
    );
  }

  void _clearPrepareBarrier() {
    _prepareTimer?.cancel();
    _prepareTimer = null;
    _preparingTrackId = null;
    _readyClients = null;
  }

  void _commitTrackStart() {
    if (_currentTrack == null) return;
    _clearPrepareBarrier();
    _positionSec = 0.0;
    _isPlaying = true;
    _updatedAtMs = DateTime.now().millisecondsSinceEpoch + 200;
    _scheduleAutoAdvance();
    _broadcastRoom();
  }

  void _checkSyncBarrier() {
    if (_preparingTrackId == null || _readyClients == null) return;
    final connected = _members.values.where((m) => m.connected).toList();
    if (connected.isEmpty) {
      _clearPrepareBarrier();
      return;
    }
    if (connected.every((m) => _readyClients!.contains(m.clientId))) {
      _commitTrackStart();
    }
  }

  void _startTrackWithSyncBarrier(TrackItem track, String notice) {
    _autoAdvanceTimer?.cancel();
    _autoAdvanceTimer = null;
    _clearPrepareBarrier();
    _currentTrack = track;
    _positionSec = 0.0;
    _updatedAtMs = DateTime.now().millisecondsSinceEpoch;

    final connectedCount = _members.values.where((m) => m.connected).length;
    if (connectedCount <= 1) {
      _isPlaying = true;
      _scheduleAutoAdvance();
      _broadcastRoom(notice);
    } else {
      _isPlaying = false;
      _preparingTrackId = track.id;
      _readyClients = <String>{};
      _prepareTimer = Timer(const Duration(seconds: 6), () {
        if (_preparingTrackId == track.id) {
          _commitTrackStart();
        }
      });
      _broadcastRoom(notice);
    }
  }

  Future<void> _advanceTrack(String actor) async {
    _autoAdvanceTimer?.cancel();
    _autoAdvanceTimer = null;
    _clearPrepareBarrier();
    final finished = _currentTrack;

    if (_loopMode == 'track' && finished != null) {
      _positionSec = 0.0;
      _isPlaying = true;
      _updatedAtMs = DateTime.now().millisecondsSinceEpoch;
      _scheduleAutoAdvance();
      _broadcastRoom('Looping current track');
      return;
    }

    if (_loopMode == 'queue' && finished != null) {
      _queue.add(finished);
    }

    if (_queue.isNotEmpty) {
      final next = _queue.removeAt(0);
      _startTrackWithSyncBarrier(next, '$actor started next track');
      return;
    }

    if (_autoplay && finished != null && _youtubeService != null) {
      try {
        final results = await _youtubeService!.search('${finished.author} ${finished.title}');
        final next = results.where((t) => t.id != finished.id).firstOrNull;
        if (next != null) {
          _startTrackWithSyncBarrier(next, 'Autoplay: "${next.title}"');
          return;
        }
      } catch (_) {}
    }

    _isPlaying = false;
    _positionSec = finished?.durationSec.toDouble() ?? 0.0;
    _updatedAtMs = DateTime.now().millisecondsSinceEpoch;
    _broadcastRoom('Queue finished');
  }

  Map<String, dynamic> _serializeState() {
    return {
      'code': _roomCode ?? '',
      'hostClientId': _hostClientId ?? '',
      'currentTrack': _currentTrack?.toJson(),
      'queue': _queue.map((t) => t.toJson()).toList(),
      'isPlaying': _isPlaying,
      'positionSec': _positionSec,
      'updatedAtMs': _updatedAtMs,
      'serverTimeMs': DateTime.now().millisecondsSinceEpoch,
      'hostOnlyControls': _hostOnlyControls,
      'hasPin': _pin != null,
      'loopMode': _loopMode,
      'autoplay': _autoplay,
      'members': _members.values
          .map((m) => {
                'clientId': m.clientId,
                'name': m.name,
                'connected': m.connected,
                'isHost': m.clientId == _hostClientId,
              })
          .toList(),
    };
  }

  void _broadcastRoom([String? notice]) {
    final payload = jsonEncode({
      'type': 'room_state',
      'state': _serializeState(),
      'notice': ?notice,
    });
    for (final m in _members.values) {
      if (m.socket != null && m.socket!.readyState == WebSocket.open) {
        m.socket!.add(payload);
      }
    }
  }

  void _handleSocket(WebSocket socket) {
    String? boundClientId;

    socket.listen(
      (raw) {
        Map<String, dynamic> msg;
        try {
          msg = Map<String, dynamic>.from(jsonDecode(raw as String) as Map);
        } catch (_) {
          return;
        }

        final type = msg['type'] as String? ?? '';
        if (type == 'ping') {
          socket.add(jsonEncode({
            'type': 'pong',
            'clientTime': msg['clientTime'],
            'serverTime': DateTime.now().millisecondsSinceEpoch,
          }));
          return;
        }

        if (type == 'join_room') {
          final clientId = (msg['clientId'] as String? ?? '').trim();
          final name = ((msg['name'] as String? ?? 'Listener').trim()).isEmpty
              ? 'Listener'
              : (msg['name'] as String).trim();
          if (clientId.isEmpty) return;

          boundClientId = clientId;
          final existing = _members[clientId];
          String? notice;
          if (existing != null) {
            existing.graceTimer?.cancel();
            existing.graceTimer = null;
            if (existing.socket != null && existing.socket != socket) {
              existing.socket!.close();
            }
            existing.socket = socket;
            existing.name = name;
            existing.connected = true;
          } else {
            if (_pin != null && boundClientId != _hostClientId) {
              final rawPin = (msg['pin'] as String? ?? '').trim();
              if (rawPin != _pin) {
                socket.add(jsonEncode({
                  'type': 'error',
                  'code': rawPin.isEmpty ? 'PIN_REQUIRED' : 'INVALID_PIN',
                  'message': rawPin.isEmpty ? 'This room requires a PIN.' : 'Incorrect room PIN.',
                }));
                return;
              }
            }
            _members[clientId] = _HostMember(
              clientId: clientId,
              name: name,
              connected: true,
              socket: socket,
            );
            if (clientId != _hostClientId) {
              notice = '$name joined';
            }
          }

          socket.add(jsonEncode({
            'type': 'joined',
            'state': _serializeState(),
          }));
          _broadcastRoom(notice);
          return;
        }

        if (type == 'leave_room' && boundClientId != null) {
          final removed = _members.remove(boundClientId);
          removed?.graceTimer?.cancel();
          _broadcastRoom('${removed?.name ?? 'Someone'} left');
          return;
        }

        final actor = _members[boundClientId]?.name ?? 'Someone';
        final isHost = boundClientId == _hostClientId;
        if (_hostOnlyControls &&
            !isHost &&
            const {
              'play_track',
              'play_from_queue',
              'remove_from_queue',
              'reorder_queue',
              'play',
              'pause',
              'seek',
              'next_track',
              'set_loop_mode',
              'set_autoplay',
            }.contains(type)) {
          socket.add(jsonEncode({
            'type': 'error',
            'message': 'Host-only playback lock is enabled.',
          }));
          return;
        }

        switch (type) {
          case 'set_host_only':
            if (!isHost) break;
            _hostOnlyControls = msg['enabled'] as bool? ?? false;
            _broadcastRoom(
              _hostOnlyControls ? 'Host locked playback controls' : 'Everyone can control playback',
            );
            break;
          case 'set_loop_mode':
            final mode = msg['mode'] as String? ?? 'off';
            if (mode == 'off' || mode == 'track' || mode == 'queue') {
              _loopMode = mode;
              _broadcastRoom('Loop: $mode');
            }
            break;
          case 'set_autoplay':
            _autoplay = msg['enabled'] as bool? ?? false;
            _broadcastRoom(_autoplay ? 'Autoplay enabled' : 'Autoplay disabled');
            break;
          case 'reorder_queue':
            final oldIdx = (msg['oldIndex'] as num?)?.toInt() ?? -1;
            var newIdx = (msg['newIndex'] as num?)?.toInt() ?? -1;
            if (oldIdx >= 0 && oldIdx < _queue.length) {
              if (newIdx > oldIdx) newIdx -= 1;
              newIdx = newIdx.clamp(0, _queue.length - 1);
              final moved = _queue.removeAt(oldIdx);
              _queue.insert(newIdx, moved);
              _broadcastRoom();
            }
            break;
          case 'sync_request':
            socket.add(jsonEncode({
              'type': 'room_state',
              'state': _serializeState(),
            }));
            break;
          case 'play_track':
            final trackJson = msg['track'];
            if (trackJson is Map) {
              final track = TrackItem.fromJson(Map<String, dynamic>.from(trackJson));
              if (!RegExp(r'^[a-zA-Z0-9_-]{6,20}$').hasMatch(track.id)) break;
              _startTrackWithSyncBarrier(track, '$actor played "${track.title}"');
            }
            break;
          case 'add_to_queue':
            final trackJson = msg['track'];
            if (trackJson is Map) {
              final track = TrackItem.fromJson(Map<String, dynamic>.from(trackJson));
              if (!RegExp(r'^[a-zA-Z0-9_-]{6,20}$').hasMatch(track.id)) break;
              if (_currentTrack == null) {
                _startTrackWithSyncBarrier(track, '$actor started "${track.title}"');
              } else if (_queue.length < 50) {
                _queue.add(track);
                _broadcastRoom('$actor queued "${track.title}"');
              }
            }
            break;
          case 'track_ready':
            if (_preparingTrackId != null &&
                msg['trackId'] == _preparingTrackId &&
                boundClientId != null &&
                _readyClients != null) {
              _readyClients!.add(boundClientId!);
              _checkSyncBarrier();
            }
            break;
          case 'play_from_queue':
            final idx = (msg['index'] as num?)?.toInt() ?? -1;
            if (idx >= 0 && idx < _queue.length) {
              final track = _queue[idx];
              _queue.removeRange(0, idx + 1);
              _startTrackWithSyncBarrier(track, '$actor jumped to "${track.title}"');
            }
            break;
          case 'remove_from_queue':
            final idx = (msg['index'] as num?)?.toInt() ?? -1;
            if (idx >= 0 && idx < _queue.length) {
              final removed = _queue.removeAt(idx);
              _broadcastRoom('$actor removed "${removed.title}"');
            }
            break;
          case 'play':
            if (_currentTrack == null) break;
            _clearPrepareBarrier();
            _positionSec = (msg['position'] as num?)?.toDouble() ?? _livePosition();
            _isPlaying = true;
            _updatedAtMs = DateTime.now().millisecondsSinceEpoch;
            _scheduleAutoAdvance();
            _broadcastRoom();
            break;
          case 'pause':
            if (_currentTrack == null) break;
            _positionSec = (msg['position'] as num?)?.toDouble() ?? _livePosition();
            _isPlaying = false;
            _updatedAtMs = DateTime.now().millisecondsSinceEpoch;
            _autoAdvanceTimer?.cancel();
            _broadcastRoom();
            break;
          case 'seek':
            if (_currentTrack == null) break;
            final target = ((msg['position'] as num?)?.toDouble() ?? 0.0).clamp(
              0.0,
              _currentTrack!.durationSec > 0 ? _currentTrack!.durationSec.toDouble() : 86400.0,
            );
            _positionSec = target;
            _updatedAtMs = DateTime.now().millisecondsSinceEpoch;
            _scheduleAutoAdvance();
            _broadcastRoom();
            break;
          case 'next_track':
            _advanceTrack(actor);
            break;
          case 'track_ended':
            final tid = msg['trackId'] as String?;
            if (_currentTrack != null &&
                tid == _currentTrack!.id &&
                _isPlaying &&
                DateTime.now().millisecondsSinceEpoch - _updatedAtMs > 2000) {
              _advanceTrack('Auto-advance');
            }
            break;
        }
      },
      onDone: () {
        if (boundClientId == null) return;
        final member = _members[boundClientId];
        if (member == null || member.socket != socket) return;
        member.connected = false;
        member.socket = null;
        member.graceTimer = Timer(memberGraceDuration, () {
          _members.remove(member.clientId);
          _broadcastRoom('${member.name} timed out');
        });
        _broadcastRoom();
        _checkSyncBarrier();
      },
      onError: (_) {},
    );
  }

  Future<void> stop() async {
    _autoAdvanceTimer?.cancel();
    _autoAdvanceTimer = null;
    _clearPrepareBarrier();
    for (final m in _members.values) {
      m.graceTimer?.cancel();
      await m.socket?.close();
    }
    _members.clear();
    _queue.clear();
    _currentTrack = null;
    _isPlaying = false;
    await _server?.close(force: true);
    _server = null;
    _roomCode = null;
  }
}
