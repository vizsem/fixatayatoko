import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

class AppUpdateInfo {
  final bool hasUpdate;
  final String currentVersion;
  final String latestVersion;
  final String? downloadUrl;
  final String releaseNotes;

  const AppUpdateInfo({
    required this.hasUpdate,
    required this.currentVersion,
    required this.latestVersion,
    this.downloadUrl,
    this.releaseNotes = '',
  });
}

class AppUpdaterService {
  AppUpdaterService._();

  static const String currentVersion = '1.0.3';
  static const String githubReleasesUrl =
      'https://api.github.com/repos/vizsem/fixatayatoko/releases?per_page=10';

  static int _compareVersions(String a, String b) {
    final cleanA = a.replaceFirst(RegExp(r'^[^0-9]*'), '');
    final cleanB = b.replaceFirst(RegExp(r'^[^0-9]*'), '');
    final pa = cleanA.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final pb = cleanB.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    for (var i = 0; i < 3; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) return va.compareTo(vb);
    }
    return 0;
  }

  static Future<AppUpdateInfo> checkForUpdate() async {
    final resp = await http
        .get(
          Uri.parse(githubReleasesUrl),
          headers: {'Accept': 'application/vnd.github+json'},
        )
        .timeout(const Duration(seconds: 10));

    if (resp.statusCode == 404) {
      return const AppUpdateInfo(
        hasUpdate: false,
        currentVersion: currentVersion,
        latestVersion: currentVersion,
        releaseNotes: 'Belum ada rilis di GitHub Releases.',
      );
    }
    if (resp.statusCode >= 400) {
      throw Exception('Gagal cek pembaruan (HTTP ${resp.statusCode})');
    }

    final releases = jsonDecode(resp.body) as List<dynamic>;
    for (final rawRel in releases) {
      final rel = Map<String, dynamic>.from(rawRel as Map);
      final tag = (rel['tag_name'] ?? '').toString();
      final assets = (rel['assets'] as List<dynamic>? ?? []);
      String? apkUrl;
      for (final rawAsset in assets) {
        final a = Map<String, dynamic>.from(rawAsset as Map);
        final name = (a['name'] ?? '').toString().toLowerCase();
        if (name.contains('admin-rak') && name.endsWith('.apk')) {
          apkUrl = (a['browser_download_url'] ?? '').toString();
          break;
        }
      }
      if (apkUrl != null && apkUrl.isNotEmpty) {
        final isNewer = _compareVersions(tag, currentVersion) > 0;
        return AppUpdateInfo(
          hasUpdate: isNewer,
          currentVersion: currentVersion,
          latestVersion: tag,
          downloadUrl: apkUrl,
          releaseNotes: (rel['body'] ?? '').toString(),
        );
      }
    }

    return const AppUpdateInfo(
      hasUpdate: false,
      currentVersion: currentVersion,
      latestVersion: currentVersion,
      releaseNotes: 'Belum ada rilis APK Admin Rak.',
    );
  }

  static Future<void> openDownload(String downloadUrl) async {
    await launchUrl(Uri.parse(downloadUrl), mode: LaunchMode.externalApplication);
  }
}

