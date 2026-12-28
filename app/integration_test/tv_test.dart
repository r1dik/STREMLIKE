import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stream_player/device.dart';
import 'package:stream_player/main.dart' show StreamPlayerApp;
import 'package:stream_player/screens/details_screen.dart';
import 'package:stream_player/screens/home_screen.dart';
import 'package:stream_player/settings.dart';

import 'package:flutter/material.dart';

import 'support.dart';

// The Fire TV layout, with only the remote's keys.

const ok = LogicalKeyboardKey.select, back = LogicalKeyboardKey.goBack;
const up = LogicalKeyboardKey.arrowUp, down = LogicalKeyboardKey.arrowDown;
const left = LogicalKeyboardKey.arrowLeft, right = LogicalKeyboardKey.arrowRight;

void main() async {
  await setUpAll_();

  testWidgets('every page from the side menu, with the remote', (t) async {
    await startApp(t, tv: true);
    await waitText(t, 'Test movies');
    await shot('tv-home');
    const pages = ['Home', 'Browse', 'Search', 'Library', 'Calendar', 'Downloads', 'Settings'];
    for (var i = 0; i < 15 && !pages.contains(focusedText(t)); i++) {
      await key(t, left);
    }
    debugPrint('MENU ${focusedText(t)}');
    await key(t, up, times: 8);
    final seen = <String>[];
    for (var i = 0; i < 9; i++) {
      seen.add(focusedText(t));
      await key(t, down);
    }
    debugPrint('MENU ORDER $seen');
    for (final p in pages) {
      expect(seen.any((s) => s.contains(p)), isTrue, reason: '$p can\'t be reached: $seen');
    }
    await stopApp(t);
  });

  testWidgets('home, title page, play, all by remote', (t) async {
    await startApp(t, tv: true);
    await waitText(t, 'Test shows');
    for (var i = 0; i < 8 && !RegExp('Harbor|Stream Tr|Robot').hasMatch(focusedText(t)); i++) {
      await key(t, down);
      debugPrint('FOCUS ${focusedText(t)}');
    }
    for (var i = 0; i < 3 && !focusedText(t).contains('Harbor Lights'); i++) {
      await key(t, left);
    }
    expect(focusedText(t), contains('Harbor Lights'));
    await key(t, ok, then: 2);
    expect(find.byType(DetailsScreen), findsOneWidget);
    await shot('tv-details');
    debugPrint('DETAILS FOCUS ${focusedText(t)}');
    for (var i = 0; i < 6 && !focusedText(t).contains('Start watching'); i++) {
      await key(t, i == 0 ? down : right);
      debugPrint('FOCUS ${focusedText(t)}');
    }
    expect(focusedText(t), contains('Start watching'));
    await key(t, ok, then: 1);
    await playing(t, 'tt9001:1:1');
    final p = player(t);
    await key(t, ok, then: 0.8);
    expect(p.state.playing, isFalse);
    await key(t, ok, then: 0.8);
    expect(p.state.playing, isTrue);
    await shot('tv-player');
    await key(t, back, then: 0.5); // menu away
    await seekTo(t, 25);
    final a = pos(t);
    await key(t, right, times: 2, then: 1.5);
    expect(pos(t), inInclusiveRange(a + 18, a + 26));
    await key(t, back, then: 0.5);
    await key(t, up, then: 0.5);
    final menu = <String>[];
    for (var i = 0; i < 9; i++) {
      menu.add(focusedText(t));
      await key(t, right);
    }
    debugPrint('PLAYER MENU $menu');
    for (final m in ['Audio & subtitles', 'Next episode', 'Episodes', 'Other stream', 'Playback']) {
      expect(menu.any((s) => s.contains(m)), isTrue, reason: '$m: $menu');
    }
    await key(t, back, then: 0.5);
    expect(playerPage, isNotNull, reason: 'Back closes the menu first');
    await key(t, back, then: 1.5);
    expect(playerPage, isNull);
    await key(t, back, then: 1);
    await key(t, back, then: 1);
    expect(find.byType(HomeScreen), findsWidgets);
    debugPrint('AFTER BACK ${focusedText(t)}');
    await stopApp(t);
  });

  testWidgets('skip intro and Up Next with OK', (t) async {
    await startApp(t, tv: true);
    await play(t, 'tt9001:1:1');
    await seekTo(t, 9);
    await waitText(t, 'Skip intro');
    await key(t, ok, then: 1);
    expect(pos(t), greaterThan(19));
    await seekTo(t, 61);
    await waitText(t, 'Up next');
    await shot('tv-up-next');
    await key(t, ok, then: 1);
    await playing(t, 'tt9001:1:2');
    await stopApp(t);
  });

  testWidgets('after an uncached wait the remote still works', (t) async {
    await api('GET', '/_set/ready_after/2', base: addonUrl);
    await startApp(t, tv: true, settings: {'skipUncached': false});
    await play(t, 'tt9002:1:2', started: false);
    await waitText(t, 'Downloading on');
    await shot('tv-uncached');
    debugPrint('WAIT FOCUS ${focusedText(t)}');
    await playing(t, 'tt9002:1:2', max: 100);
    await wait(t, 1);
    debugPrint('AFTER WAIT FOCUS ${focusedText(t)}');
    await key(t, ok, then: 1);
    expect(player(t).state.playing, isFalse, reason: 'OK pauses');
    await key(t, ok, then: 1);
    expect(player(t).state.playing, isTrue);
    await stopApp(t);
  });

  testWidgets('cancel an uncached wait with the remote', (t) async {
    await startApp(t, tv: true, settings: {'skipUncached': false});
    await play(t, 'tt9002:2:1', started: false);
    await waitText(t, 'Playing the best match in');
    await tapText(t, 'Choose myself');
    await t.ensureVisible(find.textContaining('uncached').last);
    await t.tap(find.textContaining('uncached').last);
    await waitText(t, 'Downloading on');
    await key(t, ok, then: 1.5);
    expect(playerPage, isNull, reason: 'OK on Cancel; focus ${focusedText(t)}');
    await stopApp(t);
  });

  testWidgets('no stream works: the card can be used with the remote', (t) async {
    await startApp(t, tv: true);
    await play(t, 'tt9002:1:3', started: false);
    await waitText(t, 'no other streams left', max: 100);
    debugPrint('FAILED FOCUS ${focusedText(t)}');
    await key(t, ok, then: 2);
    expect(playerPage, isNull, reason: 'OK opens the stream list');
    await stopApp(t);
  });

  testWidgets('earlier episodes question can be answered with the remote', (t) async {
    await startApp(t, tv: true);
    await play(t, 'tt9001:1:3');
    await waitText(t, '2 earlier episodes');
    await shot('tv-catch-up');
    await key(t, up, then: 0.5);
    debugPrint('CATCHUP FOCUS ${focusedText(t)}');
    await key(t, ok, then: 2.5);
    final h = (await history('tt9001')).map((e) => e['video_id']).toSet();
    expect(h, {'tt9001:1:1', 'tt9001:1:2'}, reason: 'marked with the remote');
    await stopApp(t);
  });

  testWidgets('sleep timer card: OK keeps watching', (t) async {
    await startApp(t, tv: true);
    await play(t, 'tt9001:1:1');
    app.setSleepTimer(endOfEpisode: true);
    await seekTo(t, 72);
    await waitText(t, 'Good night');
    await key(t, ok, then: 2);
    await playing(t, 'tt9001:1:2');
    await stopApp(t);
  });

  testWidgets('still watching: OK goes on', (t) async {
    await startApp(t, tv: true, settings: {'stillWatchingAfter': 1});
    await play(t, 'tt9001:1:1');
    await seekTo(t, 72);
    await waitText(t, 'Still watching?');
    await key(t, ok, then: 2);
    await playing(t, 'tt9001:1:2');
    await stopApp(t);
  });

  testWidgets('a phone controls it: pause, seek, next, stop, search', (t) async {
    await startApp(t, tv: true, before: () async {});
    await play(t, 'tt9001:1:1');
    Map? tv;
    await waitFor(t, () => true, 'x');
    for (var i = 0; i < 10 && tv == null; i++) {
      await wait(t, 1);
      final l = await api('GET', '/remote/devices') as List;
      tv = l.cast<Map>().where((d) => (d['state'] as Map?)?['title'] != null).firstOrNull;
    }
    expect(tv, isNotNull, reason: 'the TV shows up with what it plays');
    debugPrint('REMOTE $tv');
    Future<void> send(Map<String, dynamic> cmd) async {
      await api('POST', '/remote/devices/${tv!['device_id'] ?? tv['id']}/command', body: cmd);
      await wait(t, 4);
    }

    await send({'action': 'pause'});
    expect(player(t).state.playing, isFalse);
    await send({'action': 'resume'});
    expect(player(t).state.playing, isTrue);
    await send({'action': 'stop'});
    expect(playerPage, isNull);
    await send({'action': 'search', 'query': 'Harbor'});
    await wait(t, 3);
    await shot('tv-search-from-phone');
    expect(t.widget<NavigationRail>(find.byType(NavigationRail)).selectedIndex, 2);
    await waitFor(t, () => texts(t).any((s) => s.toLowerCase().contains('harbor')), 'results');
    await stopApp(t);
  });

  testWidgets('a new TV is set up from a phone with the code', (t) async {
    Device.isTv = true;
    SharedPreferences.setMockInitialValues({'autoCheckUpdates': false, 'askWhoOnStart': false});
    app = AppState();
    await app.load();
    await t.pumpWidget(ChangeNotifierProvider.value(value: app, child: StreamPlayerApp(key: UniqueKey())));
    await waitText(t, 'Set up from your phone');
    await wait(t, 1);
    final code = texts(t).firstWhere((s) => RegExp(r'^\d{4}$').hasMatch(s));
    Future<void> pair(String c) =>
        api('POST', '/pair', base: 'http://127.0.0.1:47800', body: {'code': c, 'url': serverUrl, 'token': token});
    await expectLater(pair('0000'), throwsA(predicate((e) => '$e'.contains('Wrong code'))));
    expect(app.tracker, isNull);
    await pair(code);
    await waitFor(t, () => app.manifests.length == 1, 'its addons from the server');
    expect(app.trackerUrl, serverUrl);
    await stopApp(t);
  });
}
