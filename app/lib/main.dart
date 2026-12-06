import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'screens/lobby_screen.dart';
import 'screens/room_screen.dart';
import 'services/audio_sync_handler.dart';
import 'services/room_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final audioHandler = await AudioService.init(
    builder: () => AudioSyncHandler(),
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'com.streamsync.app.audio',
      androidNotificationChannelName: 'StreamSync Playback',
      androidNotificationOngoing: true,
      androidStopForegroundOnPause: true,
    ),
  );

  final controller = RoomController(audioHandler: audioHandler);
  await controller.init();
  _bindDeepLinks(controller);

  runApp(StreamSyncApp(controller: controller));
}

/// Handles `streamsync://join?code=<room>` — the invite QR and link open the
/// website's landing page, which hands the code to the app (or offers the
/// download when the app is not installed yet).
void _bindDeepLinks(RoomController controller) {
  final links = AppLinks();
  String? lastCode;
  var lastHandledAt = DateTime.fromMillisecondsSinceEpoch(0);

  Future<void> handle(Uri? uri) async {
    if (uri == null || uri.scheme != 'streamsync') return;
    final code = (uri.queryParameters['code'] ?? '').trim();
    if (code.isEmpty) return;
    // The stream and getInitialLink() can both report the cold-start link.
    final now = DateTime.now();
    if (code == lastCode && now.difference(lastHandledAt) < const Duration(seconds: 5)) {
      return;
    }
    lastCode = code;
    lastHandledAt = now;
    try {
      if (controller.isInRoom) {
        if (controller.activeCode == code) return;
        await controller.leaveRoom();
      }
      await controller.joinRoom(code, controller.displayName);
    } catch (_) {}
  }

  links.uriLinkStream.listen(handle, onError: (_) {});
  links.getInitialLink().then(handle, onError: (_) {});
}

class StreamSyncApp extends StatelessWidget {
  final RoomController controller;
  const StreamSyncApp({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'StreamSync',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF000000),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFFFFFFF),
          onPrimary: Color(0xFF000000),
          surface: Color(0xFF0D0D0D),
          onSurface: Color(0xFFFFFFFF),
        ),
        sliderTheme: SliderThemeData(
          activeTrackColor: Colors.white,
          inactiveTrackColor: Colors.white.withValues(alpha: 0.18),
          thumbColor: Colors.white,
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: const Color(0xFF141414),
          hintStyle: const TextStyle(color: Color(0xFF737373)),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFFFFFFFF)),
          ),
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFFFFFFFF),
            foregroundColor: const Color(0xFF000000),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            textStyle: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF1F1F1F),
            foregroundColor: const Color(0xFFFFFFFF),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            textStyle: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
      ),
      home: AnimatedBuilder(
        animation: controller,
        builder: (context, _) {
          return controller.isInRoom
              ? RoomScreen(controller: controller)
              : LobbyScreen(controller: controller);
        },
      ),
    );
  }
}
