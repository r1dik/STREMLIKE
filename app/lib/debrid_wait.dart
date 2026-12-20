import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'models.dart';
import 'stream_picker.dart';

/// Waiting for an uncached stream: when you pick one, your debrid service
/// (TorBox) has to download it first, and the addon answers with a short
/// "downloading, try again later" clip instead of the video. The player asks
/// the stream link itself (without playing it) to see whether it leads to
/// that clip, keeps asking until it leads to the real file, and shows
/// TorBox's progress meanwhile.

/// Clips addons send while the debrid service is still downloading:
/// AIOStreams and StremThru ("/static/downloading.mp4"), Torrentio
/// ("downloading_v2.mp4"), Comet ("uncached.mp4"), MediaFusion
/// ("torrent_not_downloaded.mp4").
const _downloadingClips = {
  'downloading.mp4',
  'downloading_v2.mp4',
  'downloading.mkv',
  'uncached.mp4',
  'torrent_not_downloaded.mp4',
  'torrent_downloading.mp4',
};

/// Error clips (AIOStreams / StremThru `/static/NAME.mp4`) and what they mean.
const _errorClips = {
  'download_failed': 'the download failed',
  'no_matching_file': 'the torrent doesn\'t have this episode',
  'store_limit_exceeded': 'the debrid account has too many downloads going',
  'payment_required': 'the debrid account needs a paid plan for this',
  'unavailable_for_legal_reasons': 'the debrid service blocked this file',
  'content_proxy_limit_reached': 'too many streams are playing at once',
  '429': 'the debrid service is getting too many requests',
  '403': 'the debrid service refused it',
  '401': 'the debrid service didn\'t accept your key',
  '500': 'the addon had an error',
};

String _lastSegment(Uri u) =>
    u.pathSegments.where((s) => s.isNotEmpty).lastOrNull?.toLowerCase() ?? '';

/// The link leads to a "still downloading" clip.
bool isDownloadingClip(Uri u) => _downloadingClips.contains(_lastSegment(u));

/// What went wrong, when the link leads to one of the addon's error clips.
String? errorClipReason(Uri u) {
  final segs = u.pathSegments.map((s) => s.toLowerCase()).toList();
  if (!segs.contains('static') && !segs.contains('exceptions')) return null;
  final last = _lastSegment(u);
  final dot = last.lastIndexOf('.');
  if (dot <= 0 || !const {'mp4', 'mkv', 'webm'}.contains(last.substring(dot + 1))) return null;
  return _errorClips[last.substring(0, dot)];
}

final _hex40 = RegExp(r'^[a-fA-F0-9]{40}$');
final _btih = RegExp(r'btih:([a-fA-F0-9]{40})');

/// The torrent's info hash, when the stream or its link carries it:
/// stream.infoHash, a 40-hex part of the path (Torrentio, Comet, StremThru)
/// or AIOStreams' file info, which is base64 JSON in the link unless it's
/// kept on the AIOStreams side.
String? infoHashOf(String? url, {String? infoHash}) {
  if (infoHash != null && _hex40.hasMatch(infoHash)) return infoHash.toLowerCase();
  if (url == null) return null;
  final mag = _btih.firstMatch(url);
  if (mag != null) return mag.group(1)!.toLowerCase();
  final u = Uri.tryParse(url);
  if (u == null) return null;
  for (final s in u.pathSegments) {
    if (_hex40.hasMatch(s)) return s.toLowerCase();
  }
  for (final s in u.pathSegments) {
    if (s.length < 24) continue;
    final decoded = _tryBase64Json(s);
    if (decoded == null) continue;
    for (final k in const ['hash', 'infoHash', 'info_hash']) {
      final v = decoded[k];
      if (v is String && _hex40.hasMatch(v)) return v.toLowerCase();
    }
  }
  return null;
}

Map<String, dynamic>? _tryBase64Json(String s) {
  try {
    var b = s.replaceAll('-', '+').replaceAll('_', '/');
    while (b.length % 4 != 0) {
      b += '=';
    }
    final text = utf8.decode(base64.decode(b), allowMalformed: false);
    if (!text.startsWith('{')) return null;
    final j = jsonDecode(text);
    return j is Map<String, dynamic> ? j : null;
  } catch (_) {
    return null;
  }
}

/// How long to wait before asking the link again: often at first (small
/// files finish fast), less often later, so the addon and TorBox aren't
/// asked again and again.
Duration nextCheckAfter(Duration waited) {
  if (waited < const Duration(minutes: 2)) return const Duration(seconds: 15);
  if (waited < const Duration(minutes: 10)) return const Duration(seconds: 30);
  return const Duration(seconds: 60);
}

/// Give up waiting after this long.
const maxDownloadWait = Duration(minutes: 60);

/// How often to ask your server for TorBox's progress.
const progressEvery = Duration(seconds: 10);

enum ProbeKind {
  /// The link leads to the real file (url = where it ends up).
  ready,
  /// Still downloading on the debrid service.
  downloading,
  /// The addon answered with an error clip (reason says which).
  failed,
  /// Couldn't tell (the server refused the check, timed out, ...): play it as usual.
  unknown,
}

class ProbeResult {
  final ProbeKind kind;
  final String? url;
  final String? reason;
  const ProbeResult(this.kind, {this.url, this.reason});
  @override
  String toString() => 'ProbeResult($kind, $reason)';
}

