import 'dart:convert';
import 'dart:typed_data';

/// A binary-safe bencoded byte string.
///
/// Bencode strings are byte strings, not UTF-8 text. Keeping the raw bytes
/// avoids corrupting binary fields such as a BitTorrent `info_hash`.
class BencodeBytes {
  final Uint8List bytes;

  const BencodeBytes(this.bytes);

  String decodeUtf8() => utf8.decode(bytes);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! BencodeBytes || other.bytes.length != bytes.length) {
      return false;
    }
    for (var i = 0; i < bytes.length; i++) {
      if (bytes[i] != other.bytes[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(bytes);

  @override
  String toString() => 'BencodeBytes(${bytes.length} bytes)';
}

/// Minimal bencode codec for BitTorrent tracker payloads.
///
/// Current Trystero v1 trackers speak JSON over WebSocket, but BitTorrent
/// trackers (and older Trystero releases) use bencode. Keeping this codec
/// isolated makes tracker compatibility testable without any network.
class Bencode {
  const Bencode._();

  static Uint8List encode(Object? value) {
    final out = BytesBuilder(copy: false);
    _encodeInto(value, out);
    return out.takeBytes();
  }

  static Object? decode(List<int> data) {
    final bytes = data is Uint8List ? data : Uint8List.fromList(data);
    final parser = _Parser(bytes);
    final value = parser.parseValue();
    if (parser.offset != bytes.length) {
      throw const FormatException('Trailing bytes after bencoded value.');
    }
    return value;
  }

  static void _encodeInto(Object? value, BytesBuilder out) {
    if (value is int) {
      out.add(ascii.encode('i${value}e'));
    } else if (value is String) {
      _writeBytes(utf8.encode(value), out);
    } else if (value is BencodeBytes) {
      _writeBytes(value.bytes, out);
    } else if (value is Uint8List) {
      _writeBytes(value, out);
    } else if (value is List) {
      out.addByte(0x6c); // l
      for (final item in value) {
        _encodeInto(item, out);
      }
      out.addByte(0x65); // e
    } else if (value is Map) {
      out.addByte(0x64); // d
      final entries =
          value.entries
              .map((entry) => MapEntry(entry.key.toString(), entry.value))
              .toList()
            ..sort(
              (a, b) => _compareBytes(utf8.encode(a.key), utf8.encode(b.key)),
            );
      for (final entry in entries) {
        _writeBytes(utf8.encode(entry.key), out);
        _encodeInto(entry.value, out);
      }
      out.addByte(0x65); // e
    } else {
      throw ArgumentError.value(value, 'value', 'Unsupported bencode value');
    }
  }

  static void _writeBytes(List<int> bytes, BytesBuilder out) {
    out.add(ascii.encode('${bytes.length}:'));
    out.add(bytes);
  }

  static int _compareBytes(List<int> a, List<int> b) {
    final shared = a.length < b.length ? a.length : b.length;
    for (var i = 0; i < shared; i++) {
      final diff = a[i] - b[i];
      if (diff != 0) return diff;
    }
    return a.length - b.length;
  }
}

class _Parser {
  final Uint8List bytes;
  int offset = 0;

  _Parser(this.bytes);

  Object? parseValue() {
    if (offset >= bytes.length) {
      throw const FormatException('Unexpected end of bencoded data.');
    }
    final byte = bytes[offset];
    if (byte == 0x69) return _parseInt(); // i
    if (byte == 0x6c) return _parseList(); // l
    if (byte == 0x64) return _parseDictionary(); // d
    if (byte >= 0x30 && byte <= 0x39) return _parseByteString();
    throw FormatException('Invalid bencode token at byte $offset.');
  }

  int _parseInt() {
    offset++; // i
    final end = bytes.indexOf(0x65, offset); // e
    if (end < 0) throw const FormatException('Unterminated bencode integer.');
    final text = ascii.decode(bytes.sublist(offset, end));
    if (!RegExp(r'^-?(0|[1-9][0-9]*)$').hasMatch(text) || text == '-0') {
      throw FormatException('Invalid bencode integer "$text".');
    }
    offset = end + 1;
    return int.parse(text);
  }

  BencodeBytes _parseByteString() {
    final colon = bytes.indexOf(0x3a, offset); // :
    if (colon < 0) throw const FormatException('Missing bencode string colon.');
    final lengthText = ascii.decode(bytes.sublist(offset, colon));
    final length = int.tryParse(lengthText);
    if (length == null || length < 0) {
      throw FormatException('Invalid bencode string length "$lengthText".');
    }
    final start = colon + 1;
    final end = start + length;
    if (end > bytes.length) {
      throw const FormatException('Bencode string runs past end of data.');
    }
    offset = end;
    return BencodeBytes(Uint8List.sublistView(bytes, start, end));
  }

  List<Object?> _parseList() {
    offset++; // l
    final values = <Object?>[];
    while (true) {
      if (offset >= bytes.length) {
        throw const FormatException('Unterminated bencode list.');
      }
      if (bytes[offset] == 0x65) {
        offset++; // e
        return values;
      }
      values.add(parseValue());
    }
  }

  Map<String, Object?> _parseDictionary() {
    offset++; // d
    final values = <String, Object?>{};
    while (true) {
      if (offset >= bytes.length) {
        throw const FormatException('Unterminated bencode dictionary.');
      }
      if (bytes[offset] == 0x65) {
        offset++; // e
        return values;
      }
      final keyByte = bytes[offset];
      if (keyByte < 0x30 || keyByte > 0x39) {
        throw const FormatException('Bencode dictionary key must be a string.');
      }
      final key = utf8.decode(_parseByteString().bytes);
      values[key] = parseValue();
    }
  }
}
