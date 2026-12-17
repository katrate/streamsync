import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android-only backup for app_links.
///
/// audio_service can keep the Flutter engine and Dart isolate alive after the
/// activity is gone. When a deep link then starts a new activity, the launch
/// intent is not replayed to Dart (the cached engine never runs `main()` again)
/// unless the activity forwards it itself. MainActivity does that here.
class AndroidInviteLinks {
  static const MethodChannel _method = MethodChannel('streamsync/deeplink');
  static const EventChannel _events = EventChannel(
    'streamsync/deeplink/events',
  );

  static bool get isAvailable =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Stream<Uri> get links => _events
      .receiveBroadcastStream()
      .map((raw) => Uri.tryParse(raw as String))
      .where((uri) => uri != null)
      .cast<Uri>();

  static Future<Uri?> getLaunchLink() async {
    final raw = await _method.invokeMethod<String>('getLaunchLink');
    if (raw == null || raw.isEmpty) return null;
    return Uri.tryParse(raw);
  }
}
