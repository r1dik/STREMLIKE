import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stream_player/channels.dart';
import 'package:stream_player/screens/channels_screen.dart';
import 'package:stream_player/settings.dart';

import 'support/fakes.dart';

// TV channels: reading the server's schedule, joining what's on, the guide.

final _now = DateTime.now();
int _at(int minutes) => _now.add(Duration(minutes: minutes)).millisecondsSinceEpoch ~/ 1000;

Map<String, dynamic> _slot(int id, int from, int to, String show, {String? instead}) => {
      'id': id, 'starts': _at(from), 'ends': _at(to), 'video_id': 'kitsu:$id:4', 'meta_id': 'kitsu:$id', 'type': 'series',
      'season': 1, 'episode': 4, 'name': show, 'title': 'Part four', 'instead': instead,
    };

Map<String, dynamic> _channel(int id, String name, List<Map<String, dynamic>> slots, {int loading = 0, int checking = 0}) => {
      'id': id, 'name': name, 'preset': id == 1 ? 'toonami' : '', 'shows': 60, 'of': 69, 'loading': loading,
      'checking': checking, 'my_audio': true, 'slots': slots,
      'lineup': [
        {'id': 5, 'name': 'Robot Show', 'status': 'ok', 'episodes': 26, 'removed': false},
        {'id': 6, 'name': 'Lost Show', 'status': 'none', 'episodes': 12, 'removed': false},
        {'id': 7, 'name': 'Old Show', 'status': 'ok', 'episodes': 1, 'removed': true},
      ],
    };

