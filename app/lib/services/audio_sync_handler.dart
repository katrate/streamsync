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

  AudioSyncHandler() {
    player.playbackEventStream.listen(_broadcastPlaybackState);
    player.processingStateStream.listen((state) {
      if (state == ProcessingState.completed && _currentTrackId != null) {
        onTrackEnded?.call(_currentTrackId!);
      }
    });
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
    mediaItem.add(MediaItem(
      id: track.id,
      title: track.title,
      artist: track.author,
      duration: track.durationSec > 0 ? Duration(seconds: track.durationSec) : null,
      artUri: track.thumbnailUrl.isNotEmpty ? Uri.tryParse(track.thumbnailUrl) : null,
    ));
    await player.setUrl(streamUrl, initialPosition: startPos);
  }

  Future<void> clearTrack() async {
    _currentTrackId = null;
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
