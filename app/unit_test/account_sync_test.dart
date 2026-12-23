import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stream_player/device.dart';
import 'package:stream_player/settings.dart';
import 'package:stream_player/tracker_client.dart';

import 'support/fakes.dart';

// Run with: flutter test unit_test   (from app/)
// The app's settings, profiles and badges against a local stand-in server.

void main() {
  useLocalServers();
  late FakeTracker server;
  late AppState app;
  late Directory dir;

  Map<String, dynamic> stored(int profile) => server.settings[profile]!['data'] as Map<String, dynamic>;

  setUp(() async {
    HttpOverrides.global = null;
    dir = await Directory.systemTemp.createTemp('synctest');
    Device.supportDir = dir.path;
    Device.videosDir = dir.path;
    server = FakeTracker();
    await server.start();
    server.otherDevice(1, {'subFontSize': 32.0});
    server.otherDevice(2, {'subFontSize': 20.0});
    TrackerClient.forgetRecent();
    SharedPreferences.setMockInitialValues({'trackerUrl': server.url, 'trackerToken': 't'});
    app = AppState();
    await app.load();
    await until(() => app.profiles.length == 2 && app.syncStatus == 'Synced', what: 'the first sync');
  });

  tearDown(() async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await server.stop();
    await dir.delete(recursive: true).catchError((_) => dir);
  });

  test('a setting changed here reaches the server', () async {
    await app.setAutoSkipIntro(true);
    await until(() => stored(1).values.contains(true), what: 'the setting');
  });

  test('a change here is kept when another device saved something else first', () async {
    server.otherDevice(1, {'stillWatchingAfter': 5});
    await app.setSkipFiller(true); // not sent yet (3 s)
    await app.pullSettings(); // a check for changes comes first
    expect(app.skipFiller, isTrue);
    expect(app.stillWatchingAfter, 5);
    await until(() => stored(1)['skipFiller'] == true, what: 'the setting on the server');
    expect(stored(1)['stillWatchingAfter'], 5);
  });

  test('a change made just before switching profiles is kept', () async {
    await app.setSkipFiller(true);
    await app.switchProfile(app.profiles[1]);
    expect(app.skipFiller, isFalse, reason: 'the other profile has its own settings');
    await Future<void>.delayed(const Duration(seconds: 4));
    expect(stored(2)['skipFiller'], isNot(true));
    await app.switchProfile(app.profiles[0]);
    expect(app.skipFiller, isTrue);
  });

  test('adding to the library shows its badge even while badges are loading', () async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final gate = Completer<void>();
    TrackerClient.forgetRecent();
    server.hold['GET /history'] = gate.future;
    unawaited(app.refreshBadges());
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await app.tracker!.addToLibrary('tt77', 'movie', 'New', null);
    app.bumpHistory();
    server.hold.clear();
    gate.complete();
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(app.libraryIds, contains('tt77'));
  });

  test("badges are never the previous profile's", () async {
    server.library[1] = [{'meta_id': 'tt1', 'type': 'movie'}];
    server.library[2] = [{'meta_id': 'tt2', 'type': 'movie'}];
    TrackerClient.forgetRecent();
    final gate = Completer<void>();
    server.hold['GET /history'] = gate.future;
    unawaited(app.refreshBadges());
    await Future<void>.delayed(const Duration(milliseconds: 200));
    server.hold.clear();
    final done = app.switchProfile(app.profiles[1]);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    gate.complete();
    await done;
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(app.libraryIds, {'tt2'});
  });

  test('a list asked for during a change is asked for again after it', () async {
    final t = app.tracker!;
    final gate = Completer<void>();
    server.hold['PUT /library/tt5'] = gate.future;
    server.library[1] = [];
    TrackerClient.forgetRecent();
    // The server answers the change late; meanwhile a page asks for the list.
    final hold = Completer<void>();
    server.hold['GET /library'] = hold.future;
    final before = t.library(); // answered with the list as it is now (empty)
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final change = t.addToLibrary('tt5', 'movie', 'Five', null);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final during = t.library();
    hold.complete();
    gate.complete();
    await Future.wait([before, change, during]);
    server.hold.clear();
    expect((await t.library()).map((e) => e['meta_id']), contains('tt5'));
  });
}
