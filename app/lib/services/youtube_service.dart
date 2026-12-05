import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import '../models/track.dart';

class _CachedStream {
  final String url;
  final DateTime expiresAt;
  _CachedStream(this.url, this.expiresAt);
}

class YouTubeService {
  final YoutubeExplode _yt = YoutubeExplode();
  final Map<String, _CachedStream> _cache = {};

  Future<List<TrackItem>> search(String query) async {
    final q = query.trim();
    if (q.isEmpty) return [];

    final results = await _yt.search.search(q);
    return results.take(12).map((video) {
      return TrackItem(
        id: video.id.value,
        title: video.title,
        author: video.author,
        durationSec: video.duration?.inSeconds ?? 0,
        thumbnailUrl: video.thumbnails.highResUrl,
      );
    }).toList();
  }

  Future<String> resolveAudioUrl(String videoId) async {
    final cached = _cache[videoId];
    if (cached != null && cached.expiresAt.isAfter(DateTime.now())) {
      return cached.url;
    }

    final manifest = await _yt.videos.streamsClient.getManifest(videoId);
    final audioStreams = manifest.audioOnly;
    if (audioStreams.isEmpty) {
      throw Exception('No playable audio stream found for $videoId');
    }

    // Prefer mp4/m4a for universal iOS & Android compatibility
    final mp4Streams = audioStreams.where(
      (s) => s.container.name.toLowerCase().contains('mp4') ||
          s.container.name.toLowerCase().contains('m4a'),
    );
    final chosen = mp4Streams.isNotEmpty
        ? mp4Streams.withHighestBitrate()
        : audioStreams.withHighestBitrate();

    final url = chosen.url.toString();
    _cache[videoId] = _CachedStream(
      url,
      DateTime.now().add(const Duration(hours: 2)),
    );
    return url;
  }

  void dispose() {
    _yt.close();
  }
}
