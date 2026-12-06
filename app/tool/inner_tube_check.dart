// ignore_for_file: avoid_print

import 'package:streamsync_app/services/youtube_service.dart';

Future<void> main() async {
  final svc = YouTubeService();

  try {
    print('=== SEARCH ===');
    final results = await svc.search('deadmau5 strobe');
    print('results=${results.length}');
    for (final t in results.take(5)) {
      print('  ${t.id} | ${t.title} | ${t.author} | ${t.durationText}');
    }
    if (results.isEmpty) {
      print('FAIL: no search results');
      return;
    }

    print('=== SEARCH 2 ===');
    final r2 = await svc.search('seedhe maut tt');
    print('results=${r2.length}');
    for (final t in r2.take(3)) {
      print('  ${t.id} | ${t.title} | ${t.author} | ${t.durationText}');
    }

    print('=== RESOLVE ===');
    final url = await svc.resolveAudioUrl(results.first.id);
    print('url=${url.substring(0, url.length > 120 ? 120 : url.length)}...');

    print('=== RESOLVE (cached 2nd call) ===');
    final url2 = await svc.resolveAudioUrl(results.first.id);
    print('sameUrl=${url == url2}');

    print('ALL OK');
  } catch (e) {
    print('FAIL: $e');
  } finally {
    svc.dispose();
  }
}
