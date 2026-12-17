import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:streamsync_app/services/trystero/bencode.dart';

void main() {
  group('Bencode', () {
    test('encodes integers, strings, lists and sorted dictionary keys', () {
      final encoded = Bencode.encode({'b': 2, 'a': 'x'});
      expect(ascii.decode(encoded), 'd1:a1:x1:bi2ee');

      final list = Bencode.encode([1, 'a', []]);
      expect(ascii.decode(list), 'li1e1:alee');
    });

    test('decodes nested values and preserves binary byte strings', () {
      final binary = Uint8List.fromList([0x00, 0xff, 0x10, 0x80]);
      final encoded = Bencode.encode({
        'info_hash': binary,
        'list': [
          1,
          'two',
          {'nested': -3},
        ],
      });

      final decoded = Bencode.decode(encoded) as Map<String, Object?>;
      expect(decoded['info_hash'], BencodeBytes(binary));
      expect(decoded['list'], [
        1,
        BencodeBytes(Uint8List.fromList(utf8.encode('two'))),
        {'nested': -3},
      ]);
    });

    test('round-trips negative integers and empty containers', () {
      final encoded = Bencode.encode({
        'neg': -42,
        'emptyList': [],
        'emptyMap': {},
      });
      final decoded = Bencode.decode(encoded) as Map<String, Object?>;
      expect(decoded['neg'], -42);
      expect(decoded['emptyList'], isEmpty);
      expect(decoded['emptyMap'], isEmpty);
    });

    test('rejects malformed or trailing data', () {
      expect(
        () => Bencode.decode(ascii.encode('i12')),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => Bencode.decode(ascii.encode('i-0e')),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => Bencode.decode(ascii.encode('3:ab')),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => Bencode.decode(ascii.encode('i1ei2e')),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => Bencode.decode(ascii.encode('d1:ai1e')),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => Bencode.decode(ascii.encode('x')),
        throwsA(isA<FormatException>()),
      );
    });
  });
}
