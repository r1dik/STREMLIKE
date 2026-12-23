import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:local_notifier/local_notifier.dart';

import 'addon_client.dart';
import 'device.dart';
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
  /// The last run of each download; the next one waits until it has let go
  /// of the file (paused and resumed straight away).
  final Map<String, Future<void>> _runs = {};

  /// A download that gets nothing for this long has lost its connection.
  static Duration stallAfter = const Duration(seconds: 90);
  String folder = '';
  Timer? _notifyThrottle;

  static String get defaultFolder => Device.videosDir;

  File get _stateFile => File('${Device.supportDir}${Platform.pathSeparator}downloads.json');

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

  bool _saving = false, _saveAgain = false;

  /// One save at a time, written beside the old list and swapped in, so
  /// quick changes (or closing the app) can't leave half a list.
  Future<void> _save() async {
    if (_saving) {
      _saveAgain = true;
      return;
    }
    _saving = true;
    try {
      do {
        _saveAgain = false;
        final f = _stateFile;
        await f.parent.create(recursive: true);
        final next = File('${f.path}.new');
        await next.writeAsString(jsonEncode(items.map((i) => i.toJson()).toList()), flush: true);
        await next.rename(f.path);
      } while (_saveAgain);
    } catch (_) {
    } finally {
      _saving = false;
    }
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
    if (existing != null) {
      items.remove(existing);
      // What it left behind may be from another release.
      await _deleteFile(existing);
    }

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

  void _run(DownloadItem i) {
    i.status = DlStatus.downloading;
    i.error = null;
    final client = http.Client();
    _active[i.videoId] = client;
    _changed(now: true);
    final before = _runs[i.videoId];
    _runs[i.videoId] = () async {
      if (before != null) await before;
      await _download(i, client);
    }();
  }

  Future<void> _download(DownloadItem i, http.Client client) async {
    // Paused, removed or started again since: this run no longer counts.
    bool current() => identical(_active[i.videoId], client);
    if (!current()) return;
    IOSink? sink;
    try {
      final file = File(i.filePath);
      await file.parent.create(recursive: true);
      // Only carry on with a file this download started.
      final have = i.received > 0 && await file.exists() ? await file.length() : 0;
      final req = http.Request('GET', Uri.parse(i.url))..headers.addAll(i.headers);
      if (have > 0) req.headers['Range'] = 'bytes=$have-';
      // Uncached links can take a while to answer.
      final res = await client.send(req).timeout(const Duration(minutes: 2));
      if (res.statusCode == 416 && have > 0) {
        // Nothing left to send: it was already complete, or the file on the
        // other side changed.
        final whole = int.tryParse((res.headers['content-range'] ?? '').split('/').last) ?? i.total;
        i.received = whole == have ? have : 0;
        i.total = whole;
        if (whole != have) throw Exception('the file changed, try again');
      } else {
        if (res.statusCode != 200 && res.statusCode != 206) {
          throw Exception('server answered ${res.statusCode}');
        }
        final resuming = res.statusCode == 206 && have > 0;
        i.received = resuming ? have : 0;
        final len = res.contentLength ?? 0;
        i.total = len > 0 ? (resuming ? have + len : len) : 0;
        sink = file.openWrite(mode: resuming ? FileMode.append : FileMode.write);

        var windowStart = DateTime.now(), windowBytes = 0;
        await for (final chunk in res.stream.timeout(stallAfter)) {
          if (!current()) return;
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
      }
      if (!current()) return;
      if (i.total > 0 && i.received < i.total) throw Exception('connection dropped');
      // Tiny files are usually a debrid error clip, not the video.
      if (i.received < 5 * 1024 * 1024) {
        // Not part of the video: a retry starts from the beginning.
        i.received = 0;
        i.total = 0;
        await _deleteFile(i);
        throw Exception('the server sent an error instead of the video');
      }
      i.status = DlStatus.done;
      _notifyDone(i);
    } catch (e) {
      // Paused or cancelled by you shows as such; anything else is an error.
      if (current() && i.status == DlStatus.downloading) {
        i.status = DlStatus.failed;
        i.error = e is TimeoutException ? 'connection dropped' : '$e'.replaceFirst('Exception: ', '');
      }
    } finally {
      try {
        await sink?.close();
      } catch (_) {}
      client.close();
      if (current()) {
        i.speed = 0;
        _active.remove(i.videoId);
        _changed(now: true);
        _pump();
      }
    }
  }

  Future<void> _deleteFile(DownloadItem i) async {
    try {
      final f = File(i.filePath);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  void _notifyDone(DownloadItem i) {
    if (Platform.isAndroid) {
      Device.notify(i.videoId.hashCode & 0x7fffffff, 'Download finished',
          i.episode == null ? i.name : '${i.name} - E${i.episode} ${i.episodeTitle ?? ''}'.trim());
      return;
    }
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
      i.speed = 0;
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
    i.status = DlStatus.paused;
    _active.remove(i.videoId)?.close();
    // Give the download a moment to let go of the file before deleting it.
    await _runs.remove(i.videoId)?.timeout(const Duration(seconds: 3), onTimeout: () {});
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
