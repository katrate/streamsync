// ignore_for_file: avoid_print
import 'package:streamsync_app/services/youtube_service.dart';

Future<void> main(List<String> args) async {
  final id = args.isNotEmpty ? args.first : 'vgpH9go537Q';
  final svc = YouTubeService();
  try {
    final url = await svc.resolveAudioUrl(id);
    print(url);
  } finally {
    svc.dispose();
  }
}
