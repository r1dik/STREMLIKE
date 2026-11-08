import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:local_notifier/local_notifier.dart';

import 'addon_client.dart';
import 'models.dart';
import 'stream_picker.dart';

enum DlStatus { queued, downloading, paused, done, failed }

class DownloadItem {
  final String videoId;
  final String metaId;
  final String type;
  final String name; // show or movie name
  final int? season;
  final int? episode;
  final String? episodeTitle;
  final String? poster;
  final String url;
  final Map<String, String> headers;
  final String filePath;
  final String? quality; // e.g. "1080p · HEVC · 1.2 GB"
  int total;
  int received;
  DlStatus status;
  String? error;
  int speed = 0; // bytes per second, while downloading

  DownloadItem({
    required this.videoId,
    required this.metaId,
    required this.type,
    required this.name,
    this.season,
    this.episode,
    this.episodeTitle,
    this.poster,
    required this.url,
    this.headers = const {},
    required this.filePath,
    this.quality,
    this.total = 0,
    this.received = 0,
    this.status = DlStatus.queued,
    this.error,
  });

  double? get progress => total > 0 ? (received / total).clamp(0.0, 1.0) : null;

  Map<String, dynamic> toJson() => {
        'videoId': videoId,
        'metaId': metaId,
        'type': type,
        'name': name,
        'season': season,
        'episode': episode,
        'episodeTitle': episodeTitle,
        'poster': poster,
        'url': url,
        'headers': headers,
        'filePath': filePath,
        'quality': quality,
        'total': total,
        'received': received,
        'status': status.name,
        'error': error,
      };

  factory DownloadItem.fromJson(Map<String, dynamic> j) => DownloadItem(
        videoId: j['videoId'] as String,
        metaId: j['metaId'] as String,
        type: j['type'] as String,
        name: j['name'] as String,
        season: j['season'] as int?,
        episode: j['episode'] as int?,
        episodeTitle: j['episodeTitle'] as String?,
        poster: j['poster'] as String?,
        url: j['url'] as String,
        headers: Map<String, String>.from(j['headers'] as Map? ?? {}),
        filePath: j['filePath'] as String,
        quality: j['quality'] as String?,
        total: (j['total'] as num?)?.toInt() ?? 0,
        received: (j['received'] as num?)?.toInt() ?? 0,
        status: DlStatus.values.firstWhere((s) => s.name == j['status'],
            orElse: () => DlStatus.paused),
        error: j['error'] as String?,
      );
}

/// Downloads episodes and movies to a folder so they play without internet.
/// Two at a time; interrupted downloads continue where they stopped.
class DownloadManager extends ChangeNotifier {
  static const maxParallel = 2;
  final List<DownloadItem> items = [];
  final Map<String, http.Client> _active = {};
  String folder = '';
  Timer? _notifyThrottle;

  static String get defaultFolder {
    final home = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? '.';
    return '$home${Platform.pathSeparator}Videos${Platform.pathSeparator}Stream Player';
  }

  File get _stateFile {
    final base = Platform.environment['APPDATA'] ?? Platform.environment['HOME'] ?? '.';
    return File('$base${Platform.pathSeparator}StreamPlayer${Platform.pathSeparator}downloads.json');
  }

  Future<void> load(String folderSetting) async {
    folder = folderSetting.isEmpty ? defaultFolder : folderSetting;
    try {
      final f = _stateFile;
      if (await f.exists()) {
        final list = jsonDecode(await f.readAsString()) as List;
        items
          ..clear()
          ..addAll(list.cast<Map<String, dynamic>>().map(DownloadItem.fromJson));
        // Anything that was running when the app closed carries on.
        for (final i in items) {
          if (i.status == DlStatus.downloading) i.status = DlStatus.queued;
          if (i.status == DlStatus.done && !File(i.filePath).existsSync()) {
            i.status = DlStatus.failed;
            i.error = 'File was moved or deleted';
          }
        }
      }
    } catch (_) {}
    notifyListeners();
    _pump();
  }

  Future<void> _save() async {
    try {
      final f = _stateFile;
      await f.parent.create(recursive: true);
      await f.writeAsString(jsonEncode(items.map((i) => i.toJson()).toList()));
    } catch (_) {}
  }

  void _changed({bool now = false}) {
    if (now) {
      _notifyThrottle?.cancel();
      _notifyThrottle = null;
      notifyListeners();
      _save();
      return;
    }
    _notifyThrottle ??= Timer(const Duration(milliseconds: 500), () {
      _notifyThrottle = null;
      notifyListeners();
      _save();
    });
  }

  DownloadItem? find(String videoId) => items.where((i) => i.videoId == videoId).firstOrNull;
  DownloadItem? finished(String videoId) {
    final i = find(videoId);
    return i != null && i.status == DlStatus.done && File(i.filePath).existsSync() ? i : null;
  }

  static String _safe(String s) =>
      s.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

