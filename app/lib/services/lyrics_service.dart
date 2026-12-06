import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/track.dart';

class LyricLine {
  final Duration time;
  final String text;
  const LyricLine(this.time, this.text);
}

class LyricsResult {
  final List<LyricLine> synced;
  final List<String> plain;
  final bool instrumental;

  const LyricsResult({
    this.synced = const [],
    this.plain = const [],
    this.instrumental = false,
  });

  bool get hasSynced => synced.isNotEmpty;
  bool get hasPlain => plain.isNotEmpty;
  bool get isEmpty => !hasSynced && !hasPlain && !instrumental;
}

class LyricsService {
  final Map<String, LyricsResult> _cache = {};

  static String _cleanQueryPart(String raw) {
    return raw
        .replaceAll(RegExp(r'\s*[\(\[](official|lyrics?|audio|music\s*video|hd|4k|hq|visualizer|explicit|clean|live|remix|prod\.?[^\)\]]*)[\)\]]', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s*-\s*Topic$', caseSensitive: false), '')
        .replaceAll(RegExp(r'\b(VEVO|Official)\b', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static ({String artist, String title}) _extractArtistAndTitle(TrackItem track) {
    final cleanedTitle = _cleanQueryPart(track.title);
    final cleanedAuthor = _cleanQueryPart(track.author);

    final dashIdx = cleanedTitle.indexOf(' - ');
    if (dashIdx > 0 && dashIdx < cleanedTitle.length - 3) {
      return (
        artist: cleanedTitle.substring(0, dashIdx).trim(),
        title: cleanedTitle.substring(dashIdx + 3).trim(),
      );
    }
    return (artist: cleanedAuthor, title: cleanedTitle);
  }

  static List<LyricLine> parseLrc(String lrc) {
    final lines = <LyricLine>[];
    final tagPattern = RegExp(r'\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]');
    for (final rawLine in lrc.split('\n')) {
      final matches = tagPattern.allMatches(rawLine).toList();
      if (matches.isEmpty) continue;
      final text = rawLine.replaceAll(tagPattern, '').trim();
      if (text.isEmpty) continue;
      for (final m in matches) {
        final mins = int.tryParse(m.group(1) ?? '0') ?? 0;
        final secs = int.tryParse(m.group(2) ?? '0') ?? 0;
        final fracRaw = m.group(3) ?? '0';
        final ms = fracRaw.length == 2
            ? (int.tryParse(fracRaw) ?? 0) * 10
            : (fracRaw.length == 1
                ? (int.tryParse(fracRaw) ?? 0) * 100
                : int.tryParse(fracRaw.padRight(3, '0').substring(0, 3)) ?? 0);
        lines.add(LyricLine(Duration(minutes: mins, seconds: secs, milliseconds: ms), text));
      }
    }
    lines.sort((a, b) => a.time.compareTo(b.time));
    return lines;
  }

  LyricsResult _fromJson(Map<String, dynamic> json) {
    final instrumental = json['instrumental'] as bool? ?? false;
    final syncedRaw = (json['syncedLyrics'] as String? ?? '').trim();
    final plainRaw = (json['plainLyrics'] as String? ?? '').trim();

    final synced = syncedRaw.isNotEmpty ? parseLrc(syncedRaw) : <LyricLine>[];
    final plain = plainRaw.isNotEmpty
        ? plainRaw.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList()
        : <String>[];

    return LyricsResult(synced: synced, plain: plain, instrumental: instrumental);
  }

  Future<LyricsResult> fetchForTrack(TrackItem track) async {
    final cached = _cache[track.id];
    if (cached != null) return cached;

    final parsed = _extractArtistAndTitle(track);
    const headers = {'User-Agent': 'StreamSync/1.6 (https://github.com/katrate/streamsync)'};

    // 1. Exact match endpoint
    if (parsed.artist.isNotEmpty && parsed.title.isNotEmpty) {
      try {
        final uri = Uri.https('lrclib.net', '/api/get', {
          'artist_name': parsed.artist,
          'track_name': parsed.title,
          if (track.durationSec > 0) 'duration': '${track.durationSec}',
        });
        final res = await http.get(uri, headers: headers).timeout(const Duration(seconds: 8));
        if (res.statusCode == 200) {
          final result = _fromJson(jsonDecode(res.body) as Map<String, dynamic>);
          if (!result.isEmpty) {
            _cache[track.id] = result;
            return result;
          }
        }
      } catch (_) {}
    }

    // 2. Fallback search endpoint
    try {
      final q = '${parsed.artist} ${parsed.title}'.trim();
      final uri = Uri.https('lrclib.net', '/api/search', {'q': q});
      final res = await http.get(uri, headers: headers).timeout(const Duration(seconds: 8));
      if (res.statusCode == 200) {
        final list = jsonDecode(res.body) as List<dynamic>;
        if (list.isNotEmpty) {
          // Prefer syncedLyrics with the closest duration match to the playing track.
          Map<String, dynamic>? best;
          int bestScore = 1 << 30;
          for (final item in list) {
            if (item is Map<String, dynamic>) {
              final hasSynced = (item['syncedLyrics'] as String? ?? '').trim().isNotEmpty;
              final itemDur = (item['duration'] as num?)?.round() ?? 0;
              final durDiff = (track.durationSec > 0 && itemDur > 0)
                  ? (itemDur - track.durationSec).abs()
                  : 30;
              final score = (hasSynced ? 0 : 10000) + durDiff;
              if (score < bestScore) {
                bestScore = score;
                best = item;
              }
            }
          }
          if (best != null) {
            final result = _fromJson(best);
            _cache[track.id] = result;
            return result;
          }
        }
      }
    } catch (_) {}

    const empty = LyricsResult();
    _cache[track.id] = empty;
    return empty;
  }
}
