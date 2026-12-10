import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../models/track.dart';
import '../services/lyrics_service.dart';
import '../services/room_controller.dart';
import 'now_playing_sheet.dart';

class RoomScreen extends StatefulWidget {
  final RoomController controller;
  const RoomScreen({super.key, required this.controller});

  @override
  State<RoomScreen> createState() => _RoomScreenState();
}

class _RoomScreenState extends State<RoomScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final TextEditingController _searchController = TextEditingController();
  final LyricsService _lyricsService = LyricsService();
  double? _dragSeekSec;
  String? _toastText;
  Timer? _toastTimer;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    _tabController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _showTopToast(String message) {
    _toastTimer?.cancel();
    setState(() => _toastText = message);
    _toastTimer = Timer(const Duration(milliseconds: 2400), () {
      if (mounted) setState(() => _toastText = null);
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

  void _copyText(String text, String label) {
    Clipboard.setData(ClipboardData(text: text));
    _showTopToast(label);
  }

  void _showShareDialog(RoomController ctrl, String code, bool hasPin) {
    final invite = ctrl.inviteUrl;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF131722),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            const Text('Invite Friends', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            if (hasPin) ...[
              const SizedBox(width: 8),
              const Icon(Icons.lock_rounded, size: 16, color: Color(0xFF94A0B8)),
            ],
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
              ),
              child: QrImageView(
                data: invite.isNotEmpty ? invite : code,
                version: QrVersions.auto,
                size: 180,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              code,
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                letterSpacing: 3,
              ),
            ),
            if (hasPin)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text(
                  'PIN protected room',
                  style: TextStyle(fontSize: 12, color: Color(0xFF94A0B8)),
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              _copyText(code, 'Room code "$code" copied');
              Navigator.of(ctx).pop();
            },
            child: const Text('Copy Code'),
          ),
          if (invite != code && invite.isNotEmpty)
            ElevatedButton(
              onPressed: () {
                _copyText(invite, 'Invite link copied');
                Navigator.of(ctx).pop();
              },
              child: const Text('Copy Link'),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final notice = ctrl.notice;
    if (notice != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ctrl.clearNotice();
        _showTopToast(notice);
      });
    }

    final state = ctrl.roomState;
    final code = state?.code ?? ctrl.activeCode ?? '------';
    final members = state?.members ?? [];
    final queue = state?.queue ?? [];
    final isWide = MediaQuery.of(context).size.width >= 860;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFF000000),
        elevation: 0,
        titleSpacing: 12,
        title: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: ctrl.isConnected ? const Color(0xFF22C55E) : const Color(0xFFF59E0B),
              ),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: InkWell(
                onTap: () => _showShareDialog(ctrl, code, state?.hasPin ?? false),
                borderRadius: BorderRadius.circular(999),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xFF141414),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (state?.hasPin ?? false) ...[
                          const Icon(Icons.lock_rounded, size: 12, color: Color(0xFF94A0B8)),
                          const SizedBox(width: 4),
                        ],
                        const Text(
                          'ROOM ',
                          style: TextStyle(fontSize: 11, color: Color(0xFF94A0B8)),
                        ),
                        Text(
                          code,
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(width: 6),
                        const Icon(Icons.qr_code_rounded, size: 15, color: Color(0xFF94A0B8)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        actions: [
          if (ctrl.isHost)
            IconButton(
              onPressed: () => ctrl.setHostOnlyControls(!(state?.hostOnlyControls ?? false)),
              tooltip: (state?.hostOnlyControls ?? false)
                  ? 'Host-only lock ON (tap to unlock)'
                  : 'Lock playback to host only',
              icon: Icon(
                (state?.hostOnlyControls ?? false)
                    ? Icons.lock_rounded
                    : Icons.lock_open_rounded,
                size: 19,
                color: (state?.hostOnlyControls ?? false)
                    ? Colors.white
                    : const Color(0xFF737373),
              ),
            )
          else if (state?.hostOnlyControls ?? false)
            const Padding(
              padding: EdgeInsets.only(right: 6),
              child: Tooltip(
                message: 'Host locked playback controls',
                child: Icon(Icons.lock_rounded, size: 17, color: Color(0xFFF59E0B)),
              ),
            ),
          Center(
            child: Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Text(
                ctrl.isConnected ? '${members.length} in room' : 'Reconnecting...',
                style: TextStyle(
                  fontSize: 12,
                  color: ctrl.isConnected ? const Color(0xFF94A0B8) : const Color(0xFFF59E0B),
                ),
              ),
            ),
          ),
          TextButton(
            onPressed: ctrl.leaveRoom,
            child: const Text('Leave', style: TextStyle(color: Color(0xFF94A0B8))),
          ),
        ],
        bottom: isWide
            ? null
            : TabBar(
                controller: _tabController,
                indicatorColor: Colors.white,
                labelColor: Colors.white,
                unselectedLabelColor: const Color(0xFF737373),
                tabs: [
                  const Tab(text: 'Search'),
                  Tab(text: queue.isEmpty ? 'Queue' : 'Queue (${queue.length})'),
                  Tab(text: 'People (${members.length})'),
                ],
              ),
      ),
      body: Stack(
        children: [
          Column(
            children: [
              Expanded(
                child: isWide
                    ? Row(
                        children: [
                          Expanded(flex: 3, child: _buildSearchTab(ctrl)),
                          VerticalDivider(width: 1, color: Colors.white.withValues(alpha: 0.08)),
                          Expanded(
                            flex: 2,
                            child: Column(
                              children: [
                                Expanded(child: _buildQueueTab(ctrl, queue)),
                                Divider(height: 1, color: Colors.white.withValues(alpha: 0.08)),
                                Expanded(child: _buildPeopleTab(ctrl, members)),
                              ],
                            ),
                          ),
                        ],
                      )
                    : TabBarView(
                        controller: _tabController,
                        children: [
                          _buildSearchTab(ctrl),
                          _buildQueueTab(ctrl, queue),
                          _buildPeopleTab(ctrl, members),
                        ],
                      ),
              ),
              _buildPlayerBar(ctrl, state),
            ],
          ),
          Positioned(
            top: 10,
            left: 16,
            right: 16,
            child: IgnorePointer(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                child: _toastText == null
                    ? const SizedBox.shrink()
                    : Center(
                        key: ValueKey(_toastText),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1B2131).withValues(alpha: 0.95),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.35),
                                blurRadius: 12,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                          child: Text(
                            _toastText!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                          ),
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchTab(RoomController ctrl) {
    return Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchController,
                  textInputAction: TextInputAction.search,
                  decoration: const InputDecoration(
                    hintText: 'Search songs or artists...',
                    prefixIcon: Icon(Icons.search_rounded),
                  ),
                  onSubmitted: (q) => ctrl.search(q),
                ),
              ),
              const SizedBox(width: 8),
              ElevatedButton(
                onPressed: ctrl.isSearching ? null : () => ctrl.search(_searchController.text),
                style: ElevatedButton.styleFrom(minimumSize: const Size(82, 48)),
                child: ctrl.isSearching
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
                      )
                    : const Text('Search'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (ctrl.searchError != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(ctrl.searchError!, style: const TextStyle(color: Color(0xFFFCA5A5))),
            ),
          Expanded(
            child: ctrl.searchResults.isEmpty
                ? Center(
                    child: Text(
                      ctrl.isSearching
                          ? 'Searching...'
                          : 'Search for any song to play together',
                      style: const TextStyle(color: Color(0xFF94A0B8)),
                    ),
                  )
                : ListView.separated(
                    itemCount: ctrl.searchResults.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, i) {
                      final track = ctrl.searchResults[i];
                      return _TrackCard(
                        track: track,
                        canPlayNow: ctrl.canControlPlayback,
                        onPlay: () => ctrl.playTrack(track),
                        onQueue: () => ctrl.addToQueue(track),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildQueueTab(RoomController ctrl, List<TrackItem> queue) {
    if (queue.isEmpty) {
      return const Center(
        child: Text(
          'Queue is empty.\nAdd songs from Search!',
          textAlign: TextAlign.center,
          style: TextStyle(color: Color(0xFF94A0B8)),
        ),
      );
    }
    return ReorderableListView.builder(
      padding: const EdgeInsets.all(14),
      itemCount: queue.length,
      buildDefaultDragHandles: false,
      onReorder: (oldIndex, newIndex) {
        if (!ctrl.canControlPlayback) return;
        ctrl.reorderQueue(oldIndex, newIndex);
      },
      itemBuilder: (_, i) {
        final track = queue[i];
        return Container(
          key: ValueKey('${track.id}_$i'),
          margin: const EdgeInsets.only(bottom: 8),
          decoration: BoxDecoration(
            color: const Color(0xFF0D0D0D),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: ctrl.canControlPlayback ? () => ctrl.playFromQueue(i) : null,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  if (ctrl.canControlPlayback)
                    ReorderableDragStartListener(
                      index: i,
                      child: const Padding(
                        padding: EdgeInsets.only(right: 8, left: 2),
                        child: Icon(Icons.drag_handle_rounded, size: 20, color: Color(0xFF737373)),
                      ),
                    ),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.network(
                      track.thumbnailUrl,
                      width: 44,
                      height: 44,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Container(
                        width: 44,
                        height: 44,
                        color: const Color(0xFF141414),
                        child: const Icon(Icons.music_note, size: 20, color: Color(0xFF737373)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                        ),
                        Text(
                          '${track.author} • ${track.durationText}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Color(0xFFA3A3A3), fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  if (ctrl.canControlPlayback)
                    IconButton(
                      onPressed: () => ctrl.removeFromQueue(i),
                      icon: const Icon(Icons.close_rounded, size: 18, color: Color(0xFF737373)),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPeopleTab(RoomController ctrl, List<RoomMember> members) {
    return ListView.separated(
      padding: const EdgeInsets.all(14),
      itemCount: members.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (_, i) {
        final m = members[i];
        final isMe = m.clientId == (ctrl.selfPublicId ?? ctrl.clientId);
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: const Color(0xFF131722),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
          ),
          child: Row(
            children: [
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: m.connected ? const Color(0xFF22C55E) : const Color(0xFFF59E0B),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '${m.name}${isMe ? ' (You)' : ''}',
                  style: const TextStyle(fontWeight: FontWeight.w500),
                ),
              ),
              Text(
                !m.connected
                    ? 'Away / Screen off'
                    : (m.isHost ? 'Host' : 'Listening'),
                style: const TextStyle(fontSize: 12, color: Color(0xFF94A0B8)),
              ),
            ],
          ),
        );
      },
    );
  }

  void _openNowPlaying(RoomController ctrl) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.black,
      builder: (_) => NowPlayingSheet(
        controller: ctrl,
        lyricsService: _lyricsService,
      ),
    );
  }

  Widget _buildPlayerBar(RoomController ctrl, RoomState? state) {
    final track = state?.currentTrack;
    final player = ctrl.audioHandler.player;

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0A0A0A),
        border: Border(top: BorderSide(color: Colors.white.withValues(alpha: 0.1))),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
          child: StreamBuilder<Duration>(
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
                mainAxisSize: MainAxisSize.min,
                children: [
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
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
                  Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          onTap: track == null ? null : () => _openNowPlaying(ctrl),
                          borderRadius: BorderRadius.circular(10),
                          child: Row(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: track != null && track.thumbnailUrl.isNotEmpty
                                    ? Image.network(
                                        track.thumbnailUrl,
                                        width: 46,
                                        height: 46,
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, _, _) => _placeholderArt(),
                                      )
                                    : _placeholderArt(),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      track?.title ?? 'Nothing playing',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                                    ),
                                    Text(
                                      (ctrl.isLoadingAudio && !player.playing)
                                          ? 'Loading stream...'
                                          : (track != null
                                              ? '${_formatDuration(pos)} / ${_formatDuration(dur)} • ${track.author}'
                                              : 'Search a song to start'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(color: Color(0xFFA3A3A3), fontSize: 12),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: ctrl.canControlPlayback ? ctrl.toggleAutoplay : null,
                        tooltip: (state?.autoplay ?? false) ? 'Autoplay ON' : 'Autoplay OFF',
                        icon: Icon(
                          Icons.all_inclusive_rounded,
                          size: 19,
                          color: (state?.autoplay ?? false)
                              ? Colors.white
                              : const Color(0xFF737373),
                        ),
                      ),
                      IconButton(
                        onPressed: ctrl.canControlPlayback ? ctrl.cycleLoopMode : null,
                        tooltip: 'Loop: ${state?.loopMode ?? 'off'}',
                        icon: Icon(
                          (state?.loopMode == 'track')
                              ? Icons.repeat_one_rounded
                              : Icons.repeat_rounded,
                          size: 19,
                          color: (state?.loopMode ?? 'off') != 'off'
                              ? Colors.white
                              : const Color(0xFF737373),
                        ),
                      ),
                      IconButton(
                        onPressed: ctrl.syncNow,
                        tooltip: 'Resync with room',
                        icon: const Icon(Icons.sync_rounded, size: 19),
                      ),
                      const SizedBox(width: 2),
                      Material(
                        color: (track == null || !ctrl.canControlPlayback)
                            ? const Color(0xFF1C1C1C)
                            : Colors.white,
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: (track == null || !ctrl.canControlPlayback) ? null : ctrl.togglePlayPause,
                          child: SizedBox(
                            width: 44,
                            height: 44,
                            child: (ctrl.isLoadingAudio && !player.playing)
                                ? const Padding(
                                    padding: EdgeInsets.all(12),
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.black,
                                    ),
                                  )
                                : Icon(
                                    (player.playing || (state?.isPlaying ?? false))
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                    color: (track == null || !ctrl.canControlPlayback)
                                        ? const Color(0xFF737373)
                                        : Colors.black,
                                  ),
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: (track == null || !ctrl.canControlPlayback) ? null : ctrl.nextTrack,
                        tooltip: 'Next track',
                        icon: const Icon(Icons.skip_next_rounded, size: 24),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _placeholderArt() {
    return Container(
      width: 46,
      height: 46,
      color: const Color(0xFF1B2131),
      child: const Icon(Icons.music_note_rounded, color: Color(0xFF94A0B8)),
    );
  }
}

class _TrackCard extends StatelessWidget {
  final TrackItem track;
  final bool canPlayNow;
  final VoidCallback onPlay;
  final VoidCallback onQueue;

  const _TrackCard({
    required this.track,
    required this.canPlayNow,
    required this.onPlay,
    required this.onQueue,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: const Color(0xFF0D0D0D),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.network(
              track.thumbnailUrl,
              width: 54,
              height: 54,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Container(
                width: 54,
                height: 54,
                color: const Color(0xFF1B2131),
                child: const Icon(Icons.music_note),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                ),
                const SizedBox(height: 2),
                Text(
                  '${track.author} • ${track.durationText}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Color(0xFF94A0B8), fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          ElevatedButton(
            onPressed: canPlayNow ? onPlay : null,
            style: ElevatedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              minimumSize: const Size(0, 36),
            ),
            child: const Text('Play', style: TextStyle(fontSize: 12)),
          ),
          const SizedBox(width: 6),
          OutlinedButton(
            onPressed: onQueue,
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              minimumSize: const Size(0, 36),
              side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
            ),
            child: const Text('+ Queue', style: TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }
}
