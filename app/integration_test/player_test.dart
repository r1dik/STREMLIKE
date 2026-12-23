import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:stream_player/desktop.dart';
import 'package:stream_player/screens/player_screen.dart';
import 'package:stream_player/screens/streams_screen.dart';
import 'package:stream_player/widgets/seek_preview.dart';

import 'support.dart';

// The player on Windows with the real video engine.

void main() async {
  await setUpAll_();

  testWidgets('best stream after the countdown, then the keyboard', (t) async {
    await startApp(t);
    await play(t, 'tt9001:1:1', started: false);
    await waitText(t, 'Playing the best match in');
    await shot('streams');
    await playing(t, 'tt9001:1:1');
    final p = player(t);
    await shot('player');
    if (!const bool.fromEnvironment('OLD')) {
    // J in the first seconds goes to the start, not the end.
    await key(t, LogicalKeyboardKey.keyJ, then: 1);
    expect(pos(t), lessThan(5), reason: 'J near the start');
    await key(t, LogicalKeyboardKey.arrowLeft, times: 3, then: 1);
    expect(pos(t), lessThan(6), reason: 'left near the start');
    } else {
      await seekTo(t, 12);
    }
    final a = pos(t);
    await key(t, LogicalKeyboardKey.keyL, then: 0.8);
    expect(pos(t), inInclusiveRange(a + 9, a + 14));
    await key(t, LogicalKeyboardKey.space, then: 0.5);
    expect(p.state.playing, isFalse);
    await key(t, LogicalKeyboardKey.space, then: 0.5);
    expect(p.state.playing, isTrue);
    final v = p.state.volume;
    await key(t, LogicalKeyboardKey.arrowDown, times: 2);
    expect(p.state.volume, closeTo(v - 10, 0.1));
    await key(t, LogicalKeyboardKey.bracketRight);
    expect(p.state.rate, 1.25);
    await key(t, LogicalKeyboardKey.bracketLeft);
    expect(p.state.rate, 1.0);
    await key(t, LogicalKeyboardKey.keyX, times: 2);
    expect(shows('Subtitle delay +0.2'), isTrue);
    await key(t, LogicalKeyboardKey.keyZ, times: 2);
    await key(t, LogicalKeyboardKey.keyI, then: 1.5);
    await shot('stream-info');
    expect(shows('1080p') || shows('360'), isTrue, reason: '${texts(t)}');
    await key(t, LogicalKeyboardKey.escape);
    await key(t, LogicalKeyboardKey.keyF, then: 1.5);
    expect(Desktop.instance.fullScreen.value, isTrue);
    await key(t, LogicalKeyboardKey.escape, then: 1.5);
    expect(Desktop.instance.fullScreen.value, isFalse);
    expect(playerPage, isNotNull, reason: 'Esc in full screen stays in the player');
    await key(t, LogicalKeyboardKey.f11, then: 1.5);
    expect(Desktop.instance.fullScreen.value, isTrue);
    await key(t, LogicalKeyboardKey.f11, then: 1.5);
    expect(Desktop.instance.fullScreen.value, isFalse);
    await wait(t, 1);
    expect(app.volume, closeTo(v - 10, 0.1), reason: 'volume is remembered');
    await stopApp(t);
  });

  testWidgets('mouse: click pauses, double click goes full screen, wheel is volume', (t) async {
    await startApp(t);
    await play(t, 'tt9001:1:1');
    final p = player(t), at = t.getCenter(find.byType(PlayerScreen));
    await t.tapAt(at);
    await wait(t, 1);
    expect(p.state.playing, isFalse);
    await t.tapAt(at);
    await wait(t, 1);
    expect(p.state.playing, isTrue);
    await t.tapAt(at);
    await wait(t, 0.1);
    await t.tapAt(at);
    await wait(t, 1.5);
    expect(Desktop.instance.fullScreen.value, isTrue);
    expect(p.state.playing, isTrue);
    await key(t, LogicalKeyboardKey.escape, then: 1.5);
    final v = p.state.volume;
    final m = TestPointer(9, PointerDeviceKind.mouse)..hover(at);
    await t.sendEventToBinding(m.scroll(const Offset(0, 40)));
    await wait(t, 0.5);
    expect(p.state.volume, closeTo(v - 5, 0.1));
    await stopApp(t);
  });

  testWidgets('skip intro from chapters: button, and by itself', (t) async {
    await startApp(t);
    await play(t, 'tt9001:1:1');
    await seekTo(t, 9);
    await tapText(t, 'Skip intro');
    await wait(t, 0.6);
    expect(pos(t), inInclusiveRange(19.5, 24));
    await waitGone(t, 'Skip intro');
    await stopApp(t);
    await startApp(t, settings: {'autoSkipIntro': true});
    await play(t, 'tt9001:1:1');
    await waitFor(t, () => pos(t) > 19, 'the intro to be skipped', max: 15);
    await stopApp(t);
  });

  testWidgets('resume, Up Next, cancel, then the next episode by itself', (t) async {
    await startApp(t, before: () => api('PUT', '/progress', body: {
          'video_id': 'tt9001:1:1', 'type': 'series', 'position': 40, 'duration': 75}));
    await play(t, 'tt9001:1:1');
    await waitFor(t, () => pos(t) > 38, 'resume', max: 10);
    await seekTo(t, 61);
    await waitText(t, 'Up next');
    await shot('up-next');
    await tapText(t, 'Cancel');
    expect(shows('Up next'), isFalse);
    expect(shows('Next episode'), isTrue);
    await seekTo(t, 30);
    await seekTo(t, 61);
    await waitText(t, 'Up next');
    await playing(t, 'tt9001:1:2');
    final h = await history('tt9001');
    expect(h.map((e) => e['video_id']), ['tt9001:1:1'], reason: 'watched once');
    await stopApp(t);
  });

  testWidgets('an episode that plays to the end is watched exactly once', (t) async {
    await startApp(t);
    await play(t, 'tt9001:2:4'); // the next one isn't out yet
    await seekTo(t, 71);
    await waitFor(t, () => player(t).state.completed, 'the end', max: 20);
    await wait(t, 3);
    expect((await history('tt9001')).map((e) => e['video_id']), ['tt9001:2:4']);
    expect(playerPage?.args.videoId, 'tt9001:2:4', reason: 'an episode that isn\'t out never opens');
    await stopApp(t);
  });

  testWidgets('a stream with an error clip or a dead link moves on to one that works', (t) async {
    await startApp(t);
    await play(t, 'tt9002:1:1', started: false);
    await playing(t, 'tt9002:1:1', max: 100);
    await stopApp(t);
  });

  testWidgets('no stream works: says so and offers the list', (t) async {
    await startApp(t);
    await play(t, 'tt9002:1:3', started: false);
    await waitText(t, 'no other streams left', max: 100);
    await shot('failed');
    await tapText(t, 'Choose a stream');
    await wait(t, 2);
    expect(playerPage, isNull);
    expect(find.byType(StreamsScreen), findsWidgets);
    expect(shows('Bad 1080p') || shows('download_failed') || shows('Bad'), isTrue, reason: '${texts(t)}');
    await stopApp(t);
    await startApp(t);
    await play(t, 'tt9002:1:4', started: false);
    await wait(t, 6);
    await shot('no-streams');
    debugPrint('NO STREAMS SAYS ${texts(t).join(' | ')}');
    await stopApp(t);
  });

  testWidgets('uncached: waits for the download, then plays; Cancel goes back', (t) async {
    await api('GET', '/_set/ready_after/2', base: addonUrl);
    await startApp(t, settings: {'skipUncached': false});
    await play(t, 'tt9002:1:2', started: false);
    await waitText(t, 'Downloading on', max: 30);
    await shot('uncached');
    await playing(t, 'tt9002:1:2', max: 100);
    await stopApp(t);
    await startApp(t, settings: {'skipUncached': false});
    await play(t, 'tt9002:2:1', started: false);
    await waitText(t, 'Test 1080p');
    await t.tap(find.textContaining('uncached').last);
    await waitText(t, 'Downloading on', max: 30);
    await tapText(t, 'Cancel');
    await wait(t, 1);
    expect(playerPage, isNull);
    await waitText(t, 'Test 1080p');
    await stopApp(t);
  });

  testWidgets('earlier unwatched episodes: the question, marking them, and Up Next on top of it', (t) async {
    await startApp(t);
    await play(t, 'tt9001:1:3');
    await waitText(t, '2 earlier episodes');
    await shot('catch-up');
    await seekTo(t, 61);
    await waitText(t, 'Up next');
    await wait(t, 0.5);
    await shot('catch-up-and-up-next');
    expect(shows('earlier episodes'), isFalse, reason: 'one question at a time');
    await tapText(t, 'Cancel');
    await stopApp(t);
    await startApp(t);
    await play(t, 'tt9001:1:3');
    await tapText(t, 'Mark them watched');
    await waitText(t, 'Marked 2 earlier');
    expect((await history('tt9001')).map((e) => e['video_id']).toSet(), {'tt9001:1:1', 'tt9001:1:2'});
    await stopApp(t);
  });

  testWidgets('still watching, and the sleep timer at the end of an episode', (t) async {
    await startApp(t, settings: {'stillWatchingAfter': 1});
    await play(t, 'tt9001:1:1');
    await seekTo(t, 72);
    await waitText(t, 'Still watching?');
    await shot('still-watching');
    await wait(t, 6);
    expect(playerPage?.args.videoId, 'tt9001:1:1');
    await tapText(t, 'Keep watching');
    await playing(t, 'tt9001:1:2');
    app.setSleepTimer(endOfEpisode: true);
    await seekTo(t, 72);
    await waitText(t, 'Good night');
    await wait(t, 3);
    expect(playerPage?.args.videoId, 'tt9001:1:2');
    await stopApp(t);
  });

  testWidgets('languages, subtitles and the tracks window', (t) async {
    await startApp(t, settings: {'audioLang': 'eng', 'subtitleLang': 'eng', 'subsOnlyForeign': true});
    await play(t, 'tt9001:1:1');
    await wait(t, 1.5);
    final p = player(t);
    expect(p.state.track.audio.language, 'eng');
    expect(p.state.track.subtitle.title, contains('Signs'), reason: 'English audio keeps signs only');
    await shot('signs');
    await key(t, LogicalKeyboardKey.keyC, then: 1);
    expect(p.state.track.subtitle.id, 'no');
    await key(t, LogicalKeyboardKey.keyC, then: 1);
    expect(p.state.track.subtitle.id, isNot('no'));
    await stopApp(t);
    await startApp(t, settings: {'audioLang': 'jpn', 'subtitleLang': 'eng'});
    await play(t, 'tt9001:1:1');
    await wait(t, 1.5);
    expect(player(t).state.track.audio.language, 'jpn');
    expect(player(t).state.track.subtitle.title, 'Full');
    await shot('styled-subs');
    // The mouse shows the buttons; the tracks window lists the addon's too.
    final g = await t.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: const Offset(500, 500));
    await g.moveTo(const Offset(520, 520));
    await wait(t, 0.6);
    await shot('controls');
    await t.tap(find.byIcon(Icons.subtitles_outlined).last);
    await waitText(t, 'From your subtitle addons');
    await shot('tracks');
    await t.scrollUntilVisible(find.byIcon(Icons.closed_caption_outlined), 100, scrollable: find.byType(Scrollable).last);
    await t.tap(find.byIcon(Icons.closed_caption_outlined));
    await waitText(t, 'Addon line', max: 15);
    await shot('addon-subs');
    await g.removePointer();
    await stopApp(t);
  });

  testWidgets('mini player and back', (t) async {
    await startApp(t);
    await play(t, 'tt9001:1:1');
    final g = await t.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: const Offset(500, 500));
    await g.moveTo(const Offset(520, 520));
    await wait(t, 0.6);
    await t.tap(find.byIcon(Icons.picture_in_picture_alt_outlined).last);
    await wait(t, 2);
    expect(Desktop.instance.inMini, isTrue);
    final a = pos(t);
    await wait(t, 2);
    expect(pos(t), greaterThan(a + 1), reason: 'keeps playing small');
    await key(t, LogicalKeyboardKey.escape, then: 2);
    expect(Desktop.instance.inMini, isFalse);
    expect(pos(t), greaterThan(a + 2));
    await g.removePointer();
    await stopApp(t);
  });

  testWidgets('marking an intro is used on the next episode', (t) async {
    await startApp(t);
    await play(t, 'tt91006', type: 'movie');
    expect(shows('Skip intro'), isFalse);
    await api('PUT', '/skips/tt91006', body: {'kind': 'intro', 'start': 30, 'end': 60});
    await stopApp(t);
    await startApp(t);
    await play(t, 'tt91006', type: 'movie');
    await seekTo(t, 35);
    await tapText(t, 'Skip intro');
    await wait(t, 0.6);
    expect(pos(t), inInclusiveRange(59, 64));
    await stopApp(t);
  });

  testWidgets('watch together: starts when the guest is ready, and pauses for both', (t) async {
    await startApp(t);
    await play(t, 'tt9001:1:1');
    final g = await t.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: const Offset(500, 500));
    await g.moveTo(const Offset(520, 520));
    await wait(t, 0.6);
    await t.tap(find.byIcon(Icons.groups_outlined).last);
    await wait(t, 3);
    await shot('party');
    final code = texts(t).map((s) => RegExp(r'\b(\d{3}) ?(\d{3})\b').firstMatch(s)).whereType<RegExpMatch>().firstOrNull;
    expect(code, isNotNull, reason: '${texts(t)}');
    final j = await api('POST', '/party/join', body: {'code': '${code![1]}${code[2]}', 'name': 'Guest'}) as Map;
    final head = {'X-Party-Token': '${j['token']}'};
    Future<Map> guest(bool ready) async => await api('POST', '/party/${j['id']}/sync',
        body: {'ready': ready, 'buffering': !ready, 'video_id': 'tt9001:1:1'}, more: head) as Map;
    if (find.text('Close').evaluate().isNotEmpty) {
      await t.tap(find.text('Close').last);
    } else {
      await key(t, LogicalKeyboardKey.escape);
    }
    await guest(false);
    await wait(t, 2);
    expect(player(t).state.playing, isFalse);
    var s = <dynamic, dynamic>{};
    for (var i = 0; i < 8; i++) {
      s = await guest(true);
      await wait(t, 1);
    }
    expect(player(t).state.playing, isTrue, reason: '$s');
    expect(s['playing'], isTrue);
    await key(t, LogicalKeyboardKey.space, then: 1.5);
    s = await guest(true);
    expect(s['playing'], isFalse, reason: 'the leader paused');
    await g.removePointer();
    await stopApp(t);
  });

  testWidgets('extras: even loudness, upscaling, seek preview, skip this release', (t) async {
    await startApp(t, settings: {'normalizeAudio': true}, device: {'normalizeAudio': true});
    await play(t, 'tt9001:1:1');
    Future<String> prop(String k) => (player(t).platform as NativePlayer).getProperty(k);
    expect(await prop('af'), contains('dynaudnorm'));
    // What Android uses instead: the option has to exist.
    await (player(t).platform as NativePlayer).setProperty('ad-lavc-ac3drc', '1');
    expect(double.parse(await prop('ad-lavc-ac3drc')), 1);
    await key(t, LogicalKeyboardKey.keyU, then: 1);
    expect(shows('Upscaling on'), isTrue, reason: texts(t).join(' | '));
    expect(await prop('glsl-shaders'), contains('Anime4K'));
    final a = pos(t);
    await wait(t, 5);
    expect(pos(t), greaterThan(a + 1), reason: 'keeps playing');
    await key(t, LogicalKeyboardKey.keyU, then: 1);
    expect(await prop('glsl-shaders'), isEmpty);
    final size = t.getSize(find.byType(PlayerScreen));
    final g = await t.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: Offset(size.width / 2, size.height - 120));
    await g.moveTo(Offset(size.width / 2, size.height - 56 - 18));
    await wait(t, 3);
    await shot('seek-preview');
    expect(find.descendant(of: find.byType(SeekPreview), matching: find.byType(Texture)), findsOneWidget);
    expect(find.descendant(of: find.byType(SeekPreview), matching: find.textContaining('00:3')), findsOneWidget);
    await g.moveTo(Offset(size.width / 2, 200));
    await wait(t, 0.5);
    // The player's own look can still change after a preview.
    t.state<VideoState>(find.byType(Video)).update(
        subtitleViewConfiguration: const SubtitleViewConfiguration(padding: EdgeInsets.all(99)));
    await wait(t, 0.3);
    expect(t.takeException(), isNull);
    await key(t, LogicalKeyboardKey.keyI, then: 1);
    await tapText(t, 'Garbled picture: skip this release');
    await wait(t, 3);
    expect(app.badReleases, isNotEmpty);
    await waitFor(t, () => playerPage != null && pos(t) > 1, 'another stream');
    await g.removePointer();
    await stopApp(t);
  });
}
