/// One IPv4 address discovered on the device, with the interface it came from.
class LocalAddressCandidate {
  final String interfaceName;
  final String ip;
  const LocalAddressCandidate(this.interfaceName, this.ip);
}

/// Picks the address a guest on the same Wi-Fi network or hotspot should dial.
///
/// The first listed interface is often the wrong one: Android tethering puts
/// `rmnet` (mobile data) before `ap0`/`wlan1` (hotspot), Windows names its
/// hotspot `Local Area Connection* N`, and macOS/iOS use `bridge100`. Picking
/// mobile data or a VPN address makes every guest time out, so rank the
/// candidates instead of trusting interface order.
String? pickLocalRoomAddress(Iterable<LocalAddressCandidate> candidates) {
  LocalAddressCandidate? best;
  var bestScore = -1 << 30;

  for (final candidate in candidates) {
    final score = _score(candidate);
    if (score > bestScore) {
      best = candidate;
      bestScore = score;
    }
  }
  return best?.ip;
}

int _score(LocalAddressCandidate candidate) {
  final ip = candidate.ip.trim();
  if (!_isUsableIpv4(ip)) return -1 << 30;

  final name = candidate.interfaceName.toLowerCase();
  var score = 0;

  // Virtual adapters and tunnels can have a plausible-looking private IP but
  // are not reachable from a phone on the Wi-Fi/hotspot.
  const virtualHints = [
    'vethernet',
    'vmware',
    'virtualbox',
    'vbox',
    'tailscale',
    'zerotier',
    'wireguard',
    'openvpn',
    'npcap',
    'docker',
    'hyper-v',
    'loopback',
    'bluetooth',
    'p2p',
    'tun',
    'tap',
  ];
  if (virtualHints.any(name.contains)) score -= 60;

  // Cellular interfaces are not reachable from hotspot clients.
  const cellularHints = ['rmnet', 'ccmni', 'pdp', 'wwan', 'cell', 'seth', 'clat'];
  if (cellularHints.any(name.contains)) score -= 120;

  // Hotspot/tethering adapters win over everything else.
  final isHotspot =
      name.startsWith('ap') ||
      name.contains('softap') ||
      name.contains('hotspot') ||
      name.contains('swlan') ||
      name.contains('wlan1') ||
      name.contains('bridge100') ||
      name.contains('bridge0') ||
      name.contains('local area connection*') ||
      name.contains('wi-fi direct');
  if (isHotspot) score += 100;

  // Normal Wi-Fi client interfaces.
  final isWifi =
      name.contains('wi-fi') ||
      name.contains('wifi') ||
      name.startsWith('wlan') ||
      name == 'en0';
  if (isWifi && !isHotspot) score += 60;

  // Wired LAN is still reachable for guests on the same router.
  if (name.startsWith('eth') || name.contains('ethernet')) score += 40;

  // Prefer the private ranges normally used by home routers and hotspots.
  if (ip.startsWith('192.168.')) {
    score += 40;
  } else if (ip.startsWith('10.')) {
    score += 20;
  } else if (_is172Private(ip)) {
    score += 15;
  } else if (_isCgnat(ip)) {
    score -= 40; // Tailscale and carrier NAT look like this
  } else {
    score -= 30; // public address: almost certainly not the LAN
  }

  // Windows Internet Connection Sharing always uses 192.168.137.1.
  if (ip == '192.168.137.1') score += 30;

  // Hotspot hosts are normally the first address in their subnet.
  if (ip.endsWith('.1')) score += 10;

  return score;
}

bool _isUsableIpv4(String ip) {
  final parts = ip.split('.');
  if (parts.length != 4) return false;
  final octets = <int>[];
  for (final part in parts) {
    final value = int.tryParse(part);
    if (value == null || value < 0 || value > 255) return false;
    octets.add(value);
  }
  if (octets[0] == 127 || octets[0] == 0) return false;
  if (octets[0] == 169 && octets[1] == 254) return false;
  return true;
}

bool _is172Private(String ip) {
  final parts = ip.split('.');
  if (parts.length != 4 || parts[0] != '172') return false;
  final second = int.tryParse(parts[1]);
  return second != null && second >= 16 && second <= 31;
}

bool _isCgnat(String ip) {
  final parts = ip.split('.');
  if (parts.length != 4 || parts[0] != '100') return false;
  final second = int.tryParse(parts[1]);
  return second != null && second >= 64 && second <= 127;
}