void main() {
  test('a programme knows when it\'s on, and what it stands in for', () {
    final s = ChannelSlot.fromJson(_slot(3, -6, 18, 'Robot Show', instead: 'Lost Show'));
    expect(s.isOn(_now), isTrue);
    expect(s.isOn(_now.add(const Duration(minutes: 18))), isFalse);
    expect(s.part(_now), closeTo(0.25, 0.01));
    expect(s.instead, 'Lost Show');
    expect(s.line, contains('Part four'));
  });

  test('the guide starts at what\'s on now', () {
    final c = TvChannel.fromJson(_channel(1, 'Toonami', [_slot(1, -40, -10, 'A'), _slot(2, -10, 14, 'B'), _slot(3, 14, 38, 'C')]));
    expect(c.from(_now).map((s) => s.show), ['B', 'C']);
    expect(c.status(), '60 shows');
    expect(TvChannel.fromJson(_channel(1, 'T', [], loading: 9)).status(), 'Setting up: 60 of 69 shows');
    expect(TvChannel.fromJson(_channel(1, 'T', [_slot(1, 0, 9, 'A')], checking: 39)).status(), 'Looking for streams: 30 of 69 shows');
    expect(c.lineup.map((s) => (s.airs, s.note)), [
      (true, '26 episodes'),
      (false, 'Skipped: nothing ready to play'),
      (false, 'Taken off'),
    ]);
  });

  test('joins where the channel is, by the server\'s clock', () {
    Tuned tuned(int from, {int clockOff = 0}) => Tuned.fromJson(
        {'slot': _slot(1, from, from + 24, 'A'), 'now': _now.millisecondsSinceEpoch / 1000 + clockOff, 'streams': []}, now: _now);
    expect(tuned(-10).joinAt(_now), closeTo(600, 2));
    // This device's clock is 5 minutes slow.
    expect(tuned(-10, clockOff: 300).joinAt(_now), closeTo(900, 2));
    // Only just started, or starting in a moment: from the beginning.
    expect(tuned(-1).joinAt(_now), 0);
    expect(tuned(1).joinAt(_now), 0);
  });

  test('channel up and down go round', () {
    final all = [for (final i in [1, 2, 3]) TvChannel.fromJson(_channel(i, 'C$i', []))];
    expect(channelAfter(all, all[0], 1).id, 2);
    expect(channelAfter(all, all[0], -1).id, 3);
    expect(channelAfter(all, all[2], 1).id, 1);
    final gone = TvChannel.fromJson(_channel(9, 'Gone', []));
    expect(channelAfter(all, gone, 1).id, 9);
  });

  group('the guide', () {
    useLocalServers();
    late HttpServer server;
    late List<String> asked;

    setUp(() async {
      asked = [];
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final one = _channel(1, 'Toonami', [_slot(1, -10, 14, 'Robot Show'), _slot(2, 14, 38, 'Space Show', instead: 'Lost Show')]);
      server.listen((r) async {
        asked.add('${r.method} ${r.uri.path}');
        final body = switch (r.uri.path) {
          '/channels' => {'channels': [one, _channel(2, 'Heists', [_slot(8, -5, 40, 'Big Job')])]},
          '/channels/1' => one,
          _ => {},
        };
        r.response.persistentConnection = false; // no idle timer left behind
        r.response.headers.contentType = ContentType.json;
        r.response.write(jsonEncode(body));
        await r.response.close();
      });
    });
    tearDown(() => server.close(force: true));

    Future<void> open(WidgetTester t, Widget page, Size size) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = size;
      addTearDown(t.view.reset);
      SharedPreferences.setMockInitialValues({});
      final app = AppState()
        ..trackerUrl = 'http://127.0.0.1:${server.port}'
        ..trackerToken = 'x';
      await t.pumpWidget(ChangeNotifierProvider.value(value: app, child: MaterialApp(home: page)));
      for (var i = 0; i < 40 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await t.pump();
      }
    }

    for (final size in const [Size(390, 800), Size(1280, 720), Size(960, 540)]) {
      testWidgets('shows what\'s on, what\'s next and swaps at ${size.width.round()} wide', (t) async {
        await open(t, const ChannelsScreen(), size);
        expect(find.text('Toonami'), findsOneWidget);
        expect(find.text('Heists'), findsOneWidget);
        expect(find.text('On now'), findsNWidgets(2));
        expect(find.text('Robot Show'), findsOneWidget);
        await t.drag(find.text('Robot Show'), const Offset(-250, 0));
        await t.pump();
        expect(find.text('Space Show'), findsOneWidget);
        expect(find.text('Instead of Lost Show'), findsOneWidget);
        await t.pumpWidget(const SizedBox());
      });

      testWidgets('asks again when you\'re back from watching, at ${size.width.round()} wide', (t) async {
        await open(t, const ChannelsScreen(), size);
        final before = asked.length;
        final nav = Navigator.of(t.element(find.byType(ChannelsScreen)));
        // Watching replaces its page a few times, so the guide can't go by
        // when the first one closed.
        nav.push(MaterialPageRoute<void>(builder: (_) => const Text('looking')));
        await t.pump();
        await t.pump(const Duration(seconds: 1));
        nav.pushReplacement(MaterialPageRoute<void>(builder: (_) => const Text('playing')));
        await t.pump();
        await t.pump(const Duration(seconds: 1));
        expect(asked.length, before);
        nav.pop();
        await t.pump();
        for (var i = 0; i < 40 && asked.length == before; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
          await t.pump();
        }
        expect(asked.length, before + 1);
        await t.pump(const Duration(milliseconds: 500));
        await t.pumpWidget(const SizedBox());
      });

      testWidgets('a channel\'s schedule and shows at ${size.width.round()} wide', (t) async {
        await open(t, const ChannelScreen(id: 1, name: 'Toonami', all: []), size);
        expect(find.text('Robot Show'), findsOneWidget);
        expect(find.textContaining('instead of Lost Show'), findsOneWidget);
        await t.tap(find.text('Shows'));
        await t.pump();
        await t.pump(const Duration(seconds: 1));
        expect(find.text('Skipped: nothing ready to play'), findsOneWidget);
        expect(find.text('Put back'), findsOneWidget);
        await t.runAsync(() async {
          await t.tap(find.text('Take off').first);
          await until(() => asked.contains('DELETE /channels/1/shows/5'), what: 'the show to be taken off');
        });
        await t.pump();
        await t.pumpWidget(const SizedBox());
      });
    }
  });
}
