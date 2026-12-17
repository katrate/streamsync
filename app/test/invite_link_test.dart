import 'package:flutter_test/flutter_test.dart';
import 'package:streamsync_app/services/invite_link.dart';

void main() {
  group('InviteLink.codeFromUri', () {
    test('reads the app deep link', () {
      expect(
        InviteLink.codeFromUri(Uri.parse('streamsync://join?code=abc123')),
        'ABC123',
      );
    });

    test('reads the https landing link', () {
      expect(
        InviteLink.codeFromUri(
          Uri.parse('https://streamsync-9mhl.onrender.com/?room=1hge14a'),
        ),
        '1HGE14A',
      );
    });

    test('accepts a code query on an https link', () {
      expect(
        InviteLink.codeFromUri(
          Uri.parse('https://example.com/join?code=ABC123'),
        ),
        'ABC123',
      );
    });

    test('normalizes labels, spaces and dash variants', () {
      expect(
        InviteLink.codeFromUri(
          Uri.parse('streamsync://join?code=ROOM%20abc123'),
        ),
        'ABC123',
      );
      expect(
        InviteLink.codeFromUri(
          Uri.parse('streamsync://join?code=1HGE14A%E2%80%936RH'),
        ),
        '1HGE14A-6RH',
      );
    });

    test('tolerates a code carried in the path', () {
      expect(
        InviteLink.codeFromUri(Uri.parse('streamsync://join/ABC123')),
        'ABC123',
      );
    });

    test('ignores unrelated or empty links', () {
      expect(InviteLink.codeFromUri(Uri.parse('https://example.com/')), isNull);
      expect(InviteLink.codeFromUri(Uri.parse('streamsync://join')), isNull);
      expect(
        InviteLink.codeFromUri(Uri.parse('https://x.test/?room=')),
        isNull,
      );
      expect(
        InviteLink.codeFromUri(Uri.parse('mailto:test@example.com')),
        isNull,
      );
    });
  });

  group('InviteLink.codeFromText', () {
    test('parses a whole invite link', () {
      expect(
        InviteLink.codeFromText(
          'https://streamsync-9mhl.onrender.com/?room=abc123',
        ),
        'ABC123',
      );
    });

    test('parses a bare code copied from the host', () {
      expect(InviteLink.codeFromText('ROOM abc123'), 'ABC123');
      expect(InviteLink.codeFromText('  '), isNull);
    });
  });
}
