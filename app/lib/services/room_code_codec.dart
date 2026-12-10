class HostEndpoint {
  final String ip;
  final int port;
  const HostEndpoint(this.ip, this.port);
}

class RoomCodeCodec {
  static const int defaultPort = 8765;

  /// Cleans up a code typed by hand.
  ///
  /// The host header shows `ROOM 1HGE14A`, the share dialog spaces the digits
  /// out, and mobile keyboards like to substitute en dashes. All of those are
  /// still the same code, so strip the label/whitespace and fold the dash
  /// variants before parsing.
  static String normalize(String input) {
    var value = input.trim().toUpperCase();
    value = value.replaceFirst(RegExp(r'^ROOM[\s:=\-–—]+'), '');
    value = value.replaceAll(RegExp(r'[\u2010-\u2015\u2212]'), '-');
    value = value.replaceAll(RegExp(r'\s+'), '');
    return value;
  }

  static bool _isValidIpv4(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return false;
    for (final p in parts) {
      final octet = int.tryParse(p);
      if (octet == null || octet < 0 || octet > 255) return false;
    }
    return true;
  }

  /// Encodes an IPv4 address + port into a short uppercase room code.
  /// Standard port (8765) produces a 7-char Base36 code (e.g., 192.168.1.42 -> 1HGE14A).
  static String encode(String ip, {int port = defaultPort}) {
    final parts = ip.split('.');
    if (parts.length != 4) return '$ip:$port';
    int val = 0;
    for (final p in parts) {
      final octet = int.tryParse(p);
      if (octet == null || octet < 0 || octet > 255) return '$ip:$port';
      val = (val << 8) | octet;
    }
    final ipCode = val.toRadixString(36).toUpperCase().padLeft(7, '0');
    if (port == defaultPort) return ipCode;
    return '$ipCode-${port.toRadixString(36).toUpperCase()}';
  }

  /// Decodes a room code (or raw "IP" / "IP:PORT") back to HostEndpoint.
  static HostEndpoint? decode(String input) {
    final trimmed = normalize(input);
    if (trimmed.isEmpty) return null;

    if (trimmed.contains('.')) {
      final pieces = trimmed.split(':');
      final ip = pieces[0];
      if (!_isValidIpv4(ip)) return null;
      final port = pieces.length > 1 ? int.tryParse(pieces[1]) ?? defaultPort : defaultPort;
      return HostEndpoint(ip, port);
    }

    final parts = trimmed.split('-');
    var ipCode = parts[0];
    var port = parts.length > 1 ? int.tryParse(parts[1], radix: 36) : null;

    // A port-bearing code whose dash was typed as a space (or left out)
    // arrives merged: the IP part is always padded to 7 base36 characters.
    if (parts.length == 1 && ipCode.length > 7) {
      final possiblePort = int.tryParse(ipCode.substring(7), radix: 36);
      if (possiblePort != null && possiblePort > 0 && possiblePort <= 65535) {
        port = possiblePort;
        ipCode = ipCode.substring(0, 7);
      }
    }

    final ipVal = int.tryParse(ipCode, radix: 36);
    if (ipVal == null || ipVal < 0 || ipVal > 0xFFFFFFFF) return null;

    final b1 = (ipVal >> 24) & 0xFF;
    final b2 = (ipVal >> 16) & 0xFF;
    final b3 = (ipVal >> 8) & 0xFF;
    final b4 = ipVal & 0xFF;
    return HostEndpoint('$b1.$b2.$b3.$b4', port ?? defaultPort);
  }
}
