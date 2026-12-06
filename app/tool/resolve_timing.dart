// ignore_for_file: avoid_print
import 'package:streamsync_app/services/youtube_service.dart';

Future<void> main(List<String> args) async {
  final svc = YouTubeService();
  try {
    // 1. Cold resolve: no identity cached yet -> bare call, then retry with
    //    the identity the rejected response handed back.
    var sw = Stopwatch()..start();
    await svc.resolveAudioUrl('vgpH9go537Q');
    sw.stop();
    print('resolve cold (no identity yet): ${sw.elapsedMilliseconds}ms');

    // 2. A search, which carries visitorData of its own.
    sw = Stopwatch()..start();
    final results = await svc.search('strobe deadmau5');
    sw.stop();
    print('search: ${sw.elapsedMilliseconds}ms results=${results.length}');

    // 3. Resolve a different track: should reuse the cached identity.
    sw = Stopwatch()..start();
    await svc.resolveAudioUrl('tKi9Z-f6qX4');
    sw.stop();
    print('resolve warm (cached visitorData): ${sw.elapsedMilliseconds}ms');

    // 4. Same again to show the 2h URL cache.
    sw = Stopwatch()..start();
    await svc.resolveAudioUrl('tKi9Z-f6qX4');
    sw.stop();
    print('resolve cached url: ${sw.elapsedMilliseconds}ms');
  } finally {
    svc.dispose();
  }
}
