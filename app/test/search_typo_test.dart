import 'package:flutter_test/flutter_test.dart';
import 'package:streamsync_app/services/youtube_service.dart';

void main() {
  group('YouTubeService.correctedQueryFromSuggestions', () {
    test('returns the corrected spelling for a typo', () {
      const body = '["taylr swft",["taylor swift","taylor swift songs"],[]]';
      expect(
        YouTubeService.correctedQueryFromSuggestions(body, 'taylr swft'),
        'taylor swift',
      );
    });

    test('skips a suggestion identical to what was typed', () {
      const body = '["taylor swift",["taylor swift","taylor swift live"],[]]';
      expect(
        YouTubeService.correctedQueryFromSuggestions(body, 'Taylor Swift'),
        'taylor swift live',
      );
    });

    test('returns null when there is nothing usable', () {
      expect(
        YouTubeService.correctedQueryFromSuggestions('not json', 'x'),
        isNull,
      );
      expect(
        YouTubeService.correctedQueryFromSuggestions('["x"]', 'x'),
        isNull,
      );
      expect(
        YouTubeService.correctedQueryFromSuggestions('["x",[]]', 'x'),
        isNull,
      );
    });
  });
}
