import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'update_downloader_stub.dart'
    if (dart.library.io) 'update_downloader_io.dart';

class AppUpdateInfo {
  final String versionTag;
  final String releaseUrl;
  final String? assetName;
  final String? assetDownloadUrl;
  final int? assetSize;
  final String? localFilePath;

  const AppUpdateInfo({
    required this.versionTag,
    required this.releaseUrl,
    this.assetName,
    this.assetDownloadUrl,
    this.assetSize,
    this.localFilePath,
  });

  AppUpdateInfo copyWith({String? localFilePath}) => AppUpdateInfo(
        versionTag: versionTag,
        releaseUrl: releaseUrl,
        assetName: assetName,
        assetDownloadUrl: assetDownloadUrl,
        assetSize: assetSize,
        localFilePath: localFilePath ?? this.localFilePath,
      );
}

class UpdateService extends ChangeNotifier {
  /// Only used before [init] has read the installed build's version, and on a
  /// platform where package_info_plus cannot report it. Keep in step with
  /// pubspec's `version:`.
  static const String fallbackVersion = '1.8.1';

  static const String latestApiUrl =
      'https://api.github.com/repos/katrate/streamsync/releases/latest';

  AppUpdateInfo? _availableUpdate;
  bool _isChecking = false;
  bool _isInstalling = false;
  bool _initialized = false;
  String _currentVersion = fallbackVersion;
  String? _status;
  double? _downloadProgress;

  AppUpdateInfo? get availableUpdate => _availableUpdate;
  bool get isChecking => _isChecking;
  bool get isInstalling => _isInstalling;
  String get currentVersion => _currentVersion;
  String? get status => _status;
  double? get downloadProgress => _downloadProgress;

  /// Reads the version of the *running* build.
  ///
  /// This is what stops an already-updated app from offering the same update
  /// again: the old build hardcoded the version it was written for.
  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final package = await PackageInfo.fromPlatform();
      final version = package.version.trim();
      if (version.isNotEmpty) _currentVersion = version;
    } catch (_) {
      // Keep the fallback; the check below still works against it.
    }
    await checkForUpdatesInBackground();
  }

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

  /// Release asset this build can install. Must match what the release
  /// workflow uploads (see .github/workflows/build-apps.yml).
  String? _expectedAssetName() {
    if (kIsWeb) return null;
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return 'StreamSync-Android.apk';
      case TargetPlatform.windows:
        return 'StreamSync-Windows-Setup.exe';
      case TargetPlatform.macOS:
        return 'StreamSync-macOS.dmg';
      case TargetPlatform.iOS:
        return 'StreamSync-iOS.ipa';
      default:
        return null;
    }
  }

  Future<void> checkForUpdatesInBackground() async {
    if (_isChecking || _isInstalling || kIsWeb) return;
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
      if (tag.isEmpty || !isNewerVersion(tag, _currentVersion)) return;

      final wantedName = _expectedAssetName();
      String? downloadUrl;
      String? matchedName;
      int? assetSize;
      final assets = data['assets'] as List<dynamic>? ?? [];
      for (final item in assets) {
        if (item is Map) {
          final name = item['name'] as String? ?? '';
          if (wantedName != null && name == wantedName) {
            matchedName = name;
            downloadUrl = item['browser_download_url'] as String?;
            assetSize = (item['size'] as num?)?.toInt();
            break;
          }
        }
      }

      // Download eagerly so the Update button only has to install. A failure
      // here is not fatal: installOrOpenUpdate() retries before giving up.
      String? localPath;
      if (downloadUrl != null && matchedName != null) {
        localPath = await downloadUpdateAsset(
          downloadUrl,
          matchedName,
          expectedBytes: assetSize,
        );
      }

      _availableUpdate = AppUpdateInfo(
        versionTag: tag,
        releaseUrl: htmlUrl,
        assetName: matchedName,
        assetDownloadUrl: downloadUrl,
        assetSize: assetSize,
        localFilePath: localPath,
      );
      _status = null;
      notifyListeners();
    } catch (_) {
      // Silent in background
    } finally {
      _isChecking = false;
    }
  }

  /// Downloads (if needed), installs and relaunches — one button, no file
  /// handling by the user.
  Future<void> installOrOpenUpdate() async {
    final info = _availableUpdate;
    if (info == null || _isInstalling) return;

    _isInstalling = true;
    _status = 'Preparing update…';
    _downloadProgress = null;
    notifyListeners();

    try {
      var path = info.localFilePath;
      if (path == null && info.assetDownloadUrl != null && info.assetName != null) {
        _status = 'Downloading ${info.assetName}…';
        notifyListeners();
        path = await downloadUpdateAsset(
          info.assetDownloadUrl!,
          info.assetName!,
          expectedBytes: info.assetSize,
          onProgress: (progress) {
            _downloadProgress = progress;
            notifyListeners();
          },
        );
        if (path != null) {
          _availableUpdate = info.copyWith(localFilePath: path);
        }
      }

      if (path == null) {
        _status = 'Download failed — opening the release page…';
        notifyListeners();
        await launchUrl(
          Uri.parse(info.releaseUrl),
          mode: LaunchMode.externalApplication,
        );
        return;
      }

      _status = switch (defaultTargetPlatform) {
        TargetPlatform.windows => 'Installing… StreamSync will restart.',
        TargetPlatform.macOS => 'Opening the installer…',
        TargetPlatform.android => 'Opening the download…',
        _ => 'Opening the release page…',
      };
      _downloadProgress = null;
      notifyListeners();

      final started = await installUpdate(path);
      if (!started) {
        await launchUrl(
          Uri.parse(info.releaseUrl),
          mode: LaunchMode.externalApplication,
        );
      }
    } catch (_) {
      _status = 'Update failed — opening the release page…';
      notifyListeners();
      try {
        await launchUrl(
          Uri.parse(info.releaseUrl),
          mode: LaunchMode.externalApplication,
        );
      } catch (_) {}
    } finally {
      _isInstalling = false;
      notifyListeners();
    }
  }
}
