import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

Future<String?> downloadUpdateAsset(String url, String fileName) async {
  try {
    final dir = await getTemporaryDirectory();
    final target = File('${dir.path}${Platform.pathSeparator}$fileName');
    if (await target.exists() && await target.length() > 1024 * 100) {
      return target.path;
    }

    final req = http.Request('GET', Uri.parse(url));
    final res = await http.Client().send(req);
    if (res.statusCode != 200) return null;

    final sink = target.openWrite();
    await res.stream.pipe(sink);
    await sink.flush();
    await sink.close();
    return target.path;
  } catch (_) {
    return null;
  }
}

Future<bool> openDownloadedUpdate(String filePath) async {
  try {
    if (Platform.isWindows) {
      await Process.start('explorer.exe', ['/select,', filePath]);
      return true;
    }
    if (Platform.isMacOS) {
      await Process.start('open', ['-R', filePath]);
      return true;
    }
  } catch (_) {}
  return false;
}
