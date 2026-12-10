import 'package:flutter_test/flutter_test.dart';
import 'package:streamsync_app/services/room_code_codec.dart';

void main() {
  group('RoomCodeCodec', () {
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

    test('raw IP and IP:PORT still decode', () {
      expect(RoomCodeCodec.decode('192.168.1.42')?.port, RoomCodeCodec.defaultPort);
      expect(RoomCodeCodec.decode('192.168.1.42:9000')?.port, 9000);
    });
  });
}
