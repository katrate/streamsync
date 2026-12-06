import 'dart:async';
import 'package:flutter/material.dart';
import '../models/track.dart';
import '../services/lyrics_service.dart';
import '../services/room_controller.dart';

class NowPlayingSheet extends StatefulWidget {
  final RoomController controller;
  final LyricsService lyricsService;

  const NowPlayingSheet({
    super.key,
    required this.controller,
    required this.lyricsService,
  });

  @override
  State<NowPlayingSheet> createState() => _NowPlayingSheetState();
}

class _NowPlayingSheetState extends State<NowPlayingSheet> {
  bool _showLyrics = false;
  double? _dragSeekSec;
  String? _lyricsTrackId;
  LyricsResult? _lyrics;
  bool _loadingLyrics = false;
  final ScrollController _lyricsScroll = ScrollController();
  final Map<int, GlobalKey> _lineKeys = {};
  int _lastActiveLine = -1;
  int _lyricsOffsetMs = 0;
  Timer? _lyricsTicker;

  @override
  void initState() {
    super.initState();
    _maybeLoadLyrics(widget.controller.roomState?.currentTrack);
    _lyricsTicker = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (mounted && _showLyrics && widget.controller.audioHandler.player.playing) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _lyricsTicker?.cancel();
    _lyricsScroll.dispose();
    super.dispose();
  }

  Future<void> _maybeLoadLyrics(TrackItem? track) async {
    if (track == null) {
      if (_lyricsTrackId != null) {
        setState(() {
          _lyricsTrackId = null;
          _lyrics = null;
          _loadingLyrics = false;
          _lastActiveLine = -1;
        });
      }
      return;
    }
    if (_lyricsTrackId == track.id) return;
    _lyricsTrackId = track.id;
    _lastActiveLine = -1;
    _lyricsOffsetMs = 0;
    _lineKeys.clear();
    setState(() {
      _loadingLyrics = true;
      _lyrics = null;
    });

    final res = await widget.lyricsService.fetchForTrack(track);
    if (!mounted || _lyricsTrackId != track.id) return;
    setState(() {
      _lyrics = res;
      _loadingLyrics = false;
    });
  }

  String _formatDuration(Duration d) {
    final totalSec = d.inSeconds;
    final hrs = totalSec ~/ 3600;
    final mins = (totalSec % 3600) ~/ 60;
    final secs = totalSec % 60;
    if (hrs > 0) {
      return '$hrs:${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
    }
    return '$mins:${secs.toString().padLeft(2, '0')}';
  }

  int _activeLyricIndex(List<LyricLine> lines, Duration pos) {
    int idx = -1;
    for (int i = 0; i < lines.length; i++) {
      if (lines[i].time <= pos) {
        idx = i;
      } else {
        break;
      }
    }
    return idx;
  }

