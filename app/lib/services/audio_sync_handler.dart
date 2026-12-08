import 'dart:async';
import 'package:audio_service/audio_service.dart';
import 'package:just_audio/just_audio.dart';
import '../models/track.dart';

class AudioSyncHandler extends BaseAudioHandler with SeekHandler {
  final AudioPlayer player = AudioPlayer();

  void Function()? onRoomPlay;
  void Function()? onRoomPause;
  void Function()? onRoomNext;
  void Function(Duration pos)? onRoomSeek;
  void Function(String trackId)? onTrackEnded;

  String? _currentTrackId;
  DateTime? _openedAt;

  AudioSyncHandler() {
    player.playbackEventStream.listen(_broadcastPlaybackState);
    player.processingStateStream.listen(_onProcessingState);
  }

  /// Advances the room only on a completion that could actually be one.
  ///
  /// A platform decoder that cannot play the stream reports `completed` about
  /// a second after opening it — Windows Media Foundation without a working
  /// AAC decoder does exactly that, with `position == duration` (which is why
  /// the format picker hands Windows Opus). Treating that as the end would
  /// skip the track for the whole room, so a completion inside the first few
  /// seconds of a load is ignored; the drift ticker seeks back and resumes.
  ///
  /// The floor is safe even for a joiner who lands near the end of a track:
  /// the server's own auto-advance moves the room on regardless.
  void _onProcessingState(ProcessingState state) {
    final trackId = _currentTrackId;
    if (state != ProcessingState.completed || trackId == null) return;

    final openedAt = _openedAt;
    if (openedAt != null &&
        DateTime.now().difference(openedAt) < const Duration(seconds: 3)) {
      return;
    }
    onTrackEnded?.call(trackId);
  }

  void _broadcastPlaybackState(PlaybackEvent event) {
    final playing = player.playing;
    playbackState.add(playbackState.value.copyWith(
      controls: [
        MediaControl.pause,
        MediaControl.play,
        MediaControl.skipToNext,
      ],
      systemActions: const {
        MediaAction.seek,
        MediaAction.seekForward,
        MediaAction.seekBackward,
      },
      androidCompactActionIndices: const [0, 1],
      processingState: const {
        ProcessingState.idle: AudioProcessingState.idle,
        ProcessingState.loading: AudioProcessingState.loading,
        ProcessingState.buffering: AudioProcessingState.buffering,
        ProcessingState.ready: AudioProcessingState.ready,
        ProcessingState.completed: AudioProcessingState.completed,
      }[player.processingState]!,
      playing: playing,
      updatePosition: player.position,
      bufferedPosition: player.bufferedPosition,
      speed: player.speed,
    ));
  }

  Future<void> loadTrack(TrackItem track, String streamUrl, {Duration startPos = Duration.zero}) async {
    _currentTrackId = track.id;
    _openedAt = null;
    mediaItem.add(MediaItem(
      id: track.id,
      title: track.title,
      artist: track.author,
      duration: track.durationSec > 0 ? Duration(seconds: track.durationSec) : null,
      artUri: track.thumbnailUrl.isNotEmpty ? Uri.tryParse(track.thumbnailUrl) : null,
    ));
    await player.setUrl(streamUrl, initialPosition: startPos);
    // Measured from the moment the source is open and playable: a completion
    // arriving sooner than this cannot be a real end (see _onProcessingState).
    _openedAt = DateTime.now();
  }

  Future<void> clearTrack() async {
    _currentTrackId = null;
    _openedAt = null;
    await player.stop();
    mediaItem.add(null);
  }

  @override
  Future<void> play() async {
    if (onRoomPlay != null) {
      onRoomPlay!();
    } else {
      await player.play();
    }
  }

  @override
  Future<void> pause() async {
    if (onRoomPause != null) {
      onRoomPause!();
    } else {
      await player.pause();
    }
  }

  @override
  Future<void> skipToNext() async {
    onRoomNext?.call();
  }

  @override
  Future<void> seek(Duration position) async {
    if (onRoomSeek != null) {
      onRoomSeek!(position);
    } else {
      await player.seek(position);
    }
  }

  Future<void> localPlay() => player.play();
  Future<void> localPause() => player.pause();
  Future<void> localSeek(Duration pos) => player.seek(pos);

  /// Resume only when there is genuinely something to play — never restart a
  /// track that has already run to completion.
  Future<void> ensurePlaying() async {
    final state = player.processingState;
    if (state == ProcessingState.ready || state == ProcessingState.buffering) {
      await player.play();
    }
  }

  /// Nudge the playback rate to creep back into sync without an audible seek.
  Future<void> setRate(double rate) => player.setSpeed(rate);
}
