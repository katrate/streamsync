import 'package:flutter_test/flutter_test.dart';
import 'package:streamsync_app/services/lyrics_service.dart';
import 'package:streamsync_app/services/room_code_codec.dart';
import 'package:streamsync_app/services/update_service.dart';

void main() {
  test('RoomCodeCodec encodes and decodes IPv4 addresses cleanly', () {
    final code = RoomCodeCodec.encode('192.168.1.42');
    final decoded = RoomCodeCodec.decode(code);
    expect(decoded, isNotNull);
    expect(decoded!.ip, '192.168.1.42');
    expect(decoded.port, RoomCodeCodec.defaultPort);

    final customCode = RoomCodeCodec.encode('10.0.0.5', port: 9000);
    final customDecoded = RoomCodeCodec.decode(customCode);
    expect(customDecoded, isNotNull);
    expect(customDecoded!.ip, '10.0.0.5');
    expect(customDecoded.port, 9000);
  });

  test('UpdateService compares release version tags accurately', () {
    expect(UpdateService.isNewerVersion('v1.3', '1.2'), isTrue);
    expect(UpdateService.isNewerVersion('v1.2.1', '1.2'), isTrue);
    expect(UpdateService.isNewerVersion('v1.2', '1.2'), isFalse);
    expect(UpdateService.isNewerVersion('v1.1', '1.2'), isFalse);
  });

  test('LyricsService parses LRC timestamps cleanly', () {
    final lines = LyricsService.parseLrc('[00:12.50][01:05.00] Chorus line\n[00:45.5] Mid line\n');
    expect(lines.length, 3);
    expect(lines[0].time, const Duration(seconds: 12, milliseconds: 500));
    expect(lines[0].text, 'Chorus line');
    expect(lines[1].time, const Duration(seconds: 45, milliseconds: 500));
    expect(lines[1].text, 'Mid line');
    expect(lines[2].time, const Duration(minutes: 1, seconds: 5));
    expect(lines[2].text, 'Chorus line');
  });
}
