class TrackItem {
  final String id;
  final String title;
  final String author;
  final int durationSec;
  final String thumbnailUrl;

  const TrackItem({
    required this.id,
    required this.title,
    required this.author,
    required this.durationSec,
    required this.thumbnailUrl,
  });

  String get durationText {
    if (durationSec <= 0) return '0:00';
    final hrs = durationSec ~/ 3600;
    final mins = (durationSec % 3600) ~/ 60;
    final secs = durationSec % 60;
    if (hrs > 0) {
      return '$hrs:${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
    }
    return '$mins:${secs.toString().padLeft(2, '0')}';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'author': author,
        'durationSec': durationSec,
        'thumbnailUrl': thumbnailUrl,
      };

  factory TrackItem.fromJson(Map<String, dynamic> json) => TrackItem(
        id: json['id'] as String? ?? '',
        title: json['title'] as String? ?? 'Untitled',
        author: json['author'] as String? ?? 'YouTube',
        durationSec: ((json['durationSec'] ?? json['duration']) as num?)?.toInt() ?? 0,
        thumbnailUrl: (json['thumbnailUrl'] ?? json['thumbnail']) as String? ?? '',
      );
}

class RoomMember {
  final String clientId;
  final String name;
  final bool connected;
  final bool isHost;

  const RoomMember({
    required this.clientId,
    required this.name,
    required this.connected,
    required this.isHost,
  });

  factory RoomMember.fromJson(Map<String, dynamic> json) => RoomMember(
        clientId: json['clientId'] as String? ?? '',
        name: json['name'] as String? ?? 'Listener',
        connected: json['connected'] as bool? ?? true,
        isHost: json['isHost'] as bool? ?? false,
      );
}

class RoomState {
  final String code;
  final String hostClientId;
  final TrackItem? currentTrack;
  final List<TrackItem> queue;
  final bool isPlaying;
  final double positionSec;
  final int updatedAtMs;
  final int serverTimeMs;
  final List<RoomMember> members;
  final bool hostOnlyControls;
  final bool hasPin;
  final String loopMode; // 'off' | 'track' | 'queue'
  final bool autoplay;
  // True once the host device has uploaded the current track to the server,
  // so clients can play out of the room instead of resolving YouTube.
  final bool audioReady;
  // True when the host said it cannot relay this track (e.g. it is a web
  // client), so clients should stop waiting and source audio themselves.
  final bool audioSkip;

  const RoomState({
    required this.code,
    required this.hostClientId,
    required this.currentTrack,
    required this.queue,
    required this.isPlaying,
    required this.positionSec,
    required this.updatedAtMs,
    required this.serverTimeMs,
    required this.members,
    this.hostOnlyControls = false,
    this.hasPin = false,
    this.loopMode = 'off',
    this.autoplay = false,
    this.audioReady = false,
    this.audioSkip = false,
  });

  factory RoomState.fromJson(Map<String, dynamic> json) => RoomState(
        code: json['code'] as String? ?? '',
        hostClientId: json['hostClientId'] as String? ?? '',
        currentTrack: json['currentTrack'] != null
            ? TrackItem.fromJson(Map<String, dynamic>.from(json['currentTrack'] as Map))
            : null,
        queue: (json['queue'] as List<dynamic>? ?? [])
            .map((e) => TrackItem.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        isPlaying: json['isPlaying'] as bool? ?? false,
        positionSec: ((json['positionSec'] ?? json['position']) as num?)?.toDouble() ?? 0.0,
        updatedAtMs: ((json['updatedAtMs'] ?? json['updatedAt']) as num?)?.toInt() ?? 0,
        serverTimeMs: ((json['serverTimeMs'] ?? json['serverTime']) as num?)?.toInt() ?? 0,
        members: (json['members'] as List<dynamic>? ?? [])
            .map((e) => RoomMember.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        hostOnlyControls: json['hostOnlyControls'] as bool? ?? false,
        hasPin: json['hasPin'] as bool? ?? false,
        loopMode: json['loopMode'] as String? ?? 'off',
        autoplay: json['autoplay'] as bool? ?? false,
        audioReady: json['audioReady'] as bool? ?? false,
        audioSkip: json['audioSkip'] as bool? ?? false,
      );
}