/// Follow the stream link's redirects by hand (a plain GET: AIOStreams
/// refuses HEAD) to see where it ends up, without downloading the video.
/// Asking the link is what makes the addon start the download, just as
/// playing it would.
Future<ProbeResult> probeStream(String url,
    {Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 90),
    HttpClient Function()? newClient}) async {
  final client = (newClient ?? HttpClient.new)()
    ..connectionTimeout = const Duration(seconds: 15);
  var at = Uri.parse(url);
  try {
    return await () async {
      for (var hop = 0; hop < 8; hop++) {
        if (isDownloadingClip(at)) return const ProbeResult(ProbeKind.downloading);
        final err = errorClipReason(at);
        if (err != null) return ProbeResult(ProbeKind.failed, reason: err);
        final req = await client.getUrl(at);
        req.followRedirects = false;
        headers.forEach(req.headers.set);
        final res = await req.close();
        final location = res.headers.value(HttpHeaders.locationHeader);
        // Don't download the body (it may be the video itself).
        unawaited(res.listen(null).cancel().catchError((_) {}));
        if (res.isRedirect && location != null) {
          at = at.resolve(location);
          continue;
        }
        if (res.statusCode >= 200 && res.statusCode < 300) {
          return ProbeResult(ProbeKind.ready, url: at.toString());
        }
        return ProbeResult(ProbeKind.unknown, reason: 'HTTP ${res.statusCode}');
      }
      return const ProbeResult(ProbeKind.unknown, reason: 'too many redirects');
    }()
        .timeout(timeout);
  } on TimeoutException {
    return const ProbeResult(ProbeKind.unknown, reason: 'timed out');
  } catch (e) {
    return ProbeResult(ProbeKind.unknown, reason: '$e');
  } finally {
    client.close(force: true);
  }
}

/// TorBox's progress on the download, from your server.
class DownloadProgress {
  final bool found;
  /// Only matched as TorBox's newest unfinished download.
  final bool guessed;
  final double? fraction; // 0-1
  final int? bytesPerSecond;
  final int? etaSeconds;
  final String? state;
  final bool finished;
  final int? seeds;
  /// Why it isn't shown: no_key, bad_key, unreachable, not_listed.
  final String? reason;
  const DownloadProgress({
    this.found = false,
    this.guessed = false,
    this.fraction,
    this.bytesPerSecond,
    this.etaSeconds,
    this.state,
    this.finished = false,
    this.seeds,
    this.reason,
  });

  factory DownloadProgress.fromJson(Map<String, dynamic> j) {
    double? frac(Object? v) {
      final d = v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
      if (d == null) return null;
      return (d > 1 ? d / 100 : d).clamp(0.0, 1.0);
    }

    int? n(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}');
    return DownloadProgress(
      found: j['found'] == true,
      guessed: j['guessed'] == true,
      fraction: frac(j['progress']),
      bytesPerSecond: n(j['speed']),
      etaSeconds: n(j['eta']),
      state: j['state']?.toString(),
      finished: j['finished'] == true,
      seeds: n(j['seeds']),
      reason: j['reason']?.toString(),
    );
  }

  bool get stalled => (state ?? '').toLowerCase().contains('stalled');

  /// e.g. "42% · 5.0 MB/s · about 3 min left".
  String get summary {
    if (!found) {
      return switch (reason) {
        'no_key' => 'Add your TorBox API key in Settings to see the progress here.',
        'bad_key' => 'TorBox didn\'t accept the API key in Settings, so there\'s no progress to show.',
        'unreachable' => 'Couldn\'t reach TorBox for the progress just now.',
        _ => 'Waiting for TorBox to start the download...',
      };
    }
    if (finished) return 'Downloaded, getting the link...';
    final st = (state ?? '').toLowerCase();
    if (st.contains('meta')) return 'TorBox is getting the torrent\'s details...';
    if (st.contains('queue')) return 'Waiting in TorBox\'s queue...';
    final parts = <String>[
      if (fraction != null) '${(fraction! * 100).floor()}%',
      if (bytesPerSecond != null && bytesPerSecond! > 0) formatSpeed(bytesPerSecond!),
      if (etaSeconds != null && etaSeconds! > 0 && etaSeconds! < 7 * 86400) formatEta(etaSeconds!),
    ];
    final line = parts.isEmpty ? 'Downloading...' : parts.join(' · ');
    if (stalled) return '$line · no seeders right now';
    return line;
  }
}

String formatSpeed(int bytesPerSecond) {
  final mb = bytesPerSecond / (1024 * 1024);
  if (mb >= 1) return '${mb.toStringAsFixed(1)} MB/s';
  return '${(bytesPerSecond / 1024).round()} KB/s';
}

String formatEta(int seconds) {
  if (seconds < 60) return 'under a minute left';
  final m = (seconds / 60).round();
  if (m < 60) return 'about $m min left';
  final h = m ~/ 60, rest = m % 60;
  return rest == 0 ? 'about $h h left' : 'about $h h $rest min left';
}

// ---------------------------------------------------------------- next episode
// Getting the next episode ready on TorBox while this one plays.

/// Far enough into this episode to start on the next one: 2 minutes in, or a
/// quarter of the way through something under 8 minutes.
bool readyNextTime(double pos, double dur) {
  if (dur <= 0) return false;
  return dur < 480 ? pos >= dur * 0.25 : pos >= 120;
}

/// Why the next episode's stream needs nothing done (null = have TorBox
/// download it): it has no web link, it's already cached, or it comes
/// through a debrid service other than TorBox.
String? readyNextSkip(StreamItem s) {
  final url = s.url;
  if (url == null || !(url.startsWith('http://') || url.startsWith('https://'))) return 'not a web link';
  if (!StreamInfo.parse(s).uncached) return 'already cached';
  final svc = streamService(s);
  if (svc != null && svc != 'tb') return 'not a TorBox stream';
  return null;
}