  /// Picks the best stream for this video and queues it.
  /// Returns a message for the user.
  Future<String> add({
    required AddonClient addons,
    required List<Manifest> manifests,
    required PickPrefs prefs,
    ReleaseMemory? prefer,
    required String type,
    required MetaDetail meta,
    Episode? episode,
    /// Ranked streams from elsewhere (your server); otherwise asks the addons here.
    Future<List<StreamItem>> Function()? rankedStreams,
  }) async {
    final videoId = episode?.id ?? meta.id;
    final existing = find(videoId);
    if (existing != null && existing.status != DlStatus.failed) {
      return '${existing.status == DlStatus.done ? 'Already downloaded' : 'Already in your downloads'}';
    }
    if (existing != null) items.remove(existing);

    StreamItem? best;
    if (rankedStreams != null) best = (await rankedStreams()).firstOrNull;
    if (best == null) {
      final results = await Future.wait(addons.streams(manifests, type, videoId));
      final ordered = [
        for (final m in manifests)
          ...results.where((r) => r.addon.transportUrl == m.transportUrl).expand((r) => r.streams),
      ];
      best = rankStreams(ordered, prefs, prefer: prefer).firstOrNull;
    }
    if (best == null) return 'No downloadable stream found';

    var ext = '.mkv';
    final hint = (best.filename ?? Uri.tryParse(best.url!)?.path ?? '').toLowerCase();
    for (final e in ['.mkv', '.mp4', '.avi', '.m4v', '.webm', '.ts']) {
      if (hint.endsWith(e)) ext = e;
    }
    final label = episode == null
        ? _safe(meta.name)
        : _safe('${meta.name} - ${episode.season != null ? 'S${episode.season.toString().padLeft(2, '0')}' : ''}'
            'E${(episode.episode ?? 0).toString().padLeft(2, '0')}'
            '${episode.title.isNotEmpty ? ' - ${episode.title}' : ''}');
    final dir = episode == null
        ? folder
        : '$folder${Platform.pathSeparator}${_safe(meta.name)}';

    items.add(DownloadItem(
      videoId: videoId,
      metaId: meta.id,
      type: type,
      name: meta.name,
      season: episode?.season,
      episode: episode?.episode,
      episodeTitle: episode?.title,
      poster: meta.poster,
      url: best.url!,
      headers: best.requestHeaders,
      filePath: '$dir${Platform.pathSeparator}$label$ext',
      quality: describeStream(best),
    ));
    _changed(now: true);
    _pump();
    return 'Downloading ${episode == null ? meta.name : label}';
  }

  void _pump() {
    final running = items.where((i) => i.status == DlStatus.downloading).length;
    var slots = maxParallel - running;
    for (final i in items.where((i) => i.status == DlStatus.queued)) {
      if (slots-- <= 0) break;
      _run(i);
    }
  }

  Future<void> _run(DownloadItem i) async {
    i.status = DlStatus.downloading;
    i.error = null;
    _changed(now: true);
    final client = http.Client();
    _active[i.videoId] = client;
    IOSink? sink;
    try {
      final file = File(i.filePath);
      await file.parent.create(recursive: true);
      final have = await file.exists() ? await file.length() : 0;
      final req = http.Request('GET', Uri.parse(i.url))..headers.addAll(i.headers);
      if (have > 0) req.headers['Range'] = 'bytes=$have-';
      final res = await client.send(req);
      if (res.statusCode != 200 && res.statusCode != 206) {
        throw Exception('server answered ${res.statusCode}');
      }
      final resuming = res.statusCode == 206 && have > 0;
      i.received = resuming ? have : 0;
      final len = res.contentLength ?? 0;
      i.total = len > 0 ? (resuming ? have + len : len) : 0;
      sink = file.openWrite(mode: resuming ? FileMode.append : FileMode.write);

      var windowStart = DateTime.now(), windowBytes = 0;
      await for (final chunk in res.stream) {
        sink.add(chunk);
        i.received += chunk.length;
        windowBytes += chunk.length;
        final ms = DateTime.now().difference(windowStart).inMilliseconds;
        if (ms >= 1000) {
          i.speed = windowBytes * 1000 ~/ ms;
          windowStart = DateTime.now();
          windowBytes = 0;
        }
        _changed();
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (i.total > 0 && i.received < i.total) throw Exception('connection dropped');
      // Tiny files are usually a debrid error clip, not the video.
      if (i.received < 5 * 1024 * 1024) throw Exception('the server sent an error instead of the video');
      i.status = DlStatus.done;
      i.speed = 0;
      _notifyDone(i);
    } catch (e) {
      await sink?.close();
      if (i.status == DlStatus.downloading) {
        // Paused or cancelled by you shows as such; anything else is an error.
        i.status = DlStatus.failed;
        i.error = '$e'.replaceFirst('Exception: ', '');
      }
      i.speed = 0;
    } finally {
      client.close();
      _active.remove(i.videoId);
      _changed(now: true);
      _pump();
    }
  }

  void _notifyDone(DownloadItem i) {
    if (!Platform.isWindows) return;
    try {
      LocalNotification(
        title: 'Download finished',
        body: i.episode == null ? i.name : '${i.name} - E${i.episode} ${i.episodeTitle ?? ''}'.trim(),
      ).show();
    } catch (_) {}
  }

  void pause(DownloadItem i) {
    if (i.status == DlStatus.downloading || i.status == DlStatus.queued) {
      i.status = DlStatus.paused;
      _active.remove(i.videoId)?.close();
      _changed(now: true);
      _pump();
    }
  }

  void resume(DownloadItem i) {
    if (i.status == DlStatus.paused || i.status == DlStatus.failed) {
      i.status = DlStatus.queued;
      _changed(now: true);
      _pump();
    }
  }

  /// Stops it (if running) and deletes the file.
  Future<void> remove(DownloadItem i) async {
    final wasRunning = _active.containsKey(i.videoId);
    i.status = DlStatus.paused;
    _active.remove(i.videoId)?.close();
    // Give the download a moment to let go of the file before deleting it.
    if (wasRunning) await Future<void>.delayed(const Duration(milliseconds: 800));
    items.remove(i);
    _changed(now: true);
    try {
      final f = File(i.filePath);
      if (await f.exists()) await f.delete();
      final dir = f.parent;
      if (dir.path != folder && await dir.exists() && dir.listSync().isEmpty) await dir.delete();
    } catch (_) {}
    _pump();
  }

  Future<void> openFolder([String? path]) async {
    final dir = path ?? folder;
    await Directory(dir).create(recursive: true);
    if (Platform.isWindows) await Process.run('explorer', [dir]);
  }
}
