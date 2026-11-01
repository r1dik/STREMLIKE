import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Set at build time by the GitHub workflow (--dart-define).
const int kBuildNumber = int.fromEnvironment('BUILD_NUMBER');
const String kRepo = String.fromEnvironment('REPO', defaultValue: 'r1dik/STREMLIKE');

class UpdateInfo {
  final int build;
  final String assetApiUrl;
  final int size;
  UpdateInfo(this.build, this.assetApiUrl, this.size);
}

/// Checks the repo's "latest" release and installs it in place.
class Updater {
  final String? githubToken; // only needed while the repo is private
  Updater(this.githubToken);

  Map<String, String> get _headers => {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'StreamPlayer',
        if (githubToken != null && githubToken!.isNotEmpty)
          'Authorization': 'Bearer $githubToken',
      };

  static bool get supported => Platform.isWindows && kBuildNumber > 0;

  /// Returns the newer build, or null if this one is current.
  /// Throws with a readable message when GitHub can't be reached.
  Future<UpdateInfo?> check() async {
    final res = await http
        .get(Uri.parse('https://api.github.com/repos/$kRepo/releases/tags/latest'),
            headers: _headers)
        .timeout(const Duration(seconds: 15));
    if (res.statusCode == 404 || res.statusCode == 401) {
      throw Exception(githubToken == null || githubToken!.isEmpty
          ? 'Can\'t see the release. The repo is private: add a GitHub token in Settings, or make the repo public.'
          : 'GitHub rejected the token (${res.statusCode}).');
    }
    if (res.statusCode != 200) throw Exception('GitHub returned ${res.statusCode}');
    final j = jsonDecode(res.body) as Map<String, dynamic>;
    final m = RegExp(r'build (\d+)').firstMatch('${j['name']}');
    final build = int.tryParse(m?.group(1) ?? '') ?? 0;
    if (build <= kBuildNumber) return null;
    final asset = (j['assets'] as List)
        .cast<Map<String, dynamic>>()
        .where((a) => '${a['name']}'.endsWith('.zip'))
        .firstOrNull;
    if (asset == null) return null;
    return UpdateInfo(build, asset['url'] as String, (asset['size'] as num).toInt());
  }

  /// Downloads the update, then hands over to a small script that waits for
  /// this app to close, copies the new files in, and starts it again.
  Future<void> install(UpdateInfo info, {void Function(double)? onProgress}) async {
    final client = http.Client();
    try {
      // GitHub answers with a redirect to a signed download link; follow it
      // ourselves so the token isn't sent to the download host.
      final first = http.Request('GET', Uri.parse(info.assetApiUrl))
        ..followRedirects = false
        ..headers.addAll({..._headers, 'Accept': 'application/octet-stream'});
      var res = await client.send(first);
      if (res.isRedirect || res.statusCode == 302 || res.statusCode == 301) {
        final loc = res.headers['location'];
        await res.stream.drain<void>();
        if (loc == null) throw Exception('Download link missing');
        res = await client.send(http.Request('GET', Uri.parse(loc)));
      }
      if (res.statusCode != 200) throw Exception('Download failed (${res.statusCode})');

      final dir = await Directory.systemTemp.createTemp('streamplayer-update');
      final zip = File('${dir.path}\\update.zip');
      final sink = zip.openWrite();
      final total = res.contentLength ?? info.size;
      var got = 0;
      await for (final chunk in res.stream) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0) onProgress?.call(got / total);
      }
      await sink.close();

      final installDir = File(Platform.resolvedExecutable).parent.path;
      final exeName = Platform.resolvedExecutable.split(Platform.pathSeparator).last;
      final script = File('${dir.path}\\apply-update.ps1');
      await script.writeAsString(_script);

      await Process.start(
        'powershell.exe',
        [
          '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden',
          '-File', script.path,
          '-Zip', zip.path,
          '-Dest', installDir,
          '-AppPid', '$pid',
          '-Exe', exeName,
        ],
        mode: ProcessStartMode.detached,
      );
      exit(0);
    } finally {
      client.close();
    }
  }

  static const _script = r'''
param([string]$Zip, [string]$Dest, [int]$AppPid, [string]$Exe)
$log = Join-Path $env:TEMP "streamplayer-update.log"
try {
  Wait-Process -Id $AppPid -Timeout 30 -ErrorAction SilentlyContinue
  Start-Sleep -Seconds 1
  $tmp = Join-Path (Split-Path $Zip) "files"
  Expand-Archive -LiteralPath $Zip -DestinationPath $tmp -Force
  Copy-Item -Path (Join-Path $tmp "*") -Destination $Dest -Recurse -Force
  "Updated $(Get-Date)" | Out-File $log
} catch {
  "Update failed $(Get-Date): $_" | Out-File $log
}
Start-Process -FilePath (Join-Path $Dest $Exe) -WorkingDirectory $Dest
''';
}
