import 'room_code_codec.dart';

/// Extracts a room code from anything the OS can hand the app:
///
/// - `streamsync://join?code=ABC123` (the app's own deep link)
/// - `https://streamsync-9mhl.onrender.com/?room=ABC123` (invite QR landing page)
/// - a bare code copied from the host (`ROOM ABC123`, `abc123`, ...)
class InviteLink {
  static const String scheme = 'streamsync';

  static String? codeFromUri(Uri uri) {
    String? raw;
    if (uri.scheme == scheme) {
      raw = uri.queryParameters['code'] ?? uri.queryParameters['room'];
      if (raw == null) {
        // Tolerate links that carry the code in the path instead.
        final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
        if (segments.isNotEmpty) raw = segments.last;
      }
    } else if (uri.scheme == 'http' || uri.scheme == 'https') {
      raw = uri.queryParameters['room'] ?? uri.queryParameters['code'];
    }
    if (raw == null) return null;
    final code = RoomCodeCodec.normalize(raw);
    return code.isEmpty ? null : code;
  }

  /// Parses a URI string, then falls back to treating the text itself as a
  /// room code. Used for OS handoffs that pass a plain string (Windows argv).
  static String? codeFromText(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri != null) {
      final fromUri = codeFromUri(uri);
      if (fromUri != null) return fromUri;
    }
    final code = RoomCodeCodec.normalize(trimmed);
    return code.isEmpty ? null : code;
  }
}
