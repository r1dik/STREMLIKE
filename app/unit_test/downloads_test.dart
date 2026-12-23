import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/addon_client.dart';
import 'package:stream_player/device.dart';
import 'package:stream_player/downloads.dart';
import 'package:stream_player/models.dart';
import 'package:stream_player/stream_picker.dart';

import 'support/fakes.dart';

// Run with: flutter test unit_test   (from app/)
// Real downloads from a local server into a temporary folder.

void main() {
  useLocalServers();
  late Directory dir;
  late VideoServer host;
  late DownloadManager dl;
  final sep = Platform.pathSeparator;

  setUp(() async {
    HttpOverrides.global = null;
    dir = await Directory.systemTemp.createTemp('dltest');
    Device.supportDir = '${dir.path}${sep}app';
    host = VideoServer();
    await host.start();
    dl = DownloadManager();
    await dl.load('${dir.path}${sep}videos');
  });

  tearDown(() async {
    for (final i in [...dl.items]) {
      dl.pause(i);
    }
    await host.stop();
    await Future<void>.delayed(const Duration(milliseconds: 700));
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  final meta = MetaDetail(id: 'tt1', type: 'movie', name: 'Test: Movie');
  Future<String> add(String path) => dl.add(
        addons: AddonClient(),
        manifests: const [],
        prefs: const PickPrefs(maxHeight: 0, avoidDolbyVisionOnly: true, skipUncached: true),
        type: 'movie',
        meta: meta,
        rankedStreams: () async => [StreamItem.fromJson('Addon', {'url': host.url(path), 'name': '1080p'})],
      );
  bool idle(DownloadItem i) => i.status != DlStatus.downloading && i.status != DlStatus.queued;
  Future<void> settled() => until(() => dl.items.isNotEmpty && dl.items.every(idle), what: 'the download');

  test('a download finishes, is remembered after a restart, and can be removed', () async {
    host.files['/a.mkv'] = fakeVideo(6 << 20, 1);
    expect(await add('/a.mkv'), contains('Downloading'));
    await settled();
    final i = dl.items.single;
    expect(i.status, DlStatus.done, reason: i.error);
    expect(await File(i.filePath).readAsBytes(), host.files['/a.mkv']);
    expect(await add('/a.mkv'), contains('Already downloaded'));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final again = DownloadManager();
    await again.load('${dir.path}${sep}videos');
    expect(again.finished('tt1')?.filePath, i.filePath);
    await dl.remove(i);
    expect(File(i.filePath).existsSync(), isFalse);
  });

  test('a dropped connection carries on where it stopped', () async {
    host.files['/a.mkv'] = fakeVideo(8 << 20, 2);
    host.dropAfter['/a.mkv'] = 3 << 20;
    await add('/a.mkv');
    await settled();
    final i = dl.items.single;
    expect(i.status, DlStatus.failed);
    dl.resume(i);
    await settled();
    expect(i.status, DlStatus.done, reason: i.error);
    expect(host.asked.last, contains('bytes='), reason: 'should continue, not start over');
    expect(await File(i.filePath).readAsBytes(), host.files['/a.mkv']);
  });

  test('a connection that goes silent counts as dropped, and carries on', () async {
    DownloadManager.stallAfter = const Duration(seconds: 2);
    addTearDown(() => DownloadManager.stallAfter = const Duration(seconds: 90));
    host.files['/a.mkv'] = fakeVideo(8 << 20, 9);
    host.hangAfter['/a.mkv'] = 3 << 20;
    await add('/a.mkv');
    await settled();
    final i = dl.items.single;
    expect(i.error, 'connection dropped');
    dl.resume(i);
    await settled();
    expect(await File(i.filePath).readAsBytes(), host.files['/a.mkv']);
  });

  test('retry after an error clip gets the whole video', () async {
    host.files['/a.mkv'] = fakeVideo(200 << 10, 3); // "still downloading" clip
    await add('/a.mkv');
    await settled();
    final i = dl.items.single;
    expect(i.status, DlStatus.failed);
    host.files['/a.mkv'] = fakeVideo(6 << 20, 4);
    dl.resume(i);
    await settled();
    expect(i.status, DlStatus.done, reason: i.error);
    expect(await File(i.filePath).readAsBytes(), host.files['/a.mkv']);
  });

  test('another release after a failed one starts from the beginning', () async {
    host.files['/a.mkv'] = fakeVideo(8 << 20, 5);
    host.files['/b.mkv'] = fakeVideo(7 << 20, 6);
    host.dropAfter['/a.mkv'] = 2 << 20;
    await add('/a.mkv');
    await settled();
    expect(dl.items.single.status, DlStatus.failed);
    await add('/b.mkv');
    await settled();
    final i = dl.items.single;
    expect(i.status, DlStatus.done, reason: i.error);
    expect(await File(i.filePath).readAsBytes(), host.files['/b.mkv']);
  });

  test('pausing and resuming quickly keeps downloading', () async {
    host.files['/a.mkv'] = fakeVideo(8 << 20, 7);
    host.slow = const Duration(milliseconds: 15);
    await add('/a.mkv');
    final i = dl.items.single;
    for (var n = 0; n < 5; n++) {
      await until(() => i.received > (n + 1) * (256 << 10), what: 'some of the video');
      dl.pause(i);
      dl.resume(i);
    }
    await settled();
    expect(i.status, DlStatus.done, reason: i.error);
    expect(await File(i.filePath).readAsBytes(), host.files['/a.mkv']);
  });

  test('a file that was already complete is kept', () async {
    host.files['/a.mkv'] = fakeVideo(6 << 20, 8);
    final i = DownloadItem(
        videoId: 'tt9', metaId: 'tt9', type: 'movie', name: 'Closed at the end',
        url: host.url('/a.mkv'), filePath: '${dir.path}${sep}videos${sep}x.mkv', status: DlStatus.paused,
        received: 5 << 20);
    await File(i.filePath).create(recursive: true);
    await File(i.filePath).writeAsBytes(host.files['/a.mkv']!);
    dl.items.add(i);
    dl.resume(i);
    await settled();
    expect(i.status, DlStatus.done, reason: i.error);
    expect(await File(i.filePath).length(), 6 << 20);
  });

  test('the list of downloads survives many quick changes', () async {
    for (var n = 0; n < 40; n++) {
      dl.items.add(DownloadItem(
          videoId: 'v$n', metaId: 'v$n', type: 'movie', name: 'Movie $n ${'x' * (n.isEven ? 4000 : 1)}',
          url: host.url('/none'), filePath: '${dir.path}${sep}v$n.mkv', status: DlStatus.paused));
    }
    final f = File('${Device.supportDir}${sep}downloads.json');
    for (var n = 39; n >= 0; n--) {
      final i = dl.items[n];
      i.status = DlStatus.queued;
      dl.pause(i); // saves
      dl.items.removeAt(n);
    }
    dl.items.add(DownloadItem(videoId: 'z', metaId: 'z', type: 'movie', name: 'Last',
        url: host.url('/none'), filePath: '${dir.path}${sep}z.mkv', status: DlStatus.queued));
    dl.pause(dl.items.single);
    await Future<void>.delayed(const Duration(seconds: 1));
    expect((jsonDecode(await f.readAsString()) as List).single['name'], 'Last');
  });
}
