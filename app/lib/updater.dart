import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'app_log.dart';
import 'device.dart';
import 'settings.dart' show AppState;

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

  /// Your tracker, when it hands out updates (it keeps the GitHub token, so
  /// devices don't need one).
  final String? serverUrl;
  final String? serverToken;

  Updater(this.githubToken, {this.serverUrl, this.serverToken});

  /// Builds an updater that goes through your server when it can.
  factory Updater.forApp(AppState app) {
    // Not over the server's public (Tailscale Funnel) address: that relay is
    // slow for a 100+ MB download, and the repo is public, so devices there
    // fetch updates straight from GitHub.
    final viaServer = app.tracker != null &&
        app.trackerFeatures.contains('updates') &&
        !app.trackerUrl.startsWith('https://');
    return Updater(app.githubToken,
        serverUrl: viaServer ? app.trackerUrl.replaceFirst(RegExp(r'/+$'), '') : null,
        serverToken: viaServer ? app.trackerToken : null);
  }

  bool get _viaServer => serverUrl != null && serverUrl!.isNotEmpty;

  Map<String, String> get _headers => _viaServer
      ? {'Authorization': 'Bearer ${serverToken ?? ''}', 'User-Agent': 'StreamPlayer'}
      : {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'StreamPlayer',
          if (githubToken != null && githubToken!.isNotEmpty) 'Authorization': 'Bearer $githubToken',
        };

  static bool get supported => (Platform.isWindows || Platform.isAndroid) && kBuildNumber > 0;

  /// Returns the newer build, or null if this one is current.
  /// Throws with a readable message when GitHub can't be reached.
  Future<UpdateInfo?> check() async {
    if (_viaServer) {
      final res = await http
          .get(Uri.parse('$serverUrl/updates/latest?platform=${Platform.isAndroid ? 'android' : 'windows'}'),
              headers: _headers)
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) {
        String msg = 'Your server returned ${res.statusCode}';
        try {
          msg = '${(jsonDecode(res.body) as Map)['detail']}';
        } catch (_) {}
        throw Exception(msg);
      }
      final j = jsonDecode(res.body) as Map<String, dynamic>;
      final build = (j['build'] as num?)?.toInt() ?? 0;
      final asset = j['asset'] as String?;
      if (build <= kBuildNumber || asset == null) return null;
      return UpdateInfo(build, '$serverUrl/updates/download/${Uri.encodeComponent(asset)}',
          (j['size'] as num?)?.toInt() ?? 0);
    }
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
        // Only this device's app download, never the server zip.
        .where((a) =>
            '${a['name']}'.startsWith('StreamPlayer') &&
            '${a['name']}'.endsWith(Platform.isAndroid ? '.apk' : '.zip'))
        .firstOrNull;
    if (asset == null) return null;
    return UpdateInfo(build, asset['url'] as String, (asset['size'] as num).toInt());
  }

  /// Downloads the update, then hands over to a small script that waits for
  /// this app to close, copies the new files in, and starts it again.
  Future<void> install(UpdateInfo info, {void Function(double)? onProgress}) async {
    if (Platform.isAndroid) return _installAndroid(info, onProgress);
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
      final script = File('${dir.path}\\apply-update.cmd');
      // Values are written into the script (not passed as arguments) so paths
      // with spaces survive cmd.exe's quoting rules.
      await script.writeAsString(_script(
        zip: zip.path,
        dest: installDir,
        appPid: pid,
        exe: exeName,
      ));
      // `start /min` gives the script its own minimized console, so its
      // helper commands don't flash windows, and it outlives this app.
      await Process.start('cmd.exe', ['/c', 'start', '/min', 'cmd', '/c', script.path],
          mode: ProcessStartMode.detached);
      AppLog.closing();
      exit(0);
    } finally {
      client.close();
    }
  }

  /// Android: download the APK and hand it to Android's installer, which
  /// asks you to confirm. The app restarts as the new version.
  Future<void> _installAndroid(UpdateInfo info, void Function(double)? onProgress) async {
    if (!await Device.canInstallApks()) {
      await Device.openInstallSettings();
      throw Exception('Turn on "Allow from this source" for Stream Player in the screen that just opened, '
          'then come back and press Update again.');
    }
    final file = File('${Device.cacheDir}${Platform.pathSeparator}update.apk');
    final client = http.Client();
    try {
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
      final sink = file.openWrite();
      final total = res.contentLength ?? info.size;
      var got = 0;
      await for (final chunk in res.stream) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0) onProgress?.call(got / total);
      }
      await sink.close();
    } finally {
      client.close();
    }
    await Device.installApk(file.path);
  }

  static File get _logFile =>
      File('${Platform.environment['TEMP'] ?? Directory.systemTemp.path}\\streamplayer-update.log');

  /// The outcome of the last update attempt, shown once after restarting.
  /// Returns null when there's nothing to report.
  static Future<String?> takeLastResult() async {
    if (!Platform.isWindows) return null;
    try {
      final f = _logFile;
      if (!await f.exists()) return null;
      final text = (await f.readAsString()).trim();
      await f.delete();
      return text.isEmpty ? null : text;
    } catch (_) {
      return null;
    }
  }

  static String _esc(String v) => v.replaceAll('%', '%%');

  static String _script({
    required String zip,
    required String dest,
    required int appPid,
    required String exe,
  }) =>
      '''
@echo off
setlocal
set "ZIP=${_esc(zip)}"
set "DEST=${_esc(dest)}"
set "APPPID=$appPid"
set "EXE=${_esc(exe)}"
set "LOG=%TEMP%\\streamplayer-update.log"
echo [%DATE% %TIME%] Update started, installing into "%DEST%" > "%LOG%"
set /a TRIES=0
:wait
tasklist /FI "PID eq %APPPID%" 2>nul | find "%APPPID%" >nul
if errorlevel 1 goto extract
set /a TRIES+=1
if %TRIES% geq 30 goto extract
ping -n 2 127.0.0.1 >nul
goto wait
:extract
ping -n 2 127.0.0.1 >nul
tar -xf "%ZIP%" -C "%DEST%" >> "%LOG%" 2>&1
if errorlevel 1 (
  echo [%DATE% %TIME%] Update failed: could not write the new files into "%DEST%" >> "%LOG%"
) else (
  echo [%DATE% %TIME%] Update installed >> "%LOG%"
)
start "" /D "%DEST%" "%DEST%\\%EXE%"
'''.replaceAll('\n', '\r\n');
}
