import 'package:flutter_test/flutter_test.dart';
import 'package:streamsync_app/services/room_code_codec.dart';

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
}
