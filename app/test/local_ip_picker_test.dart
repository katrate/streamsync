import 'package:flutter_test/flutter_test.dart';
import 'package:streamsync_app/services/local_ip_picker.dart';

void main() {
  group('pickLocalRoomAddress', () {
    test('prefers an Android hotspot over mobile data', () {
      final ip = pickLocalRoomAddress(const [
        LocalAddressCandidate('rmnet_data0', '10.120.5.7'),
        LocalAddressCandidate('ap0', '192.168.43.1'),
      ]);
      expect(ip, '192.168.43.1');
    });

    test('prefers a Windows hotspot over Wi-Fi and virtual adapters', () {
      final ip = pickLocalRoomAddress(const [
        LocalAddressCandidate('Wi-Fi', '192.168.1.50'),
        LocalAddressCandidate('vEthernet (WSL)', '172.20.0.1'),
        LocalAddressCandidate('Local Area Connection* 12', '192.168.137.1'),
      ]);
      expect(ip, '192.168.137.1');
    });

    test('prefers an iPhone hotspot bridge over Wi-Fi', () {
      final ip = pickLocalRoomAddress(const [
        LocalAddressCandidate('en0', '192.168.1.20'),
        LocalAddressCandidate('bridge100', '172.20.10.1'),
      ]);
      expect(ip, '172.20.10.1');
    });

    test('normal Wi-Fi beats Ethernet and VPN addresses', () {
      final ip = pickLocalRoomAddress(const [
        LocalAddressCandidate('Tailscale', '100.100.1.2'),
        LocalAddressCandidate('Ethernet', '192.168.1.10'),
        LocalAddressCandidate('Wi-Fi', '192.168.1.20'),
      ]);
      expect(ip, '192.168.1.20');
    });

    test('ignores loopback and link-local addresses', () {
      final ip = pickLocalRoomAddress(const [
        LocalAddressCandidate('lo', '127.0.0.1'),
        LocalAddressCandidate('Wi-Fi', '169.254.10.5'),
        LocalAddressCandidate('Wi-Fi', '192.168.0.25'),
      ]);
      expect(ip, '192.168.0.25');
    });

    test('returns null when there is nothing usable', () {
      expect(pickLocalRoomAddress(const []), isNull);
      expect(
        pickLocalRoomAddress(const [LocalAddressCandidate('lo', '127.0.0.1')]),
        isNull,
      );
    });
  });
}
