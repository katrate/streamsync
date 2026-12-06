import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/track.dart';

class _CachedStream {
  final String url;
  final DateTime expiresAt;
  _CachedStream(this.url, this.expiresAt);
}

/// Client-side YouTube access via the InnerTube API — no cookies, no server.
///
/// Search uses the WEB InnerTube client; stream resolution uses the IOS
/// InnerTube client, which returns direct (unciphered) stream URLs and does
/// not require a PoToken. This is the same device-side approach used by
/// apps like Obsidian Music / SimpMusic: the request goes out from the
/// user's own IP, so YouTube serves it normally.
class YouTubeService {
  static const _searchEndpoint =
      'https://www.youtube.com/youtubei/v1/search'
      '?key=AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8&prettyPrint=false';
  static const _playerEndpoint =
      'https://www.youtube.com/youtubei/v1/player'
      '?key=AIzaSyB-63vPrdThhKuerbB2N_l7Kwwcxj6yUAc&prettyPrint=false';

  static const _webClientVersion = '2.20261203.03.00';
  static const _browserUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  static const _iosUa =
      'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)';

  static const _timeout = Duration(seconds: 25);
  static const _cacheTtl = Duration(hours: 2);

  final Map<String, _CachedStream> _cache = {};

  /// Search YouTube via InnerTube (WEB client). Returns up to 12 tracks.
  Future<List<TrackItem>> search(String query) async {
    final q = query.trim();
    if (q.isEmpty) return [];

    final body = jsonEncode({
      'context': {
        'client': {
          'clientName': 'WEB',
          'clientVersion': _webClientVersion,
          'hl': 'en',
          'gl': 'US',
        },
      },
      'query': q,
    });

    final res = await http
        .post(
          Uri.parse(_searchEndpoint),
          headers: {
            'Content-Type': 'application/json',
            'User-Agent': _browserUa,
            'X-Youtube-Client-Name': '1',
            'X-Youtube-Client-Version': _webClientVersion,
          },
          body: body,
        )
        .timeout(_timeout);
    if (res.statusCode != 200) {
      throw Exception('YouTube search returned HTTP ${res.statusCode}');
    }

    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final renderers = <Map<String, dynamic>>[];
    _collectVideoRenderers(data, renderers);

    final seen = <String>{};
    final results = <TrackItem>[];
    for (final v in renderers) {
      final id = v['videoId'] as String?;
      if (id == null || id.isEmpty || !seen.add(id)) continue;
      results.add(
        TrackItem(
          id: id,
          title: _text(v['title']) ?? 'Untitled',
          author: _text(v['longBylineText']) ??
              _text(v['ownerText']) ??
              _text(v['shortBylineText']) ??
              'YouTube',
          durationSec: _parseDuration(_durationText(v)),
          thumbnailUrl: _thumbnailUrl(v),
        ),
      );
      if (results.length >= 12) break;
    }
    return results;
  }

