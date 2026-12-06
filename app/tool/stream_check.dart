import 'package:http/http.dart' as http;
import 'package:streamsync_app/services/youtube_service.dart';

Future<void> main() async {
  final svc = YouTubeService();
  try {
    final url = await svc.resolveAudioUrl('vgpH9go537Q');
    print('URL OK: ${url.substring(0, url.length > 150 ? 150 : url.length)}...');

    // Range-request it exactly like a media player would
    final client = http.Client();
    try {
      final resp = await client.get(
        Uri.parse(url),
        headers: {'Range': 'bytes=0-2047', 'User-Agent': 'Mozilla/5.0'},
      );
      print('RANGE GET: HTTP ${resp.statusCode} len=${resp.bodyBytes.length} '
          'ctype=${resp.headers['content-type']}');
      if (resp.bodyBytes.isNotEmpty) {
        print('firstBytes=${resp.bodyBytes.take(16).toList()}');
      }
    } finally {
      client.close();
    }
  } catch (e) {
    print('FAIL: $e');
  } finally {
    svc.dispose();
  }
}
