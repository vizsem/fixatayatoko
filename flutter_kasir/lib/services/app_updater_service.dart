import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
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

  static const String currentVersion = '1.0.4';
  static const String githubLatestReleaseUrl =
      'https://api.github.com/repos/vizsem/fixatayatoko/releases/latest';

  static int _compareVersions(String a, String b) {
    final pa = a.replaceFirst(RegExp(r'^[vV]'), '').split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final pb = b.replaceFirst(RegExp(r'^[vV]'), '').split('.').map((e) => int.tryParse(e) ?? 0).toList();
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
          Uri.parse(githubLatestReleaseUrl),
          headers: {'Accept': 'application/vnd.github+json'},
        )
        .timeout(const Duration(seconds: 10));

    if (resp.statusCode == 404) {
      return const AppUpdateInfo(
        hasUpdate: false,
        currentVersion: currentVersion,
        latestVersion: currentVersion,
        releaseNotes: 'Belum ada rilis resmi di GitHub Releases.',
      );
    }
    if (resp.statusCode >= 400) {
      throw Exception('Gagal cek pembaruan (HTTP ${resp.statusCode})');
    }

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final tag = (data['tag_name'] ?? currentVersion).toString();
    final assets = (data['assets'] as List<dynamic>? ?? []);
    final targetExt = Platform.isAndroid ? '.apk' : '.exe';
    String? downloadUrl;
    for (final raw in assets) {
      final a = Map<String, dynamic>.from(raw as Map);
      final name = (a['name'] ?? '').toString().toLowerCase();
      if (name.endsWith(targetExt)) {
        downloadUrl = (a['browser_download_url'] ?? '').toString();
        break;
      }
    }

    final isNewer = _compareVersions(tag, currentVersion) > 0 && downloadUrl != null && downloadUrl.isNotEmpty;
    return AppUpdateInfo(
      hasUpdate: isNewer,
      currentVersion: currentVersion,
      latestVersion: tag,
      downloadUrl: downloadUrl,
      releaseNotes: (data['body'] ?? '').toString(),
    );
  }

  static Future<void> downloadAndInstall({
    required String downloadUrl,
    void Function(double progress)? onProgress,
  }) async {
    if (Platform.isAndroid) {
      await launchUrl(Uri.parse(downloadUrl), mode: LaunchMode.externalApplication);
      return;
    }
    final client = http.Client();
    try {
      final req = http.Request('GET', Uri.parse(downloadUrl));
      final streamed = await client.send(req);
      if (streamed.statusCode >= 400) {
        throw Exception('Gagal mengunduh installer (HTTP ${streamed.statusCode})');
      }

      final totalBytes = streamed.contentLength ?? 0;
      final tempDir = await getTemporaryDirectory();
      final outPath = p.join(tempDir.path, 'ATAYATOKO-Kasir-Update.exe');
      final file = File(outPath);
      final sink = file.openWrite();

      int received = 0;
      await for (final chunk in streamed.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (totalBytes > 0 && onProgress != null) {
          onProgress((received / totalBytes).clamp(0.0, 1.0));
        }
      }
      await sink.close();

      await Process.start(
        outPath,
        ['/SILENT', '/CLOSEAPPLICATIONS'],
        mode: ProcessStartMode.detached,
      );
      exit(0);
    } finally {
      client.close();
    }
  }
}

