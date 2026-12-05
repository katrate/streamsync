import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/track.dart';
import '../services/room_controller.dart';

class RoomScreen extends StatefulWidget {
  final RoomController controller;
  const RoomScreen({super.key, required this.controller});

  @override
  State<RoomScreen> createState() => _RoomScreenState();
}

class _RoomScreenState extends State<RoomScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final TextEditingController _searchController = TextEditingController();
  double? _dragSeekSec;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    _searchController.dispose();
    super.dispose();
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

  void _copyRoomCode(String code) {
    Clipboard.setData(ClipboardData(text: code));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Room code "$code" copied'),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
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
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(notice),
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 2),
          ),
        );
      });
    }

    final state = ctrl.roomState;
    final code = state?.code ?? ctrl.activeCode ?? '------';
    final members = state?.members ?? [];
    final queue = state?.queue ?? [];
    final isWide = MediaQuery.of(context).size.width >= 860;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFF131722),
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
            InkWell(
              onTap: () => _copyRoomCode(code),
              borderRadius: BorderRadius.circular(999),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xFF1B2131),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'ROOM ',
                      style: TextStyle(fontSize: 11, color: Color(0xFF94A0B8)),
                    ),
                    Text(
                      code,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(width: 6),
                    const Icon(Icons.copy_rounded, size: 14, color: Color(0xFF94A0B8)),
                  ],
                ),
              ),
            ),
          ],
        ),
        actions: [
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
                indicatorColor: const Color(0xFF6366F1),
                tabs: [
                  const Tab(text: 'Search'),
                  Tab(text: queue.isEmpty ? 'Queue' : 'Queue (${queue.length})'),
                  Tab(text: 'People (${members.length})'),
                ],
              ),
      ),
      body: Column(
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
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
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
    return ListView.separated(
      padding: const EdgeInsets.all(14),
      itemCount: queue.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (_, i) {
        final track = queue[i];
        return Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: const Color(0xFF131722),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
          ),
          child: Row(
            children: [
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
                    color: const Color(0xFF1B2131),
                    child: const Icon(Icons.music_note, size: 20),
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
                      style: const TextStyle(color: Color(0xFF94A0B8), fontSize: 12),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: () => ctrl.removeFromQueue(i),
                icon: const Icon(Icons.close_rounded, size: 18, color: Color(0xFF94A0B8)),
              ),
            ],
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

  Widget _buildPlayerBar(RoomController ctrl, RoomState? state) {
    final track = state?.currentTrack;
    final player = ctrl.audioHandler.player;

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF131722),
        border: Border(top: BorderSide(color: Colors.white.withValues(alpha: 0.08))),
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
                      onChanged: track == null
                          ? null
                          : (val) => setState(() => _dragSeekSec = val),
                      onChangeEnd: track == null
                          ? null
                          : (val) {
                              setState(() => _dragSeekSec = null);
                              ctrl.seekTo(val);
                            },
                    ),
                  ),
                  Row(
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
                              style: const TextStyle(color: Color(0xFF94A0B8), fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: ctrl.syncNow,
                        tooltip: 'Resync with room',
                        icon: const Icon(Icons.sync_rounded, size: 20),
                      ),
                      const SizedBox(width: 2),
                      Material(
                        color: track == null
                            ? const Color(0xFF1B2131)
                            : const Color(0xFF6366F1),
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: track == null ? null : ctrl.togglePlayPause,
                          child: SizedBox(
                            width: 44,
                            height: 44,
                            child: (ctrl.isLoadingAudio && !player.playing)
                                ? const Padding(
                                    padding: EdgeInsets.all(12),
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : Icon(
                                    (player.playing || (state?.isPlaying ?? false))
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                    color: Colors.white,
                                  ),
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: track == null ? null : ctrl.nextTrack,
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
  final VoidCallback onPlay;
  final VoidCallback onQueue;

  const _TrackCard({
    required this.track,
    required this.onPlay,
    required this.onQueue,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: const Color(0xFF131722),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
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
            onPressed: onPlay,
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
