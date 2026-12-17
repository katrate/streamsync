import 'package:app_links/app_links.dart';
import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';

import 'screens/lobby_screen.dart';
import 'screens/room_screen.dart';
import 'services/android_invite_links.dart';
import 'services/audio_sync_handler.dart';
import 'services/invite_link_inbox.dart';
import 'services/room_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Subscribe before the slow startup work below. A cold start that arrives
  // through an invite must not lose its link while audio_service starts.
  final invites = InviteLinkInbox(_inviteSources())..start();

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
  invites.bind((code) => _joinFromInvite(controller, code));

  runApp(StreamSyncApp(controller: controller));
}

/// The invite QR points at the landing page, which hands the code to the app
/// as `streamsync://join?code=<room>`. Android also gets a second source from
/// MainActivity because audio_service's cached engine can swallow the launch
/// intent on its own.
List<InviteLinkSource> _inviteSources() {
  final appLinks = AppLinks();
  final sources = <InviteLinkSource>[
    InviteLinkSource(
      links: appLinks.uriLinkStream,
      initialLink: appLinks.getInitialLink,
    ),
  ];
  if (AndroidInviteLinks.isAvailable) {
    sources.add(
      InviteLinkSource(
        links: AndroidInviteLinks.links,
        initialLink: AndroidInviteLinks.getLaunchLink,
      ),
    );
  }
  return sources;
}

Future<void> _joinFromInvite(RoomController controller, String code) async {
  try {
    if (controller.isInRoom) {
      if (controller.activeCode == code) return;
      await controller.leaveRoom();
    }
    final joined = await controller.joinRoom(code, controller.displayName);
    if (!joined) {
      controller.setErrorMessage(
        controller.errorMessage ?? 'Could not join the invited room.',
      );
    }
  } catch (e) {
    controller.setErrorMessage('Could not join room $code: $e');
  }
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
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 12,
          ),
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFFFFFFFF),
            foregroundColor: const Color(0xFF000000),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            textStyle: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF1F1F1F),
            foregroundColor: const Color(0xFFFFFFFF),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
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
