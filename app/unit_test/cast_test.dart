import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stream_player/cast.dart';
import 'package:stream_player/models.dart';
import 'package:stream_player/screens/cast_screen.dart';
import 'package:stream_player/settings.dart';
import 'package:stream_player/tracker_client.dart';

import 'dart:io';

import 'support/fakes.dart';

// Run with: flutter test unit_test   (from app/)
// The casting screen with a pretend TV and a local stand-in server.

class PretendTv implements CastDevice, CastSession {
  CastStatus now = const CastStatus();
  final List<String> loaded = [];
  bool refuseFirst = false;
  double? startedAt;

  @override
  Future<CastSession> connect() async => this;
  @override
  CastKind get kind => CastKind.dlna;
  @override
  String get name => 'Pretend TV';
  @override
  CastDevice get device => this;
  @override
  Future<void> load(String url, {required String title, String? poster, String? contentType, double startAt = 0}) async {
    if (refuseFirst && loaded.isEmpty) {
      loaded.add(url);
      throw Exception('The TV can\'t play this');
    }
    loaded.add(url);
    startedAt = startAt;
    now = CastStatus(playing: true, position: startAt, duration: 1400);
  }

  @override
  Future<CastStatus> status() async => now;
  @override
  dynamic noSuchMethod(Invocation i) => Future<void>.value();
}

void main() {
  useLocalServers();
  late FakeTracker server;

  Future<void> run(WidgetTester tester, {int seconds = 3}) async {
    for (var i = 0; i < seconds; i++) {
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    }
    await tester.pump();
  }

  /// Up to 20 seconds on the app's clock, until [ok].
  Future<void> runUntil(WidgetTester tester, bool Function() ok) async {
    for (var i = 0; i < 20 && !ok(); i++) {
      await run(tester, seconds: 1);
    }
  }

  Future<AppState> open(WidgetTester tester, PretendTv tv, {double startAt = 0}) async {
    HttpOverrides.global = null;
    late AppState app;
    await tester.runAsync(() async {
      server = FakeTracker();
      await server.start();
      TrackerClient.forgetRecent();
      SharedPreferences.setMockInitialValues({});
      app = AppState()
        ..trackerUrl = server.url
        ..trackerToken = 't';
    });
    StreamItem s(String n) => StreamItem.fromJson('Addon', {'url': '${server.url}/$n.mp4', 'name': '1080p $n'});
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: app,
      child: MaterialApp(
        home: CastScreen(
          device: tv,
          request: CastRequest(
              type: 'series', metaId: 'tt1', videoId: 'tt1:1:2', title: 'Show', streams: [s('one'), s('two')], startAt: startAt),
        ),
      ),
    ));
    await runUntil(tester, () => tv.loaded.isNotEmpty);
    await run(tester, seconds: 2);
    return app;
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await run(tester);
    await tester.pump(const Duration(seconds: 30)); // idle connections close
    await tester.runAsync(server.stop);
  }

  testWidgets('progress is saved, and an episode that ends counts as watched', (tester) async {
    final tv = PretendTv();
    await open(tester, tv, startAt: 60);
    expect(tv.startedAt, 60);
    tv.now = const CastStatus(playing: true, position: 700, duration: 1400);
    await runUntil(tester, () => server.saved.isNotEmpty && server.saved.last['position'] == 700);
    expect(server.saved.last['position'], 700);
    tv.now = const CastStatus(playing: true, position: 1390, duration: 1400);
    await run(tester);
    tv.now = const CastStatus(ended: true, position: 0, duration: 1400);
    await runUntil(tester, () => server.history > 0);
    await run(tester);
    expect(server.history, 1);
    await close(tester);
  });

  testWidgets('stopping on the TV halfway does not mark it watched', (tester) async {
    final tv = PretendTv();
    await open(tester, tv);
    tv.now = const CastStatus(playing: true, position: 600, duration: 1400);
    await runUntil(tester, () => server.saved.isNotEmpty);
    tv.now = const CastStatus(ended: true, position: 0, duration: 1400);
    await run(tester, seconds: 5);
    await close(tester);
    expect(server.history, 0);
    expect(server.saved.last['position'], 600);
  });

  testWidgets('after a stream the TV refuses, Other stream shows and saves progress', (tester) async {
    final tv = PretendTv()..refuseFirst = true;
    await open(tester, tv);
    await run(tester, seconds: 3);
    expect(tv.loaded, hasLength(1));
    expect(tester.widgetList<Text>(find.byType(Text)).map((t) => t.data), contains('The TV can\'t play this'));
    await tester.tap(find.text('Other stream'));
    await runUntil(tester, () => tv.loaded.length == 2);
    await run(tester);
    expect(tv.loaded, hasLength(2));
    tv.now = const CastStatus(playing: true, position: 500, duration: 1400);
    await runUntil(tester, () => server.saved.isNotEmpty && find.text('08:20').evaluate().isNotEmpty);
    expect(find.text('08:20'), findsOneWidget);
    expect(server.saved.last['position'], 500);
    await close(tester);
  });
}
