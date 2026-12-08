import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// Downloads [url] into the temp directory and returns the local path.
///
/// When [expectedBytes] is known (the GitHub asset size) the download must end
/// exactly that long, and a cached file of any other length is discarded
/// rather than installed — a truncated installer is worse than a retry.
Future<String?> downloadUpdateAsset(
  String url,
  String fileName, {
  int? expectedBytes,
  void Function(double progress)? onProgress,
}) async {
  try {
    final dir = await getTemporaryDirectory();
    final target = File('${dir.path}${Platform.pathSeparator}$fileName');
    if (await _isComplete(target, expectedBytes)) return target.path;
    if (await target.exists()) {
      await target.delete();
    }

    final client = http.Client();
    try {
      final res = await client.send(http.Request('GET', Uri.parse(url)));
      if (res.statusCode != 200) return null;

      final total = expectedBytes ?? res.contentLength ?? 0;
      final sink = target.openWrite();
      var received = 0;
      try {
        await for (final chunk in res.stream) {
          sink.add(chunk);
          received += chunk.length;
          if (total > 0) onProgress?.call((received / total).clamp(0.0, 1.0));
        }
      } finally {
        await sink.flush();
        await sink.close();
      }

      if (total > 0 && received != total) {
        await target.delete();
        return null;
      }
      return target.path;
    } finally {
      client.close();
    }
  } catch (_) {
    return null;
  }
}

Future<bool> _isComplete(File file, int? expectedBytes) async {
  if (!await file.exists()) return false;
  final length = await file.length();
  if (expectedBytes != null && expectedBytes > 0) return length == expectedBytes;
  return length > 1024 * 100;
}

/// Hands the downloaded file to the OS. Returns true once the OS owns it.
///
/// On Windows the installer is launched silently and this process quits: Inno
/// Setup cannot replace a running StreamSync.exe. The installer's [Run] entry
/// starts the new build again when it finishes, so the user goes straight from
/// pressing Update to the updated app.
Future<bool> installUpdate(String filePath) async {
  try {
    if (Platform.isWindows) {
      if (!filePath.toLowerCase().endsWith('.exe')) {
        await Process.start('explorer.exe', ['/select,', filePath]);
        return true;
      }
      await Process.start(
        filePath,
        const [
          '/SILENT',
          '/SUPPRESSMSGBOXES',
          '/CLOSEAPPLICATIONS',
          '/RESTARTAPPLICATIONS',
          '/NORESTART',
        ],
        mode: ProcessStartMode.detached,
      );
      // Give the installer a moment to spawn before the process image goes
      // away, then get out of its way.
      Future<void>.delayed(const Duration(milliseconds: 400), () => exit(0));
      return true;
    }
    if (Platform.isMacOS) {
      // macOS has no silent install path for a plain .dmg; Finder opens it and
      // the user drops StreamSync into Applications.
      await Process.start('open', [filePath], mode: ProcessStartMode.detached);
      return true;
    }
  } catch (_) {}
  return false;
}