  void _scrollToActiveLine(int idx) {
    if (idx < 0 || idx == _lastActiveLine) return;
    _lastActiveLine = idx;
    final ctx = _lineKeys[idx]?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.42,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final state = ctrl.roomState;
        final track = state?.currentTrack;
        if (track?.id != _lyricsTrackId) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _maybeLoadLyrics(track);
          });
        }

        final player = ctrl.audioHandler.player;
        final code = state?.code ?? ctrl.activeCode ?? '';

        return Scaffold(
          backgroundColor: Colors.black,
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
              child: Column(
                children: [
                  Container(
                    width: 38,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 10),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.24),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                  Row(
                    children: [
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 28, color: Colors.white),
                      ),
                      Expanded(
                        child: Column(
                          children: [
                            Text(
                              'PLAYING FROM ROOM',
                              style: TextStyle(
                                fontSize: 10,
                                letterSpacing: 1.4,
                                fontWeight: FontWeight.w600,
                                color: Colors.white.withValues(alpha: 0.55),
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              code,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () => setState(() => _showLyrics = !_showLyrics),
                        style: TextButton.styleFrom(
                          backgroundColor: _showLyrics
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.09),
                          foregroundColor: _showLyrics ? Colors.black : Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                        ),
                        icon: const Icon(Icons.lyrics_rounded, size: 16),
                        label: const Text('Lyrics', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Expanded(
                    child: _showLyrics
                        ? _buildLyricsView(ctrl, track, player.position)
                        : _buildCoverView(track),
                  ),
                  const SizedBox(height: 16),
                  if (track != null) ...[
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            track.author,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              color: Colors.white.withValues(alpha: 0.65),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],
                  StreamBuilder<Duration>(
                    stream: player.positionStream,
                    builder: (context, snapshot) {
                      final pos = snapshot.data ?? Duration.zero;
                      final dur = player.duration ??
                          (track != null && track.durationSec > 0
                              ? Duration(seconds: track.durationSec)
                              : Duration.zero);
                      final maxSec = dur.inSeconds > 0 ? dur.inSeconds.toDouble() : 1.0;
                      final currentSec = (_dragSeekSec ?? pos.inSeconds.toDouble()).clamp(0.0, maxSec);

                      return Column(
                        children: [
                          SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              trackHeight: 3.5,
                              activeTrackColor: Colors.white,
                              inactiveTrackColor: Colors.white.withValues(alpha: 0.2),
                              thumbColor: Colors.white,
                              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                            ),
                            child: Slider(
                              value: track == null ? 0.0 : currentSec,
                              min: 0.0,
                              max: maxSec,
                              onChanged: (track == null || !ctrl.canControlPlayback)
                                  ? null
                                  : (val) => setState(() => _dragSeekSec = val),
                              onChangeEnd: (track == null || !ctrl.canControlPlayback)
                                  ? null
                                  : (val) {
                                      setState(() => _dragSeekSec = null);
                                      ctrl.seekTo(val);
                                    },
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  _formatDuration(
                                    _dragSeekSec != null
                                        ? Duration(seconds: _dragSeekSec!.round())
                                        : pos,
                                  ),
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.white.withValues(alpha: 0.6),
                                  ),
                                ),
                                Text(
                                  _formatDuration(dur),
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.white.withValues(alpha: 0.6),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton(
                        onPressed: ctrl.canControlPlayback ? ctrl.toggleAutoplay : null,
                        tooltip: (state?.autoplay ?? false) ? 'Autoplay ON' : 'Autoplay OFF',
                        icon: Icon(
                          Icons.all_inclusive_rounded,
                          size: 22,
                          color: (state?.autoplay ?? false)
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.4),
                        ),
                      ),
                      IconButton(
                        onPressed: ctrl.syncNow,
                        tooltip: 'Resync with room',
                        icon: Icon(
                          Icons.sync_rounded,
                          size: 24,
                          color: Colors.white.withValues(alpha: 0.85),
                        ),
                      ),
                      Material(
                        color: (track == null || !ctrl.canControlPlayback)
                            ? Colors.white.withValues(alpha: 0.15)
                            : Colors.white,
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: (track == null || !ctrl.canControlPlayback)
                              ? null
                              : ctrl.togglePlayPause,
                          child: SizedBox(
                            width: 64,
                            height: 64,
                            child: (ctrl.isLoadingAudio && !player.playing)
                                ? const Padding(
                                    padding: EdgeInsets.all(18),
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2.5,
                                      color: Colors.black,
                                    ),
                                  )
                                : Icon(
                                    (player.playing || (state?.isPlaying ?? false))
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                    size: 34,
                                    color: Colors.black,
                                  ),
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: (track == null || !ctrl.canControlPlayback)
                            ? null
                            : ctrl.nextTrack,
                        tooltip: 'Next track',
                        icon: Icon(
                          Icons.skip_next_rounded,
                          size: 32,
                          color: (track == null || !ctrl.canControlPlayback)
                              ? Colors.white.withValues(alpha: 0.3)
                              : Colors.white,
                        ),
                      ),
                      IconButton(
                        onPressed: ctrl.canControlPlayback ? ctrl.cycleLoopMode : null,
                        tooltip: 'Loop: ${state?.loopMode ?? 'off'}',
                        icon: Icon(
                          (state?.loopMode == 'track')
                              ? Icons.repeat_one_rounded
                              : Icons.repeat_rounded,
                          size: 22,
                          color: (state?.loopMode ?? 'off') != 'off'
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.4),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildCoverView(TrackItem? track) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340, maxHeight: 340),
        child: AspectRatio(
          aspectRatio: 1,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              color: const Color(0xFF121212),
              border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
              boxShadow: [
                BoxShadow(
                  color: Colors.white.withValues(alpha: 0.06),
                  blurRadius: 36,
                  spreadRadius: 2,
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: track != null && track.thumbnailUrl.isNotEmpty
                  ? Image.network(
                      track.thumbnailUrl,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => const Icon(
                        Icons.music_note_rounded,
                        size: 72,
                        color: Color(0xFF737373),
                      ),
                    )
                  : const Icon(
                      Icons.music_note_rounded,
                      size: 72,
                      color: Color(0xFF737373),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLyricsView(RoomController ctrl, TrackItem? track, Duration pos) {
    if (track == null) {
      return Center(
        child: Text(
          'Nothing playing',
          style: TextStyle(color: Colors.white.withValues(alpha: 0.5)),
        ),
      );
    }
    if (_loadingLyrics) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
      );
    }
    final res = _lyrics;
    if (res == null || res.isEmpty) {
      return Center(
        child: Text(
          'No lyrics found for this track',
          style: TextStyle(color: Colors.white.withValues(alpha: 0.55), fontSize: 15),
        ),
      );
    }
    if (res.instrumental) {
      return Center(
        child: Text(
          'Instrumental track',
          style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 16),
        ),
      );
    }

    if (res.hasSynced) {
      final adjustedPos = pos + Duration(milliseconds: _lyricsOffsetMs);
      final activeIdx = _activeLyricIndex(res.synced, adjustedPos);
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToActiveLine(activeIdx));

      return Container(
        decoration: BoxDecoration(
          color: const Color(0xFF0D0D0D),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 8, 2),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    _lyricsOffsetMs == 0
                        ? 'Synced Lyrics'
                        : 'Offset: ${_lyricsOffsetMs > 0 ? '+' : ''}${(_lyricsOffsetMs / 1000).toStringAsFixed(1)}s',
                    style: TextStyle(fontSize: 11.5, color: Colors.white.withValues(alpha: 0.5)),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextButton(
                        onPressed: () => setState(() => _lyricsOffsetMs -= 500),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, 28),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          foregroundColor: Colors.white.withValues(alpha: 0.75),
                        ),
                        child: const Text('-0.5s', style: TextStyle(fontSize: 11.5)),
                      ),
                      TextButton(
                        onPressed: () => setState(() => _lyricsOffsetMs += 500),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, 28),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          foregroundColor: Colors.white.withValues(alpha: 0.75),
                        ),
                        child: const Text('+0.5s', style: TextStyle(fontSize: 11.5)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView.builder(
                controller: _lyricsScroll,
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 28),
                itemCount: res.synced.length,
                itemBuilder: (_, i) {
                  final line = res.synced[i];
                  final isActive = i == activeIdx;
                  final key = _lineKeys.putIfAbsent(i, () => GlobalKey());
                  return InkWell(
                    key: key,
                    onTap: ctrl.canControlPlayback
                        ? () => ctrl.seekTo(
                              ((line.time.inMilliseconds - _lyricsOffsetMs).clamp(0, 86400000)) /
                                  1000.0,
                            )
                        : null,
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                      child: AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 160),
                        style: TextStyle(
                          fontSize: isActive ? 21 : 16,
                          fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                          height: 1.35,
                          color: isActive
                              ? Colors.white
                              : Colors.white.withValues(alpha: i < activeIdx ? 0.30 : 0.48),
                          shadows: isActive
                              ? [
                                  Shadow(
                                    color: Colors.white.withValues(alpha: 0.7),
                                    blurRadius: 16,
                                  ),
                                ]
                              : null,
                        ),
                        child: Text(line.text),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0D0D0D),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 22),
        itemCount: res.plain.length,
        itemBuilder: (_, i) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Text(
            res.plain[i],
            style: TextStyle(
              fontSize: 16,
              height: 1.45,
              color: Colors.white.withValues(alpha: 0.85),
            ),
          ),
        ),
      ),
    );
  }
}
