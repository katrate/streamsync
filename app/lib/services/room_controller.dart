import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/track.dart';
import 'audio_sync_handler.dart';
import 'room_code_codec.dart';
import 'room_transport.dart';
import 'room_transport_factory.dart';
import 'update_service.dart';
import 'youtube_service.dart';

class RoomController extends ChangeNotifier with WidgetsBindingObserver {
  static const String cloudHost = 'streamsync-9mhl.onrender.com';

  final AudioSyncHandler audioHandler;
  final YouTubeService youtubeService = YouTubeService();
  final UpdateService updateService = UpdateService();

  late String _clientId;
  String? _selfPublicId;
  String _displayName = 'Listener';
  String? _activeCode;
  HostEndpoint? _activeEndpoint;
  bool _isHost = false;
  bool _isServerRoom = false;
  String? _pendingCreateOrJoin; // 'create' or 'join'
  String? _pendingPin;

  final RoomTransportFactory _transportFactory;
  RoomTransport? _transport;
  StreamSubscription<Map<String, dynamic>>? _messageSub;
  StreamSubscription<void>? _closedSub;
  Timer? _reconnectTimer;
  Timer? _pingTimer;
  Timer? _driftTimer;
  final List<Timer> _syncBurst = [];
  bool _rateNudged = false;
  // Waiting for the room host to relay the current track's audio.
  Timer? _audioRetryTimer;
  String? _waitingTrackId;
  int _audioWaitAttempts = 0;
  // The last track this device uploaded to the room server (host only).
  String? _uploadedTrackId;
  int _reconnectAttempts = 0;

  bool _isConnected = false;
  bool _isLeavingSession = false;
  Future<void>? _leaveInFlight;
  bool _isLoadingAudio = false;
  bool _pinPromptNeeded = false;
  String? _pinError;
  int _clockOffsetMs = 0; // serverTime - clientTime
  int _bestRttMs = 999999;
  String? _loadedTrackId;
  RoomState? _roomState;
  String? _notice;
  String? _errorMessage;

  List<TrackItem> _searchResults = [];
  bool _isSearching = false;
  String? _searchError;

  RoomController({
    required this.audioHandler,
    RoomTransportFactory? transportFactory,
  }) : _transportFactory = transportFactory ?? defaultRoomTransportFactory() {
    WidgetsBinding.instance.addObserver(this);
    _bindAudioCallbacks();
  }

  // Getters
  String get clientId => _clientId;
  String? get selfPublicId => _selfPublicId;
  String get displayName => _displayName;
  String? get activeCode => _activeCode;
  bool get isInRoom => _activeCode != null && !_pinPromptNeeded;
  bool get pinPromptNeeded => _pinPromptNeeded;
  String? get pinError => _pinError;
  bool get isHost =>
      _isHost || (_roomState?.hostClientId == (_selfPublicId ?? _clientId));
  bool get canControlPlayback =>
      !(_roomState?.hostOnlyControls ?? false) || isHost;

