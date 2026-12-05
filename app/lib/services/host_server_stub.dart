import 'youtube_service.dart';

class HostServer {
  bool get isRunning => false;
  String? get roomCode => null;
  String? get localIp => null;
  int get port => 8765;

  Future<String> start({
    required String hostClientId,
    required YouTubeService youtubeService,
    String? pin,
  }) {
    throw UnsupportedError(
      'Hosting a room directly from a browser is not supported. '
      'Host from the Android, iOS, or Windows app, then join from here.',
    );
  }

  Future<void> stop() async {}
}
