import 'package:flutter_test/flutter_test.dart';
import 'package:streamsync_app/services/room_code_codec.dart';

void main() {
  group('RoomCodeCodec', () {
    test('normalizes codes read from the header or a phone keyboard', () {
      expect(RoomCodeCodec.normalize(' ROOM 1HGE14A '), '1HGE14A');
      expect(RoomCodeCodec.normalize('room: 1hge14a'), '1HGE14A');
      expect(RoomCodeCodec.normalize('1HGE 14A'), '1HGE14A');
      expect(RoomCodeCodec.normalize('1HGE14A\u20136RH'), '1HGE14A-6RH');
      expect(RoomCodeCodec.normalize('192.168.1.5:8765'), '192.168.1.5:8765');
    });

    test('does not eat a real code that starts with ROOM', () {
      expect(RoomCodeCodec.normalize('ROOMABC'), 'ROOMABC');
    });

    test('default port still decodes to the 7-char local code', () {
      final code = RoomCodeCodec.encode('192.168.1.42');
      expect(code, '1HGE14A');

      final endpoint = RoomCodeCodec.decode(code);
      expect(endpoint?.ip, '192.168.1.42');
      expect(endpoint?.port, RoomCodeCodec.defaultPort);
    });

    test('a new host port produces a different code', () {
      final first = RoomCodeCodec.encode('192.168.1.42', port: 54321);
      final second = RoomCodeCodec.encode('192.168.1.42', port: 54322);

      expect(first, isNot(second));

      final endpoint = RoomCodeCodec.decode(first);
      expect(endpoint?.ip, '192.168.1.42');
      expect(endpoint?.port, 54321);
    });

    test('recovers a port code when the dash was typed as a space', () {
      final code = RoomCodeCodec.encode('192.168.1.42', port: 54321);
      final spaced = code.replaceAll('-', ' ');

      final endpoint = RoomCodeCodec.decode(spaced);
      expect(endpoint?.ip, '192.168.1.42');
      expect(endpoint?.port, 54321);
    });

    test('accepts the code copied with the ROOM header label', () {
      final code = RoomCodeCodec.encode('192.168.1.42', port: 54321);

      final endpoint = RoomCodeCodec.decode('ROOM $code');
      expect(endpoint?.ip, '192.168.1.42');
      expect(endpoint?.port, 54321);
    });

    test('raw IP and IP:PORT still decode', () {
      expect(RoomCodeCodec.decode('192.168.1.42')?.port, RoomCodeCodec.defaultPort);
      expect(RoomCodeCodec.decode('192.168.1.42:9000')?.port, 9000);
    });
  });
}
