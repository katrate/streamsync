import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'update_downloader_stub.dart' if (dart.library.io) 'update_downloader_io.dart';

class AppUpdateInfo {
  final String versionTag;
  final String releaseUrl;
  final String? assetName;
  final String? assetDownloadUrl;
  final String? localFilePath;

  const AppUpdateInfo({
    required this.versionTag,
    required this.releaseUrl,
    this.assetName,
    this.assetDownloadUrl,
    this.localFilePath,
  });
}

class UpdateService extends ChangeNotifier {
  static const String currentVersion = '1.2';
  static const String latestApiUrl =
      'https://api.github.com/repos/katrate/streamsync/releases/latest';

  AppUpdateInfo? _availableUpdate;
  bool _isChecking = false;

  AppUpdateInfo? get availableUpdate => _availableUpdate;
  bool get isChecking => _isChecking;

  static List<int> _parseVersion(String tag) {
    final clean = tag.trim().toLowerCase().replaceFirst(RegExp(r'^v'), '');
    return clean
        .split('.')
        .map((part) => int.tryParse(part.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
        .toList();
  }

  static bool isNewerVersion(String remoteTag, String localVersion) {
    final r = _parseVersion(remoteTag);
    final l = _parseVersion(localVersion);
    final len = r.length > l.length ? r.length : l.length;
    for (int i = 0; i < len; i++) {
      final rv = i < r.length ? r[i] : 0;
      final lv = i < l.length ? l[i] : 0;
      if (rv > lv) return true;
      if (rv < lv) return false;
    }
    return false;
  }

  String? _expectedAssetName() {
    if (kIsWeb) return null;
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return 'StreamSync-Android.apk';
      case TargetPlatform.windows:
        return 'StreamSync-Windows-setup.zip';
      case TargetPlatform.linux:
        return 'StreamSync-Linux-setup.tar.gz';
      case TargetPlatform.macOS:
        return 'StreamSync-macOS.zip';
      case TargetPlatform.iOS:
        return 'StreamSync-iOS.ipa';
      default:
        return null;
    }
  }

  Future<void> checkForUpdatesInBackground() async {
    if (_isChecking || kIsWeb) return;
    _isChecking = true;
    try {
      final res = await http
          .get(
            Uri.parse(latestApiUrl),
            headers: const {'Accept': 'application/vnd.github+json'},
          )
          .timeout(const Duration(seconds: 10));

      if (res.statusCode != 200) return;
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final tag = (data['tag_name'] as String? ?? '').trim();
      final htmlUrl = (data['html_url'] as String? ?? '').trim();
      if (tag.isEmpty || !isNewerVersion(tag, currentVersion)) return;

      final wantedName = _expectedAssetName();
      String? downloadUrl;
      String? matchedName;
      final assets = data['assets'] as List<dynamic>? ?? [];
      for (final item in assets) {
        if (item is Map) {
          final name = item['name'] as String? ?? '';
          if (wantedName != null && name == wantedName) {
            matchedName = name;
            downloadUrl = item['browser_download_url'] as String?;
            break;
          }
        }
      }

      String? localPath;
      if (downloadUrl != null && matchedName != null) {
        localPath = await downloadUpdateAsset(downloadUrl, matchedName);
      }

      _availableUpdate = AppUpdateInfo(
        versionTag: tag,
        releaseUrl: htmlUrl,
        assetName: matchedName,
        assetDownloadUrl: downloadUrl,
        localFilePath: localPath,
      );
      notifyListeners();
    } catch (_) {
      // Silent in background
    } finally {
      _isChecking = false;
    }
  }

  Future<void> installOrOpenUpdate() async {
    final info = _availableUpdate;
    if (info == null) return;

    if (info.localFilePath != null) {
      final opened = await openDownloadedUpdate(info.localFilePath!);
      if (opened) return;
    }

    final url = info.assetDownloadUrl ?? info.releaseUrl;
    if (url.isNotEmpty) {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    }
  }
}
