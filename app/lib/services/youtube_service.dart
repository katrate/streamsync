import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/track.dart';

class _CachedStream {
  final String url;
  final DateTime expiresAt;
  _CachedStream(this.url, this.expiresAt);
}

/// Client-side YouTube access via the InnerTube API — no cookies, no server.
///
/// Search uses the WEB InnerTube client; stream resolution uses the VISIONOS
/// InnerTube client. VISIONOS returns direct (unciphered) stream URLs that are
/// *not* subject to the GVS proof-of-origin byte-range restriction — the IOS
/// client's URLs only serve the first ~70s of media, which makes Windows
/// (Media Foundation) stall at 0:00. VISIONOS needs a `visitorData` identity
/// to pass the bot check; one is normally carried by the search response we
/// already make, or echoed back by the player response itself, with a page
/// load used only as a last resort.
///
/// The request goes out from the user's own IP, so YouTube serves it normally.
class YouTubeService {
  static const _musicSearchEndpoint =
      'https://music.youtube.com/youtubei/v1/search'
      '?key=AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8&prettyPrint=false';
  static const _searchEndpoint =
      'https://www.youtube.com/youtubei/v1/search'
      '?key=AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8&prettyPrint=false';
  static const _playerEndpoint =
      'https://www.youtube.com/youtubei/v1/player'
      '?key=AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8&prettyPrint=false';

  static const _webClientVersion = '2.20261203.03.00';
  static const _musicClientVersion = '1.20261201.01.00';
  static const _musicSongsParams = 'EgWKAQIIAWoMEAMQBBAJEAoQBRAV';
  static const _browserUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  static const _visionosUa =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 '
      '(KHTML, like Gecko) Version/26.0 Safari/605.1.15';

  static const _timeout = Duration(seconds: 25);
  static const _cacheTtl = Duration(hours: 2);
  static const _visitorTtl = Duration(minutes: 20);

  final Map<String, _CachedStream> _cache = {};
  String? _visitorData;
  DateTime? _visitorDataAt;

  static final _nonMusicPattern = RegExp(
    r'\b(shorts?|podcast|interview|reaction|reacts|tutorial|unboxing|gameplay|walkthrough|trailer|full\s*movie|highlights|vlog|episode|review|audiobook)\b',
    caseSensitive: false,
  );

  /// Search YouTube Music (Songs only) first, falling back to filtered YouTube
  /// search if YouTube Music returns nothing.
  ///
  /// When both come back empty, the query is likely misspelled. YouTube's
  /// autocomplete is asked for the corrected spelling ("taylr swft" →
  /// "taylor swift") and the search is retried once with it.
  Future<List<TrackItem>> search(String query) async {
    final q = query.trim();
    if (q.isEmpty) return [];

    final direct = await _searchOnce(q);
    if (direct.isNotEmpty) return direct;

    final corrected = await _suggestedQuery(q);
    if (corrected == null) return direct;

    try {
      final retried = await _searchOnce(corrected);
      if (retried.isNotEmpty) return retried;
    } catch (_) {}
    return direct;
  }

  Future<List<TrackItem>> _searchOnce(String q) async {
    try {
      final musicResults = await _searchYouTubeMusic(q);
      if (musicResults.isNotEmpty) return musicResults;
    } catch (_) {}

    return _searchFilteredYouTube(q);
  }

  /// Asks YouTube's autocomplete endpoint for a spelling correction.
  ///
  /// It answers with a JSONP-free array: `[query, [suggestions...], ...]`.
  Future<String?> _suggestedQuery(String q) async {
    try {
      final uri = Uri.parse(
        'https://suggestqueries.google.com/complete/search'
        '?client=firefox&ds=yt&hl=en&q=${Uri.encodeQueryComponent(q)}',
      );
      final res = await http.get(uri).timeout(_timeout);
      if (res.statusCode != 200) return null;
      return correctedQueryFromSuggestions(res.body, q);
    } catch (_) {
      return null;
    }
  }