  /// Always an https link, even for local rooms: scanning it opens the
  /// landing page, which hands the code to the installed app (or offers the
  /// download when it is missing).
  String get inviteUrl => _activeCode == null || _activeCode!.isEmpty
      ? ''
      : 'https://$cloudHost/?room=$_activeCode';
  bool get isConnected => _isConnected;
  bool get isLoadingAudio => _isLoadingAudio;
  RoomState? get roomState => _roomState;
  String? get notice => _notice;
  String? get errorMessage => _errorMessage;
  List<TrackItem> get searchResults => _searchResults;
  bool get isSearching => _isSearching;
  String? get searchError => _searchError;

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    final rng = Random.secure();
    const chars =
        'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-';
    if (kIsWeb) {
      // Per-tab session ID on Web so opening an invite link in a new tab doesn't hijack the first tab.
      _clientId =
          'w_${List.generate(24, (_) => chars[rng.nextInt(chars.length)]).join()}';
    } else {
      var id = prefs.getString('streamsync_client_id');
      if (id == null || id.length < 16) {
        id =
            's_${List.generate(24, (_) => chars[rng.nextInt(chars.length)]).join()}';
        await prefs.setString('streamsync_client_id', id);
      }
      _clientId = id;
    }
    _displayName = prefs.getString('streamsync_name') ?? 'Listener';
    notifyListeners();
    updateService.init();
  }

  void _bindAudioCallbacks() {
    audioHandler.onRoomPlay = () {
      _send({
        'type': 'play',
        'position': audioHandler.player.position.inMilliseconds / 1000.0,
      });
    };
    audioHandler.onRoomPause = () {
      _send({
        'type': 'pause',
        'position': audioHandler.player.position.inMilliseconds / 1000.0,
      });
    };
    audioHandler.onRoomNext = () => _send({'type': 'next_track'});
    audioHandler.onRoomSeek = (pos) {
      audioHandler.localSeek(pos);
      _send({'type': 'seek', 'position': pos.inMilliseconds / 1000.0});
    };
    audioHandler.onTrackEnded = (trackId) {
      _send({'type': 'track_ended', 'trackId': trackId});
    };
    audioHandler.player.playerStateStream.listen((ps) {
      if (_isLoadingAudio &&
          (ps.playing || ps.processingState == ProcessingState.ready)) {
        _isLoadingAudio = false;
        notifyListeners();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && isInRoom) {
      if (!_isConnected) {
        _connectTransport();
      } else {
        _send({
          'type': 'ping',
          'clientTime': DateTime.now().millisecondsSinceEpoch,
        });
        _send({'type': 'sync_request'});
      }
    }
  }

  Future<void> setDisplayName(String name) async {
    _displayName = name.trim().isEmpty ? 'Listener' : name.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('streamsync_name', _displayName);
    notifyListeners();
  }

  /// Shows a startup/join failure in the lobby instead of leaving the tap
  /// silently doing nothing.
  void setErrorMessage(String message) {
    _errorMessage = message;
    notifyListeners();
  }

  Future<bool> createRoom(String name, {String? pin}) async {
    final leaving = _leaveInFlight;
    if (leaving != null) await leaving;
    if (_activeCode != null || _transport != null) {
      await leaveRoom();
    }
    await setDisplayName(name);
    _resetRoomSession();
    _errorMessage = null;
    _pinPromptNeeded = false;
    _pinError = null;
    final cleanPin = (pin ?? '').trim();
    _pendingPin = cleanPin.isEmpty ? null : cleanPin;
    notifyListeners();

    final String host;
    final int port;
    if (kIsWeb) {
      host = Uri.base.host.isEmpty ? cloudHost : Uri.base.host;
      port = Uri.base.hasPort
          ? Uri.base.port
          : (Uri.base.scheme == 'https' ? 443 : 80);
    } else {
      host = cloudHost;
      port = 443;
    }
    _isHost = true;
    _isServerRoom = true;
    _activeCode = '......';
    _activeEndpoint = HostEndpoint(host, port);
    _pendingCreateOrJoin = 'create';
    _connectTransport();
    return true;
  }

  Future<bool> joinRoom(String codeOrIp, String name, {String? pin}) async {
    final leaving = _leaveInFlight;
    if (leaving != null) await leaving;
    if (_activeCode != null || _transport != null) {
      await leaveRoom();
    }
    await setDisplayName(name);
    _resetRoomSession();
    _errorMessage = null;
    _pinPromptNeeded = false;
    _pinError = null;
    final cleanPin = (pin ?? '').trim();
    _pendingPin = cleanPin.isEmpty ? null : cleanPin;

    var rawInput = codeOrIp.trim();
    if (rawInput.contains('room=')) {
      final parsed = Uri.tryParse(rawInput);
      final roomParam = parsed?.queryParameters['room'];
      if (roomParam != null && roomParam.trim().isNotEmpty) {
        rawInput = roomParam.trim();
      }
    }
    final trimmed = RoomCodeCodec.normalize(rawInput);

    // 6-char codes connect to the Render cloud server (works from anywhere on Web, APK, EXE, IPA);
    // 7+ char codes or IP:PORT connect to a local Wi-Fi / hotspot P2P host.
    if (!trimmed.contains('.') && trimmed.length == 6) {
      final String host;
      final int port;
      if (kIsWeb) {
        host = Uri.base.host.isEmpty ? cloudHost : Uri.base.host;
        port = Uri.base.hasPort
            ? Uri.base.port
            : (Uri.base.scheme == 'https' ? 443 : 80);
      } else {
        host = cloudHost;
        port = 443;
      }
      _isHost = false;
      _isServerRoom = true;
      _activeCode = trimmed;
      _activeEndpoint = HostEndpoint(host, port);
      _pendingCreateOrJoin = 'join';
      _connectTransport();
      notifyListeners();
      return true;
    }

    final endpoint = RoomCodeCodec.decode(trimmed);
    if (endpoint == null) {
      _errorMessage = 'Invalid room code. Check the code and try again.';
      notifyListeners();
      return false;
    }

    _isHost = false;
    _isServerRoom = false;
    _activeCode = trimmed;
    _activeEndpoint = endpoint;
    _pendingCreateOrJoin = 'join';
    _connectTransport();
    notifyListeners();
    return true;
  }

  void _connectTransport() {
    if (_activeEndpoint == null) return;
    _dropTransport();

    final create = _pendingCreateOrJoin == 'create';
    final transport = _transportFactory(
      RoomTransportRequest(
        create: create,
        code: _activeCode,
        clientId: _clientId,
        displayName: _displayName,
        pin: _pendingPin,
        serverRoom: _isServerRoom,
        endpoint: _activeEndpoint,
      ),
    );
    _transport = transport;
    _messageSub = transport.messages.listen((message) {
      if (!_isConnected) {
        _isConnected = true;
        _reconnectAttempts = 0;
        notifyListeners();
      }
      _handleMessage(message);
    }, onError: (_) => _onSocketClosed());
    _closedSub = transport.closed.listen((_) => _onSocketClosed());

    unawaited(_openTransport(transport));

    _send({
      'type': 'ping',
      'clientTime': DateTime.now().millisecondsSinceEpoch,
    });
    if (create) {
      _pendingCreateOrJoin = 'join';
      _send({
        'type': 'create_room',
        'clientId': _clientId,
        'name': _displayName,
        if (_pendingPin != null) 'pin': _pendingPin,
      });
    } else {
      _send({
        'type': 'join_room',
        'clientId': _clientId,
        'name': _displayName,
        if (_isServerRoom && _activeCode != null) 'code': _activeCode,
        if (_pendingPin != null) 'pin': _pendingPin,
      });
    }

    _startTimers();
  }

  Future<void> _openTransport(RoomTransport transport) async {
    try {
      await transport.connect();
    } catch (_) {
      if (identical(_transport, transport)) _onSocketClosed();
    }
  }

  void _dropTransport() {
    final transport = _transport;
    final messageSub = _messageSub;
    final closedSub = _closedSub;
    _transport = null;
    _messageSub = null;
    _closedSub = null;
    if (messageSub != null) unawaited(messageSub.cancel());
    if (closedSub != null) unawaited(closedSub.cancel());
    if (transport != null) unawaited(transport.close());
  }

  void _onSocketClosed() {
    _isConnected = false;
    notifyListeners();
    if (_isLeavingSession) return;
    if (!isInRoom) return;

    final delaySec = min(pow(1.6, _reconnectAttempts).round(), 10);
    _reconnectAttempts++;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(Duration(seconds: delaySec), _connectTransport);
  }

  void _startTimers() {
    _pingTimer?.cancel();
    _pingTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => _sendPing(),
    );

    // The `serverTime` shipped in `joined`/`room_state` is stamped before the
    // message leaves the server, so it is biased by the whole one-way delay.
    // Burst a few pings straight away so a joiner's clock offset is accurate
    // before its first position correction instead of 25 seconds later.
    _syncBurst.clear();
    for (final ms in const [400, 1200, 2500]) {
      _syncBurst.add(Timer(Duration(milliseconds: ms), _sendPing));
    }

    _driftTimer?.cancel();
    _driftTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _correctDrift(),
    );
  }

  void _sendPing() {
    if (!_isConnected) return;
    _send({
      'type': 'ping',
      'clientTime': DateTime.now().millisecondsSinceEpoch,
    });
  }

  /// Converge on the room's position without audible jumps: sub-second drift
  /// is closed with a barely-perceptible rate change, and only a genuinely
  /// lost player gets a hard seek.
  void _correctDrift() {
    final state = _roomState;
    if (state == null ||
        !state.isPlaying ||
        state.currentTrack == null ||
        _isLoadingAudio) {
      return;
    }
    if (!audioHandler.player.playing) {
      // A player parked at the end of the stream — a decoder that could not
      // play it reports `completed` instantly — has to be moved back before it
      // will start, otherwise ensurePlaying() has nothing to resume.
      final expected = _expectedPositionSec(state);
      final current = audioHandler.player.position.inMilliseconds / 1000.0;
      if ((expected - current).abs() > 1.5) {
        unawaited(
          audioHandler
              .localSeek(Duration(milliseconds: (expected * 1000).round()))
              .then((_) => audioHandler.ensurePlaying()),
        );
      } else {
        unawaited(audioHandler.ensurePlaying());
      }
      return;
    }

    final expected = _expectedPositionSec(state);
    final current = audioHandler.player.position.inMilliseconds / 1000.0;
    final drift = expected - current; // positive => we are behind the room

    if (drift.abs() < 0.25) {
      if (_rateNudged) {
        _rateNudged = false;
        unawaited(audioHandler.setRate(1.0));
      }
      return;
    }

    if (drift.abs() > 1.5) {
      if (_rateNudged) {
        _rateNudged = false;
        unawaited(audioHandler.setRate(1.0));
      }
      unawaited(
        audioHandler.localSeek(
          Duration(milliseconds: (expected * 1000).round()),
        ),
      );
      return;
    }

    _rateNudged = true;
    unawaited(audioHandler.setRate(1.0 + (drift * 0.08).clamp(-0.06, 0.06)));
  }

  void _send(Map<String, dynamic> payload) {
    _transport?.send(payload);
  }

  void _handleMessage(Map<String, dynamic> msg) {
    final type = msg['type'] as String? ?? '';
    if (type == 'error') {
      final errCode = msg['code'] as String? ?? '';
      final errMsg = msg['message'] as String? ?? 'Connection error';
      if (errCode == 'PIN_REQUIRED' || errCode == 'INVALID_PIN') {
        _pinPromptNeeded = true;
        _pinError = errCode == 'INVALID_PIN'
            ? 'Incorrect PIN. Please try again.'
            : null;
        _errorMessage = null;
        notifyListeners();
        return;
      }
      if (_roomState != null && !errMsg.toLowerCase().contains('not found')) {
        _notice = errMsg;
        notifyListeners();
        return;
      }
      final attemptedCode = _activeCode ?? '';
      _errorMessage = errMsg.toLowerCase().contains('not found')
          ? '$errMsg${attemptedCode.length > 6 ? '\nIf this is a Local Wi-Fi room, copy the full code from the host - local codes are longer than 6 characters.' : ''}'
          : errMsg;
      _activeCode = null;
      _activeEndpoint = null;
      _roomState = null;
      _isConnected = false;
      notifyListeners();
      return;
    }
    if (type == 'pong') {
      final clientTime = (msg['clientTime'] as num?)?.toInt() ?? 0;
      final serverTime = (msg['serverTime'] as num?)?.toInt() ?? 0;
      final rtt = DateTime.now().millisecondsSinceEpoch - clientTime;
      if (rtt >= 0 && rtt <= _bestRttMs + 80) {
        if (rtt < _bestRttMs) _bestRttMs = rtt;
        _clockOffsetMs =
            (serverTime + rtt ~/ 2) - DateTime.now().millisecondsSinceEpoch;
      }
      return;
    }

    if (type == 'joined' || type == 'room_state') {
      _pinPromptNeeded = false;
      _pinError = null;
      if (msg['selfId'] is String) {
        _selfPublicId = msg['selfId'] as String;
      }
      final stateJson = msg['state'];
      if (stateJson is Map) {
        final state = RoomState.fromJson(Map<String, dynamic>.from(stateJson));
        if (state.serverTimeMs > 0) {
          _clockOffsetMs =
              state.serverTimeMs - DateTime.now().millisecondsSinceEpoch;
        }
        _roomState = state;
        _activeCode = state.code.isNotEmpty ? state.code : _activeCode;
        // In a cloud room the host device is the audio source: it uploads
        // the current track once and every client plays out of the room.
        if (_isHost && _isServerRoom) {
          final hosted = state.currentTrack;
          if (hosted != null && _uploadedTrackId != hosted.id) {
            unawaited(_uploadTrackAudio(hosted));
          }
        }
        _syncAudio(state);
      }
      if (msg['notice'] is String) {
        _notice = msg['notice'] as String;
      }
      notifyListeners();
    }
  }

  double _expectedPositionSec(RoomState state) {
    if (state.currentTrack == null) return 0.0;
    if (!state.isPlaying) return state.positionSec;
    final serverNow = DateTime.now().millisecondsSinceEpoch + _clockOffsetMs;
    final elapsed = (serverNow - state.updatedAtMs) / 1000.0;
    final pos = (state.positionSec + elapsed).clamp(0.0, double.infinity);
    if (state.currentTrack!.durationSec > 0) {
      return pos.clamp(0.0, state.currentTrack!.durationSec.toDouble());
    }
    return pos;
  }

  Future<void> _syncAudio(RoomState state) async {
    final track = state.currentTrack;
    if (track == null) {
      _audioRetryTimer?.cancel();
      _loadedTrackId = null;
      await audioHandler.clearTrack();
      return;
    }

    final expectedPos = _expectedPositionSec(state);

    if (_loadedTrackId != track.id) {
      // A wait left over from the previous track must not outlive it.
      if (_waitingTrackId != null && _waitingTrackId != track.id) {
        _audioRetryTimer?.cancel();
        _waitingTrackId = null;
        _audioWaitAttempts = 0;
        _isLoadingAudio = false;
      }
      // An open is already in flight — unless we are the ones waiting for the
      // host's upload, in which case this call is the retry.
      if (_isLoadingAudio && _waitingTrackId != track.id) return;

      _isLoadingAudio = true;
      _rateNudged = false;
      unawaited(audioHandler.setRate(1.0));
      notifyListeners();

      try {
        var url = await _playUrlFor(state, track);

        if (url == null) {
          // The host device has not finished uploading this track. Wait for
          // it so the room plays from one source instead of every device
          // resolving YouTube on its own.
          if (_waitingTrackId != track.id) {
            _waitingTrackId = track.id;
            _audioWaitAttempts = 0;
            // The room has moved on; stop whatever this device was still
            // playing from the previous track.
            unawaited(audioHandler.clearTrack());
          }
          if (_audioRetryTimer?.isActive ?? false) return;
          _audioWaitAttempts += 1;
          if (_audioWaitAttempts <= 8) {
            _audioRetryTimer = Timer(const Duration(milliseconds: 700), () {
              final s = _roomState;
              if (s != null && s.currentTrack?.id == track.id) {
                unawaited(_syncAudio(s));
              }
            });
            return;
          }
          // The host is not going to relay this track; play it ourselves.
          url = await _fallbackTrackUrl(track);
        }

        _waitingTrackId = null;
        _audioWaitAttempts = 0;
        _audioRetryTimer?.cancel();

        final relayed = _isRelayUrl(url);
        try {
          await _openTrack(track, url, state);
        } catch (_) {
          if (!relayed || kIsWeb) rethrow;
          // The host's proxy went away mid-track — open the stream from this
          // device instead of giving up on the room.
          await _openTrack(
            track,
            await youtubeService.resolveAudioUrl(track.id),
            state,
          );
        }
      } catch (e) {
        _isLoadingAudio = false;
        _notice = 'Failed to load audio: $e';
        // Retry a couple of times instead of staying silent until the next
        // room broadcast happens to arrive.
        if (_waitingTrackId != track.id) {
          _waitingTrackId = track.id;
          _audioWaitAttempts = 0;
        }
        _audioWaitAttempts += 1;
        if (_audioWaitAttempts <= 3 && !(_audioRetryTimer?.isActive ?? false)) {
          _audioRetryTimer = Timer(const Duration(seconds: 2), () {
            final s = _roomState;
            if (s != null && s.currentTrack?.id == track.id) {
              unawaited(_syncAudio(s));
            }
          });
        }
        notifyListeners();
      }
    } else {
      final currentSec = audioHandler.player.position.inMilliseconds / 1000.0;
      if ((currentSec - expectedPos).abs() > 1.2) {
        await audioHandler.localSeek(
          Duration(milliseconds: (expectedPos * 1000).round()),
        );
      }
      if (state.isPlaying && !audioHandler.player.playing) {
        unawaited(audioHandler.localPlay());
      } else if (!state.isPlaying && audioHandler.player.playing) {
        await audioHandler.localPause();
      }
    }
  }

  /// Opens the track and lands on the room's live position.
  Future<void> _openTrack(TrackItem track, String url, RoomState state) async {
    final livePos = _expectedPositionSec(_roomState ?? state);
    await audioHandler.loadTrack(
      track,
      url,
      startPos: Duration(milliseconds: (livePos * 1000).round()),
    );
    // Opening the stream took time, so `livePos` is stale by now. Re-align
    // while the audio is still inaudible — otherwise the drift ticker jerks
    // the joiner a moment after they start hearing the track.
    final afterOpen = _expectedPositionSec(_roomState ?? state);
    final actual = audioHandler.player.position.inMilliseconds / 1000.0;
    if ((afterOpen - actual).abs() > 0.15) {
      await audioHandler.localSeek(
        Duration(milliseconds: (afterOpen * 1000).round()),
      );
    }
    _loadedTrackId = track.id;
    _isLoadingAudio = false;
    notifyListeners();

    // Notify host/server that this device has buffered the track and is ready to start together.
    _send({'type': 'track_ready', 'trackId': track.id});

    if ((_roomState ?? state).isPlaying) {
      // Do not await localPlay(): just_audio's play() Future resolves only when paused/completed.
      unawaited(audioHandler.localPlay());
    } else if (audioHandler.player.playing) {
      await audioHandler.localPause();
    }
  }

  /// Windows has to resolve the current track itself.
  ///
  /// The room relay and the LAN proxy carry whatever m4a (AAC) the host
  /// uploaded, and a Windows machine without a working Media Foundation AAC
  /// decoder jumps to the end of an AAC stream ~1s after opening it. Resolving
  /// here selects Opus/WebM instead (see [YouTubeService.resolveAudioUrl]).
  bool get _mustResolveLocally =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  /// Where this device should open the current track from — or null while the
  /// room's host is still uploading it, meaning the caller should wait.
  Future<String?> _playUrlFor(RoomState state, TrackItem track) async {
    if (_mustResolveLocally) {
      try {
        return await youtubeService.resolveAudioUrl(track.id);
      } catch (_) {
        // Fall through: a relay that may not decode still beats silence when
        // YouTube itself is unreachable from this device.
      }
    }

    if (!_isServerRoom) {
      // Local room: everyone (the host included) plays out of the host's own
      // proxy, which resolves YouTube exactly once per track.
      if (_activeEndpoint != null) {
        return 'http://${_activeEndpoint!.ip}:${_activeEndpoint!.port}'
            '/api/stream/${Uri.encodeComponent(track.id)}';
      }
      return youtubeService.resolveAudioUrl(track.id);
    }

    // The host device is the source for a cloud room, so it never waits on
    // its own upload.
    if (_isHost) {
      if (kIsWeb) return '/api/stream/${Uri.encodeComponent(track.id)}';
      return youtubeService.resolveAudioUrl(track.id);
    }

    if (state.audioReady) {
      return '${kIsWeb ? '' : 'https://$cloudHost'}'
          '/api/room-audio/${Uri.encodeComponent(state.code)}';
    }
    if (state.audioSkip) return _fallbackTrackUrl(track);

    // The host is still uploading this track.
    return null;
  }

  /// Where to play when the room is not relaying audio for this track.
  Future<String> _fallbackTrackUrl(TrackItem track) async {
    // Web cannot reach InnerTube directly (CORS), so it always goes through
    // the server's proxy.
    if (kIsWeb) return '/api/stream/${Uri.encodeComponent(track.id)}';
    return youtubeService.resolveAudioUrl(track.id);
  }

  bool _isRelayUrl(String url) =>
      url.contains('/api/stream/') || url.contains('/api/room-audio/');

  /// Uploads the current track's bytes to the room server over the room
  /// WebSocket, so every other client plays out of the room instead of
  /// resolving YouTube on their own device.
  Future<void> _uploadTrackAudio(TrackItem track) async {
    _uploadedTrackId = track.id;
    if (kIsWeb) {
      // A browser cannot stream YouTube's response into the socket, so tell
      // the room not to wait for a relay from this device.
      _send({'type': 'audio_skip', 'videoId': track.id});
      return;
    }
    try {
      // The relay's bytes are played by every other device in the room (iOS
      // has no WebM support), so upload AAC even when this device is Windows
      // and plays Opus locally.
      final streamUrl = await youtubeService.resolveAudioUrl(
        track.id,
        preferAac: true,
      );
      final client = http.Client();
      try {
        final request = http.Request('GET', Uri.parse(streamUrl));
        request.headers['Range'] = 'bytes=0-';
        final resp = await client.send(request);
        if (resp.statusCode != 200 && resp.statusCode != 206) {
          throw Exception('stream HTTP ${resp.statusCode}');
        }
        final total = _totalBytes(resp.headers);
        if (total <= 0) throw Exception('unknown stream length');
        _send({
          'type': 'audio_meta',
          'videoId': track.id,
          'byteLength': total,
          'mimeType': (resp.headers['content-type'] ?? 'audio/mp4')
              .split(';')
              .first
              .trim(),
        });

        // Frames carry a "<videoId>\n" tag so the server can drop a late
        // frame belonging to a track that has already been replaced.
        final prefix = utf8.encode('${track.id}\n');
        final frameLimit = 24 * 1024 - prefix.length; // server maxPayload 32KB
        final pending = BytesBuilder(copy: false);
        var pendingLen = 0;
        var sent = 0;
        await for (final chunk in resp.stream) {
          if (_uploadedTrackId != track.id) return; // superseded by a skip
          var offset = 0;
          while (offset < chunk.length) {
            final take = min(frameLimit - pendingLen, chunk.length - offset);
            pending.add(chunk.sublist(offset, offset + take));
            pendingLen += take;
            offset += take;
            if (pendingLen >= frameLimit) {
              _sendFrame(prefix, pending.takeBytes());
              pendingLen = 0;
            }
          }
          sent += chunk.length;
        }
        if (_uploadedTrackId != track.id) return;
        if (sent < total) {
          _send({'type': 'audio_skip', 'videoId': track.id});
          return;
        }
        _send({'type': 'audio_end', 'videoId': track.id});
      } finally {
        client.close();
      }
    } catch (_) {
      if (_uploadedTrackId == track.id) {
        _send({'type': 'audio_skip', 'videoId': track.id});
      }
    }
  }

  void _sendFrame(List<int> prefix, List<int> payload) {
    final transport = _transport;
    if (transport == null) return;
    final frame = BytesBuilder(copy: false)
      ..add(prefix)
      ..add(payload);
    transport.sendBinary(frame.takeBytes());
  }

  int _totalBytes(Map<String, String> headers) {
    final contentRange = headers['content-range'];
    if (contentRange != null && contentRange.contains('/')) {
      final total = int.tryParse(contentRange.split('/').last.trim());
      if (total != null && total > 0) return total;
    }
    return int.tryParse(headers['content-length'] ?? '') ?? 0;
  }

  // Everything below is scoped to a single room session: drop it whenever the
  // room changes so a recreated room never shows the previous room's tracks,
  // and so the new room's track always gets loaded instead of being assumed
  // to already be on screen.
  void _resetRoomSession() {
    _roomState = null;
    _notice = null;
    _searchResults = [];
    _isSearching = false;
    _searchError = null;
    _loadedTrackId = null;
    _rateNudged = false;
    _audioRetryTimer?.cancel();
    _audioRetryTimer = null;
    _waitingTrackId = null;
    _audioWaitAttempts = 0;
    _uploadedTrackId = null;
    _isLoadingAudio = false;
  }

  // --- User Actions ---
  Future<void> search(String query) async {
    final q = query.trim();
    if (q.isEmpty) return;
    _isSearching = true;
    _searchError = null;
    notifyListeners();

    try {
      if (kIsWeb && _activeEndpoint != null) {
        final uri = Uri.parse(
          'http://${_activeEndpoint!.ip}:${_activeEndpoint!.port}/api/search?q=${Uri.encodeQueryComponent(q)}',
        );
        final res = await http.get(uri);
        if (res.statusCode != 200) {
          throw Exception('Host search returned ${res.statusCode}');
        }
        final decoded = jsonDecode(res.body) as Map<String, dynamic>;
        _searchResults = (decoded['results'] as List<dynamic>? ?? [])
            .map((e) => TrackItem.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      } else {
        _searchResults = await youtubeService.search(q);
      }
    } catch (e) {
      _searchError = 'Search failed: $e';
    } finally {
      _isSearching = false;
      notifyListeners();
    }
  }

  void playTrack(TrackItem track) =>
      _send({'type': 'play_track', 'track': track.toJson()});
  void playFromQueue(int index) =>
      _send({'type': 'play_from_queue', 'index': index});
  void addToQueue(TrackItem track) =>
      _send({'type': 'add_to_queue', 'track': track.toJson()});
  void removeFromQueue(int index) =>
      _send({'type': 'remove_from_queue', 'index': index});
  void reorderQueue(int oldIndex, int newIndex) => _send({
    'type': 'reorder_queue',
    'oldIndex': oldIndex,
    'newIndex': newIndex,
  });

  void setHostOnlyControls(bool enabled) =>
      _send({'type': 'set_host_only', 'enabled': enabled});

  void cycleLoopMode() {
    final current = _roomState?.loopMode ?? 'off';
    final next = current == 'off'
        ? 'queue'
        : (current == 'queue' ? 'track' : 'off');
    _send({'type': 'set_loop_mode', 'mode': next});
  }

  void toggleAutoplay() {
    final current = _roomState?.autoplay ?? false;
    _send({'type': 'set_autoplay', 'enabled': !current});
  }

  void togglePlayPause() {
    final state = _roomState;
    if (state == null || state.currentTrack == null) return;
    final pos = audioHandler.player.position.inMilliseconds / 1000.0;
    _send({'type': state.isPlaying ? 'pause' : 'play', 'position': pos});
  }

  void seekTo(double seconds) {
    audioHandler.localSeek(Duration(milliseconds: (seconds * 1000).round()));
    _send({'type': 'seek', 'position': seconds});
  }

  void nextTrack() => _send({'type': 'next_track'});

  void syncNow() {
    _send({
      'type': 'ping',
      'clientTime': DateTime.now().millisecondsSinceEpoch,
    });
    _send({'type': 'sync_request'});
    _notice = 'Synced with room';
    notifyListeners();
  }

  void submitPin(String pin) {
    final clean = pin.trim();
    if (clean.isEmpty) return;
    _pendingPin = clean;
    _pinError = null;
    if (_isConnected && _transport != null) {
      _send({
        'type': 'join_room',
        'clientId': _clientId,
        'name': _displayName,
        if (_isServerRoom && _activeCode != null) 'code': _activeCode,
        'pin': clean,
      });
    } else {
      _connectTransport();
    }
  }

  void cancelPinPrompt() {
    _pinPromptNeeded = false;
    _pinError = null;
    _pendingPin = null;
    _activeCode = null;
    _activeEndpoint = null;
    _dropTransport();
    _isConnected = false;
    notifyListeners();
  }

  void clearNotice() {
    _notice = null;
  }

  Future<void> leaveRoom() {
    final inFlight = _leaveInFlight;
    if (inFlight != null) return inFlight;
    final future = _leaveRoom();
    _leaveInFlight = future;
    return future.whenComplete(() {
      if (identical(_leaveInFlight, future)) _leaveInFlight = null;
    });
  }

  Future<void> _leaveRoom() async {
    final messageSub = _messageSub;
    final closedSub = _closedSub;
    final transport = _transport;
    _messageSub = null;
    _closedSub = null;
    _transport = null;
    _isLeavingSession = true;

    // Tell the server before the socket goes away. An explicit leave deletes
    // the room immediately; a socket that just drops only has a grace timer.
    try {
      transport?.send({'type': 'leave_room'});
    } catch (_) {}

    _reconnectTimer?.cancel();
    _pingTimer?.cancel();
    _driftTimer?.cancel();
    _audioRetryTimer?.cancel();
    _audioRetryTimer = null;
    for (final t in _syncBurst) {
      t.cancel();
    }
    _syncBurst.clear();
    if (_rateNudged) {
      _rateNudged = false;
      unawaited(audioHandler.setRate(1.0));
    }

    // Clear everything the room owned right away, so the lobby never shows a
    // previous room's code, track, queue or error while the socket closes.
    _activeCode = null;
    _activeEndpoint = null;
    _selfPublicId = null;
    _roomState = null;
    _notice = null;
    _errorMessage = null;
    _pinPromptNeeded = false;
    _pinError = null;
    _pendingPin = null;
    _pendingCreateOrJoin = null;
    _clockOffsetMs = 0;
    _bestRttMs = 999999;
    _loadedTrackId = null;
    _isConnected = false;
    _resetRoomSession();
    notifyListeners();

    // Give the leave frame a moment to reach the server before closing.
    if (transport != null) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      try {
        await messageSub?.cancel();
      } catch (_) {}
      try {
        await closedSub?.cancel();
      } catch (_) {}
      try {
        await transport.close();
      } catch (_) {}
    } else {
      try {
        await messageSub?.cancel();
      } catch (_) {}
      try {
        await closedSub?.cancel();
      } catch (_) {}
    }

    try {
      await audioHandler.clearTrack();
    } catch (_) {}
    _isHost = false;
    _isLeavingSession = false;
    notifyListeners();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _reconnectTimer?.cancel();
    _pingTimer?.cancel();
    _driftTimer?.cancel();
    _audioRetryTimer?.cancel();
    for (final t in _syncBurst) {
      t.cancel();
    }
    _syncBurst.clear();
    _dropTransport();
    youtubeService.dispose();
    super.dispose();
  }
}