  /// Resolve a direct, playable audio stream URL for [videoId].
  ///
  /// Uses the IOS InnerTube client: it needs no signature deciphering and no
  /// PoToken, and prefers m4a (audio/mp4) for maximum player compatibility.
  Future<String> resolveAudioUrl(String videoId) async {
    final cached = _cache[videoId];
    if (cached != null && cached.expiresAt.isAfter(DateTime.now())) {
      return cached.url;
    }

    final body = jsonEncode({
      'context': {
        'client': {
          'clientName': 'IOS',
          'clientVersion': '20.10.4',
          'deviceMake': 'Apple',
          'deviceModel': 'iPhone16,2',
          'userAgent': _iosUa,
          'hl': 'en',
          'platform': 'MOBILE',
          'osName': 'IOS',
          'osVersion': '18.1.0.22B83',
          'timeZone': 'UTC',
          'gl': 'US',
          'utcOffsetMinutes': 0,
        },
      },
      'videoId': videoId,
      'contentCheckOk': true,
      'racyCheckOk': true,
    });

    final res = await http
        .post(
          Uri.parse(_playerEndpoint),
          headers: {
            'Content-Type': 'application/json',
            'User-Agent': _iosUa,
            'X-Youtube-Client-Name': '5',
            'X-Youtube-Client-Version': '20.10.4',
          },
          body: body,
        )
        .timeout(_timeout);
    if (res.statusCode != 200) {
      throw Exception('YouTube player returned HTTP ${res.statusCode}');
    }

    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final playability = data['playabilityStatus'] as Map<String, dynamic>?;
    if (playability?['status'] != 'OK') {
      final reason = playability?['reason'] as String?;
      throw Exception(
        reason != null ? 'Video unavailable: $reason' : 'Video unavailable',
      );
    }

    final streaming = data['streamingData'] as Map<String, dynamic>?;
    final formats = <Map<String, dynamic>>[];
    for (final key in const ['adaptiveFormats', 'formats']) {
      final list = streaming?[key];
      if (list is List) {
        for (final f in list) {
          if (f is Map) formats.add(Map<String, dynamic>.from(f));
        }
      }
    }

    final audio = formats
        .where((f) =>
            (f['mimeType'] as String? ?? '').startsWith('audio/') &&
            f['url'] is String)
        .toList();
    if (audio.isEmpty) {
      throw Exception('No playable audio stream found for $videoId');
    }

    // Prefer mp4/m4a for universal iOS & Android compatibility
    final mp4 = audio
        .where((f) => (f['mimeType'] as String? ?? '').startsWith('audio/mp4'))
        .toList();
    final pool = mp4.isNotEmpty ? mp4 : audio;
    pool.sort((a, b) => ((b['bitrate'] as num?) ?? 0)
        .compareTo((a['bitrate'] as num?) ?? 0));
    final url = pool.first['url'] as String;

    _cache[videoId] = _CachedStream(
      url,
      DateTime.now().add(_cacheTtl),
    );
    return url;
  }

  void dispose() {
    _cache.clear();
  }

  // --- InnerTube response parsing ---

  /// Recursively collect every `videoRenderer` node in the response.
  static void _collectVideoRenderers(
    dynamic node,
    List<Map<String, dynamic>> out,
  ) {
    if (node is Map) {
      final vr = node['videoRenderer'];
      if (vr is Map) out.add(Map<String, dynamic>.from(vr));
      for (final value in node.values) {
        if (value is Map || value is List) _collectVideoRenderers(value, out);
      }
    } else if (node is List) {
      for (final value in node) {
        if (value is Map || value is List) _collectVideoRenderers(value, out);
      }
    }
  }

  /// Extract text from a InnerTube `runs`/`simpleText` node.
  static String? _text(dynamic node) {
    if (node is! Map) return null;
    final runs = node['runs'];
    if (runs is List) {
      final buf = StringBuffer();
      for (final r in runs) {
        if (r is Map && r['text'] is String) buf.write(r['text']);
      }
      if (buf.isNotEmpty) return buf.toString();
    }
    final simple = node['simpleText'];
    if (simple is String && simple.isNotEmpty) return simple;
    return null;
  }

  /// Duration text from `lengthText`, falling back to thumbnail overlays.
  static String? _durationText(Map<String, dynamic> v) {
    final direct = _text(v['lengthText']);
    if (direct != null) return direct;
    final overlays = v['thumbnailOverlays'];
    if (overlays is List) {
      for (final o in overlays) {
        if (o is! Map) continue;
        final t = o['thumbnailOverlayTimeStatusViewModel'];
        if (t is! Map) continue;
        final text = t['text'];
        final s = text is Map
            ? (text['simpleText'] ?? text['content'])
            : text;
        if (s is String && s.isNotEmpty) return s;
      }
    }
    return null;
  }

  /// Parse `3:45` / `1:02:03` into seconds. Returns 0 for LIVE/unknown.
  static int _parseDuration(String? text) {
    if (text == null || text.isEmpty) return 0;
    var seconds = 0;
    for (final part in text.split(':')) {
      final v = int.tryParse(part.trim());
      if (v == null) return 0;
      seconds = seconds * 60 + v;
    }
    return seconds;
  }

  /// Largest available thumbnail URL.
  static String _thumbnailUrl(Map<String, dynamic> v) {
    final thumb = v['thumbnail'];
    if (thumb is Map) {
      final list = thumb['thumbnails'];
      if (list is List && list.isNotEmpty) {
        final last = list.last;
        if (last is Map && last['url'] is String) return last['url'] as String;
      }
    }
    return '';
  }
}