  /// Picks the first suggestion that differs from what was typed.
  @visibleForTesting
  static String? correctedQueryFromSuggestions(String body, String original) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! List || decoded.length < 2) return null;
      final suggestions = decoded[1];
      if (suggestions is! List) return null;

      final typed = original.trim().toLowerCase();
      for (final entry in suggestions) {
        final candidate = entry is List && entry.isNotEmpty ? entry.first : entry;
        if (candidate is! String) continue;
        final value = candidate.trim();
        if (value.isEmpty || value.toLowerCase() == typed) continue;
        return value;
      }
    } catch (_) {}
    return null;
  }

  Future<List<TrackItem>> _searchYouTubeMusic(String q) async {
    final body = jsonEncode({
      'context': {
        'client': {
          'clientName': 'WEB_REMIX',
          'clientVersion': _musicClientVersion,
          'hl': 'en',
          'gl': 'US',
        },
      },
      'query': q,
      'params': _musicSongsParams,
    });

    final res = await http
        .post(
          Uri.parse(_musicSearchEndpoint),
          headers: {
            'Content-Type': 'application/json',
            'Origin': 'https://music.youtube.com',
            'User-Agent': _browserUa,
            'X-Youtube-Client-Name': '67',
            'X-Youtube-Client-Version': _musicClientVersion,
          },
          body: body,
        )
        .timeout(_timeout);
    if (res.statusCode != 200) {
      throw Exception('YouTube Music search returned HTTP ${res.statusCode}');
    }

    final data = jsonDecode(res.body) as Map<String, dynamic>;
    _rememberVisitorData(
      (data['responseContext'] as Map<String, dynamic>?)?['visitorData'] as String?,
    );

    final items = <Map<String, dynamic>>[];
    _collectByKey(data, 'musicResponsiveListItemRenderer', items);

    final seen = <String>{};
    final results = <TrackItem>[];
    for (final item in items) {
      final id = _musicVideoId(item);
      if (id == null || id.isEmpty || !seen.add(id)) continue;

      final cols = (item['flexColumns'] as List<dynamic>? ?? [])
          .map((c) => _text((c as Map?)?['musicResponsiveListItemFlexColumnRenderer']?['text']) ?? '')
          .toList();

      final title = cols.isNotEmpty && cols[0].isNotEmpty ? cols[0] : 'Untitled';
      final subtitle = cols.length > 1 ? cols[1] : '';
      final parts = subtitle.split(' • ').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
      final author = parts.isNotEmpty ? parts[0] : 'YouTube Music';

      int durationSec = 0;
      for (final p in parts.reversed) {
        final parsed = _parseDuration(p);
        if (parsed > 0) {
          durationSec = parsed;
          break;
        }
      }

      results.add(
        TrackItem(
          id: id,
          title: title,
          author: author,
          durationSec: durationSec,
          thumbnailUrl: _musicThumbnailUrl(item, id),
        ),
      );
      if (results.length >= 12) break;
    }
    return results;
  }

  Future<List<TrackItem>> _searchFilteredYouTube(String q) async {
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
    _rememberVisitorData(
      (data['responseContext'] as Map<String, dynamic>?)?['visitorData']
          as String?,
    );
    final renderers = <Map<String, dynamic>>[];
    _collectVideoRenderers(data, renderers);

    final allowNonMusic = _nonMusicPattern.hasMatch(q);
    final seen = <String>{};
    final results = <TrackItem>[];
    for (final v in renderers) {
      final id = v['videoId'] as String?;
      if (id == null || id.isEmpty || !seen.add(id)) continue;
      final title = _text(v['title']) ?? 'Untitled';
      final author = _text(v['longBylineText']) ??
          _text(v['ownerText']) ??
          _text(v['shortBylineText']) ??
          'YouTube';
      final durationSec = _parseDuration(_durationText(v));

      // Eliminate Shorts (< 30s), livestreams (0s), and long non-music videos (> 15m).
      if (durationSec < 30 || durationSec > 900) continue;
      if (!allowNonMusic && (_nonMusicPattern.hasMatch(title) || _nonMusicPattern.hasMatch(author))) {
        continue;
      }

      results.add(
        TrackItem(
          id: id,
          title: title,
          author: author,
          durationSec: durationSec,
          thumbnailUrl: _thumbnailUrl(v),
        ),
      );
      if (results.length >= 12) break;
    }
    return results;
  }

  /// Resolve a direct, playable audio stream URL for [videoId].
  ///
  /// Uses the VISIONOS InnerTube client: no signature deciphering, no PoToken,
  /// and its stream URLs accept open-ended byte ranges (required by the
  /// Windows Media Foundation player).
  ///
  /// Prefers m4a (audio/mp4) by default, because that is what every phone and
  /// macOS decodes natively. Windows is the exception: some machines have no
  /// working Media Foundation AAC decoder, and the WinRT player then opens the
  /// stream, reports the right duration and jumps straight to the end
  /// (position == duration) without playing a single sample — the song
  /// "finishes" in about a second. Opus-in-WebM does not depend on the AAC
  /// decoder and plays normally there, so Windows is served Opus.
  ///
  /// [preferAac] forces m4a even on Windows, for bytes that will be played by
  /// other devices rather than this one (the room relay, the LAN proxy):
  /// iOS has no WebM support.
  Future<String> resolveAudioUrl(String videoId, {bool preferAac = false}) async {
    final cacheKey = preferAac ? 'aac:$videoId' : videoId;
    final cached = _cache[cacheKey];
    if (cached != null && cached.expiresAt.isAfter(DateTime.now())) {
      return cached.url;
    }

    // Fast path: reuse an identity we already hold (carried by the search
    // response, or echoed by an earlier player call) — a single round trip.
    var visitorData = _freshVisitorData();
    var data = await _playerRequest(videoId, visitorData);

    // A rejected response still hands back a usable visitorData, so retry with
    // that instead of downloading a whole page to mint one.
    final minted = _freshVisitorData();
    if (_playabilityStatus(data) != 'OK' &&
        minted != null &&
        minted != visitorData) {
      visitorData = minted;
      data = await _playerRequest(videoId, visitorData);
    }

    // Last resort: load a real page to mint an identity.
    if (_playabilityStatus(data) != 'OK') {
      final pageIdentity = await _fetchVisitorData();
      if (pageIdentity != null) {
        visitorData = pageIdentity;
        data = await _playerRequest(videoId, visitorData);
      }
    }

    if (_playabilityStatus(data) != 'OK') {
      final reason =
          (data['playabilityStatus'] as Map<String, dynamic>?)?['reason']
              as String?;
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

    // A Windows device must not be handed AAC (see the doc comment above).
    final aac = audio
        .where((f) => (f['mimeType'] as String? ?? '').startsWith('audio/mp4'))
        .toList();
    final opus = audio
        .where((f) => (f['mimeType'] as String? ?? '').contains('opus'))
        .toList();
    final wantOpus = !preferAac &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.windows;

    final List<Map<String, dynamic>> pool;
    if (wantOpus && opus.isNotEmpty) {
      pool = opus;
    } else if (aac.isNotEmpty) {
      pool = aac;
    } else {
      pool = audio;
    }
    pool.sort((a, b) => ((b['bitrate'] as num?) ?? 0)
        .compareTo((a['bitrate'] as num?) ?? 0));
    final url = pool.first['url'] as String;

    _cache[cacheKey] = _CachedStream(
      url,
      DateTime.now().add(_cacheTtl),
    );
    return url;
  }

  static String? _playabilityStatus(Map<String, dynamic> data) =>
      (data['playabilityStatus'] as Map<String, dynamic>?)?['status']
          as String?;

  String? _freshVisitorData() {
    final at = _visitorDataAt;
    final vd = _visitorData;
    if (vd == null || at == null) return null;
    if (DateTime.now().difference(at) > _visitorTtl) return null;
    return vd;
  }

  void _rememberVisitorData(String? vd) {
    if (vd == null || vd.isEmpty) return;
    _visitorData = vd;
    _visitorDataAt = DateTime.now();
  }

  /// Mint a visitor identity by loading a real page — the same thing a browser
  /// does before calling InnerTube. Returns null on failure, in which case the
  /// player request is sent without one.
  Future<String?> _fetchVisitorData() async {
    try {
      final res = await http
          .get(
            Uri.parse('https://www.youtube.com/'),
            headers: {
              'User-Agent': _browserUa,
              'Accept-Language': 'en-US,en;q=0.9',
            },
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      final match =
          RegExp(r'"VISITOR_DATA"\s*:\s*"([^"]+)"').firstMatch(res.body) ??
              RegExp(r'"visitorData"\s*:\s*"([^"]+)"').firstMatch(res.body);
      final vd = match?.group(1);
      if (vd == null || vd.isEmpty) return null;
      _rememberVisitorData(vd);
      return vd;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> _playerRequest(
    String videoId,
    String? visitorData,
  ) async {
    final client = <String, dynamic>{
      'clientName': 'VISIONOS',
      'clientVersion': '1.02',
      'deviceMake': 'Apple',
      'deviceModel': 'RealityDevice17,1',
      'userAgent': _visionosUa,
      'osName': 'visionOS',
      'osVersion': '26.5.23O471',
      'hl': 'en',
      'gl': 'US',
    };
    if (visitorData != null && visitorData.isNotEmpty) {
      client['visitorData'] = visitorData;
    }

    final body = jsonEncode({
      'context': {'client': client},
      'videoId': videoId,
      'playbackContext': {
        'contentPlaybackContext': {'html5Preference': 'HTML5_PREF_WANTS'},
      },
      'contentCheckOk': true,
      'racyCheckOk': true,
    });

    final res = await http
        .post(
          Uri.parse(_playerEndpoint),
          headers: {
            'Content-Type': 'application/json',
            'User-Agent': _visionosUa,
            'X-Youtube-Client-Name': '101',
            'X-Youtube-Client-Version': '1.02',
            'Origin': 'https://www.youtube.com',
            'Referer': 'https://www.youtube.com/watch?v=$videoId',
          },
          body: body,
        )
        .timeout(_timeout);
    if (res.statusCode != 200) {
      throw Exception('YouTube player returned HTTP ${res.statusCode}');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    // Keep the identity the player just validated; it saves a watch-page
    // fetch (~900ms) the next time a track is resolved.
    _rememberVisitorData(
      (data['responseContext'] as Map<String, dynamic>?)?['visitorData']
          as String?,
    );
    return data;
  }

  void dispose() {
    _cache.clear();
    _visitorData = null;
    _visitorDataAt = null;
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

  static void _collectByKey(dynamic node, String key, List<Map<String, dynamic>> out) {
    if (node is Map) {
      final hit = node[key];
      if (hit is Map) out.add(Map<String, dynamic>.from(hit));
      for (final value in node.values) {
        if (value is Map || value is List) _collectByKey(value, key, out);
      }
    } else if (node is List) {
      for (final value in node) {
        if (value is Map || value is List) _collectByKey(value, key, out);
      }
    }
  }

  static String? _musicVideoId(Map<String, dynamic> item) {
    final direct = (item['playlistItemData'] as Map?)?['videoId'] as String?;
    if (direct != null && direct.isNotEmpty) return direct;
    final overlay = item['overlay'] as Map?;
    final watch = overlay?['musicItemThumbnailOverlayRenderer']?['content']
        ?['musicPlayButtonRenderer']?['playNavigationEndpoint']?['watchEndpoint'];
    if (watch is Map && watch['videoId'] is String) return watch['videoId'] as String;
    return null;
  }

  static String _musicThumbnailUrl(Map<String, dynamic> item, String id) {
    final thumbs = (item['thumbnail'] as Map?)?['musicThumbnailRenderer']?['thumbnail']?['thumbnails'];
    if (thumbs is List && thumbs.isNotEmpty) {
      final last = thumbs.last;
      if (last is Map && last['url'] is String) return last['url'] as String;
    }
    return 'https://i.ytimg.com/vi/$id/hqdefault.jpg';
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
