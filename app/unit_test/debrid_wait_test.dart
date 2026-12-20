import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/debrid_wait.dart';
import 'package:stream_player/models.dart';

// Run with: flutter test unit_test   (from app/)

const hash = '0123456789abcdef0123456789abcdef01234567';

void main() {
  test('spots "still downloading" clips from the addons', () {
    expect(isDownloadingClip(Uri.parse('http://aio:3000/static/downloading.mp4')), isTrue);
    expect(isDownloadingClip(Uri.parse('https://stremthru.x/v0/store/_/static/downloading.mp4')), isTrue);
    expect(isDownloadingClip(Uri.parse('https://torrentio.strem.fun/videos/downloading_v2.mp4')), isTrue);
    expect(isDownloadingClip(Uri.parse('https://comet.x/assets/uncached.mp4')), isTrue);
    expect(isDownloadingClip(Uri.parse('https://mf.x/static/exceptions/torrent_not_downloaded.mp4')), isTrue);
    expect(isDownloadingClip(Uri.parse('https://cdn.torbox.app/dl/Show.S01E01.1080p.mkv')), isFalse);
    expect(isDownloadingClip(Uri.parse('http://aio:3000/api/v1/debrid/playback/a/b/c/d/Show.mkv')), isFalse);
  });

  test('names the error clips', () {
    expect(errorClipReason(Uri.parse('http://aio:3000/static/download_failed.mp4')), 'the download failed');
    expect(errorClipReason(Uri.parse('http://aio:3000/static/500.mp4')), 'the addon had an error');
    expect(errorClipReason(Uri.parse('https://st.x/v0/store/_/static/no_matching_file.mp4')), contains('episode'));
    // Only clips under a static folder: a real file called 500.mp4 is just a file.
    expect(errorClipReason(Uri.parse('https://cdn.x/files/500.mp4')), isNull);
    expect(errorClipReason(Uri.parse('http://aio:3000/static/downloading.mp4')), isNull);
  });

  test('finds the info hash in the stream or its link', () {
    expect(infoHashOf('http://x/y', infoHash: hash.toUpperCase()), hash);
    expect(infoHashOf('https://torrentio.strem.fun/resolve/torbox/KEY/$hash/null/0/Show.mkv'), hash);
    expect(infoHashOf('magnet:?xt=urn:btih:$hash&dn=x'), hash);
    // AIOStreams: file info as base64 JSON in the playback link
    final info = base64Url.encode(utf8.encode(jsonEncode({'type': 'torrent', 'hash': hash, 'index': 0}))).replaceAll('=', '');
    expect(infoHashOf('http://aio:3000/api/v1/debrid/playback/AUTH/FBK/$info/tt123/Show.mkv'), hash);
    // ...or kept on the AIOStreams side (only a short key in the link)
    expect(infoHashOf('http://aio:3000/api/v1/debrid/playback/AUTH/FBK/abc123/tt123/Show.mkv'), isNull);
    expect(infoHashOf(null), isNull);
  });

  test('asks often at first, then less often', () {
    expect(nextCheckAfter(Duration.zero), const Duration(seconds: 15));
    expect(nextCheckAfter(const Duration(minutes: 5)), const Duration(seconds: 30));
    expect(nextCheckAfter(const Duration(minutes: 30)), const Duration(seconds: 60));
    expect(maxDownloadWait, const Duration(minutes: 60));
  });

  test('reads and words TorBox progress', () {
    final p = DownloadProgress.fromJson(
        {'found': true, 'progress': 0.42, 'speed': 5 * 1024 * 1024, 'eta': 180, 'state': 'downloading'});
    expect(p.fraction, 0.42);
    expect(p.summary, '42% · 5.0 MB/s · about 3 min left');
    expect(DownloadProgress.fromJson({'found': true, 'progress': 57}).fraction, 0.57);
    expect(DownloadProgress.fromJson({'found': true, 'progress': 0.1, 'state': 'stalled (no seeds)'}).summary,
        contains('no seeders'));
    expect(DownloadProgress.fromJson({'found': true, 'state': 'metaDL'}).summary, contains('details'));
    expect(DownloadProgress.fromJson({'found': true, 'finished': true}).summary, contains('Downloaded'));
    expect(DownloadProgress.fromJson({'found': false, 'reason': 'no_key'}).summary, contains('API key'));
    expect(DownloadProgress.fromJson({'found': false, 'reason': 'not_listed'}).summary, contains('Waiting'));
    expect(formatEta(30), 'under a minute left');
    expect(formatEta(3 * 3600 + 600), 'about 3 h 10 min left');
    expect(formatSpeed(512 * 1024), '512 KB/s');
  });

  group('asking the link', () {
    late HttpServer server;
    var ready = false;
    final asked = <String>[];
    late String base;

    setUp(() async {
      asked.clear();
      ready = false;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      base = 'http://127.0.0.1:${server.port}';
      server.listen((req) async {
        asked.add('${req.method} ${req.uri.path} ${req.headers.value('x-test') ?? ''}');
        final res = req.response;
        switch (req.uri.path) {
          case '/play':
            res.statusCode = 307;
            res.headers.set('location', ready ? '/cdn/Show.S01E01.mkv' : '/static/downloading.mp4');
          case '/broken':
            res.statusCode = 307;
            res.headers.set('location', '/static/download_failed.mp4');
          case '/cdn/Show.S01E01.mkv':
            res.headers.contentType = ContentType('video', 'x-matroska');
            res.add(List.filled(64 * 1024, 0)); // the "video": not read by the check
          default:
            res.statusCode = 404;
        }
        await res.close();
      });
    });

    tearDown(() => server.close(force: true));

    test('still downloading, then ready', () async {
      var r = await probeStream('$base/play', headers: {'x-test': 'yes'});
      expect(r.kind, ProbeKind.downloading);
      // The clip itself isn't fetched, and headers go along.
      expect(asked, ['GET /play yes']);
      ready = true;
      r = await probeStream('$base/play');
      expect(r.kind, ProbeKind.ready);
      expect(r.url, '$base/cdn/Show.S01E01.mkv');
    });

    test('error clip and unknown answers', () async {
      final r = await probeStream('$base/broken');
      expect(r.kind, ProbeKind.failed);
      expect(r.reason, 'the download failed');
      expect((await probeStream('$base/nope')).kind, ProbeKind.unknown);
      expect((await probeStream('http://127.0.0.1:1/play', timeout: const Duration(seconds: 5))).kind,
          ProbeKind.unknown);
    });
  });

  test('next episode: starts a little way into this one', () {
    expect(readyNextTime(30, 1440), isFalse);
    expect(readyNextTime(119, 1440), isFalse);
    expect(readyNextTime(120, 1440), isTrue);
    expect(readyNextTime(60, 300), isFalse); // short: a quarter of the way in
    expect(readyNextTime(80, 300), isTrue);
    expect(readyNextTime(500, 0), isFalse);
  });

  test('next episode: only uncached TorBox (or unlabelled) web links need getting ready', () {
    StreamItem s(String name, {String? url = 'https://aio.x/api/v1/debrid/playback/a'}) =>
        StreamItem(addonName: 'AIOStreams', name: name, url: url);
    expect(readyNextSkip(s('[TB⏳] AIOStreams 1080p')), isNull);
    expect(readyNextSkip(s('Torrentio uncached 1080p')), isNull);
    expect(readyNextSkip(s('[TB⚡] AIOStreams 1080p')), 'already cached');
    expect(readyNextSkip(s('[RD⏳] AIOStreams 1080p')), 'not a TorBox stream');
    expect(readyNextSkip(s('[TB⏳] AIOStreams', url: null)), 'not a web link');
    expect(readyNextSkip(s('[TB⏳] AIOStreams', url: 'magnet:?xt=urn:btih:$hash')), 'not a web link');
  });
}
