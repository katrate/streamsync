import 'package:flutter_test/flutter_test.dart';
import 'package:streamsync_app/services/update_service.dart';

void main() {
  group('UpdateService.isNewerVersion', () {
    test('the installed version is never newer than itself', () {
      expect(UpdateService.isNewerVersion('v1.9', '1.9.0'), isFalse);
      expect(UpdateService.isNewerVersion('1.9', '1.9.0'), isFalse);
      expect(UpdateService.isNewerVersion('v1.9.0', '1.9.0'), isFalse);
    });

    test('a newer patch, minor or major release is newer', () {
      expect(UpdateService.isNewerVersion('v1.9.1', '1.9.0'), isTrue);
      expect(UpdateService.isNewerVersion('v1.10', '1.9.0'), isTrue);
      expect(UpdateService.isNewerVersion('v2.0', '1.9.9'), isTrue);
    });

    test('an older release is not newer', () {
      expect(UpdateService.isNewerVersion('v1.8.1', '1.9.0'), isFalse);
      expect(UpdateService.isNewerVersion('v1.8', '1.9.0'), isFalse);
    });
  });
}
