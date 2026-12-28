import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:stream_player/app_log.dart';
import 'package:stream_player/device.dart';
import 'package:stream_player/main.dart' show navigatorKey;
import 'package:stream_player/party.dart';
import 'package:stream_player/screens/player_screen.dart';

import 'support.dart';

// Two real apps, each its own process with its own video engine, watching
// together through a real server. ROLE says which one this is; they take
// turns through files in SYNC.

final env = Platform.environment;
final host = env['ROLE'] == 'host';
final layout = env['LAYOUT'] ?? 'pc';
final dir = env['SYNC']!;
const guestAddon = 'http://127.0.0.1:7002';

final _log = File('$dir/${env['ROLE']}.log').openSync(mode: FileMode.append);
void say(String s) => _log.writeStringSync('${DateTime.now().millisecondsSinceEpoch} $s\n');

void mark(String name, [String value = '']) {
  say('MARK $name $value');
  File('$dir/$name.tmp').writeAsStringSync(value);
  File('$dir/$name.tmp').renameSync('$dir/$name.mark');
}

bool marked(String name) => File('$dir/$name.mark').existsSync();
Future<String> on(WidgetTester t, String name, {int max = 90}) async {
  await waitFor(t, () => marked(name) || marked('failed'), 'the other app: $name', max: max);
  if (marked('failed')) fail('the other app failed');
  say('SAW $name');
  return File('$dir/$name.mark').readAsStringSync();
}

bool isPlaying(WidgetTester t) => player(t).state.playing;

/// Nothing plays for [seconds].
Future<void> staysPaused(WidgetTester t, double seconds, double at) async {
  final end = DateTime.now().add(Duration(milliseconds: (seconds * 1000).round()));
  while (DateTime.now().isBefore(end)) {
    expect(isPlaying(t), isFalse, reason: 'plays before Play was pressed');
    expect(pos(t), closeTo(at, 1.0), reason: 'moved');
    expect(shows('Couldn\'t play'), isFalse);
    expect(shows('Trying another'), isFalse);
    await wait(t, 0.2);
  }
}

String card(WidgetTester t) => [
      for (final i in t.widgetList<Icon>(find.byType(Icon)))
        if (i.icon == Icons.check_circle) 'CHECK' else if (i.icon == Icons.hourglass_top) 'HOURGLASS',
      ...texts(t).where((s) => RegExp('ready|Loading it|Waiting for|loading|leader|joined|Start without|Play').hasMatch(s)),
    ].join(' | ');

int icons(IconData i) => find.byIcon(i).evaluate().length;

Timer? _sampler;
void sample(WidgetTester t) {
  _sampler?.cancel();
  _sampler = Timer.periodic(const Duration(milliseconds: 200), (_) {
    try {
      // (Not through the tester: it's busy waiting most of the time.)
      final el = find.byType(PlayerScreen, skipOffstage: false).evaluate().last as StatefulElement;
      final s = ((el.state as dynamic).player as Player).state;
      say('POS ${(s.position.inMilliseconds / 1000).toStringAsFixed(3)} ${s.playing ? 1 : 0} ${s.rate}');
    } catch (_) {}
  });
}

/// The card fits on the screen and says what it should.
void cardFits(WidgetTester t) {
  final f = find.ancestor(of: find.textContaining(RegExp('Loading it for everyone|Everyone.s ready|Nobody has joined')), matching: find.byType(Card));
  final r = t.getRect(f.first), screen = t.getSize(find.byType(PlayerScreen).last);
  say('CARD ${card(t)}  at $r on $screen');
  expect(Offset.zero & screen, predicate<Rect>((s) => s.contains(r.topLeft) && s.contains(r.bottomRight)));
  expect(r.width, greaterThan(200));
}

Future<void> pressPlay(WidgetTester t) => key(t, layout == 'tv' ? LogicalKeyboardKey.select : LogicalKeyboardKey.space);

void main() {
  say('main');
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  debugPrint = (m, {wrapWidth}) => say('PRINT $m');
  testWidgets('watch together', timeout: const Timeout(Duration(minutes: 20)), (t) async {
    var ok = false;
    say('test runs');
    try {
      await setUpAll_();
      say('set up');
      await startApp(t, tv: layout == 'tv', phone: layout == 'phone');
      if (host) {
        await hostSide(t);
      } else {
        await guestSide(t);
      }
      _sampler?.cancel();
      await stopApp(t);
      ok = true;
      say('OK');
    } catch (e, st) {
      say('FAILED $e\n$st');
      await shot('${env['ROLE']}-$layout-failed');
      say('CARD ${card(t)}');
      say('LOG ${AppLog.text().split('\n').reversed.take(40).toList().reversed.join('\n')}');
      if (!marked('failed')) mark('failed');
    }
    _sampler?.cancel();
    _log.flushSync();
    exit(ok ? 0 : 1);
  });
}

Future<void> hostSide(WidgetTester t) async {
  final ctx = navigatorKey.currentContext!;
  final tv = layout == 'tv';

  say('== 1. from a lobby');
  unawaited(startPartyLobby(ctx));
  await waitText(t, 'Watching together');
  mark('code', '${PartySession.instance.state!['code']}');
  await on(t, 'joined');
  await wait(t, 0.5);
  await tapText(t, 'Close');
  await api('GET', '/_set/hold/true', base: guestAddon);
  await play(t, 'tt9004:1:1', started: false);
  await waitFor(t, () => playerPage != null, 'the player');
  sample(t);
  await waitText(t, 'Loading it for everyone');
  await waitFor(t, () => icons(Icons.check_circle) == 1 && icons(Icons.hourglass_top) == 1, 'my check mark only');
  cardFits(t);
  await shot('$layout-1-host-loading');
  await staysPaused(t, 5, 0);
  await pressPlay(t);
  await waitText(t, 'Still waiting for', max: 3);
  await staysPaused(t, 5, 0);
  await api('GET', '/_set/hold/false', base: guestAddon);
  await waitText(t, 'Everyone\'s ready', max: 40);
  expect(icons(Icons.check_circle), 2);
  cardFits(t);
  await shot('$layout-2-host-ready');
  mark('ready1');
  await staysPaused(t, 50, 0); // longer than the player gives a stream to start
  expect(shows('Everyone\'s ready'), isTrue);
  if (!tv) {
    await t.tapAt(const Offset(60, 200)); // a stray click on the picture
    await wait(t, 1);
    expect(isPlaying(t), isFalse);
  } else {
    expect(focusedText(t), contains('Play for everyone'));
  }
  mark('pressing1');
  if (layout == 'pc') {
    await tapText(t, 'Play for everyone');
  } else {
    await pressPlay(t);
  }
  await waitFor(t, () => isPlaying(t) && pos(t) > 0.5, 'playing', max: 8);
  mark('go1');
  await wait(t, 45);
  expect(isPlaying(t), isTrue);
  say('== pause, play and jump');
  mark('pausing');
  await pressPlay(t);
  await wait(t, 1);
  expect(isPlaying(t), isFalse);
  await wait(t, 2);
  mark('paused', '${pos(t)}');
  await on(t, 'paused-ok');
  if (tv) await key(t, LogicalKeyboardKey.goBack);
  await pressPlay(t);
  await wait(t, 1);
  expect(isPlaying(t), isTrue);
  await wait(t, 3);
  mark('resumed');
  await on(t, 'resumed-ok');
  await seekTo(t, 150);
  await wait(t, 6);
  mark('jumped', '${pos(t)}');
  await wait(t, 90);

  say('== 2. next episode, and going without someone');
  await api('GET', '/_set/hold/true', base: guestAddon);
  await seekTo(t, 326);
  await waitFor(t, () => playerPage?.args.videoId == 'tt9004:1:2', 'the next episode', max: 60);
  await waitFor(t, () => icons(Icons.check_circle) == 1 && icons(Icons.hourglass_top) == 1, 'my check mark only');
  await wait(t, 1);
  await staysPaused(t, 6, 0);
  await waitText(t, 'Start without');
  cardFits(t);
  await shot('$layout-3-host-without');
  if (tv) {
    await key(t, LogicalKeyboardKey.arrowUp);
    expect(focusedText(t), contains('Start without'));
    await key(t, LogicalKeyboardKey.select);
  } else {
    await tapText(t, 'Start without');
  }
  await waitFor(t, () => isPlaying(t) && pos(t) > 0.5, 'playing without them', max: 8);
  for (var i = 0; i < 30; i++) {
    await wait(t, 0.2);
    expect(isPlaying(t), isTrue, reason: 'held up by someone left out');
  }
  await api('GET', '/_set/hold/false', base: guestAddon);
  mark('without');
  await on(t, 'caught-up');
  expect(isPlaying(t), isTrue);
  await pressPlay(t);
  await wait(t, 0.8);
  expect(isPlaying(t), isFalse, reason: 'keys still work the player after the card');
  await PartySession.instance.leave();
  await wait(t, 2);
  mark('ended');
  await stopApp(t);

  say('== 3. from the player, mid-video');
  await startApp(t, tv: tv, phone: layout == 'phone');
  await play(t, 'tt9004:1:1');
  await seekTo(t, 100);
  await wait(t, 2);
  if (tv) {
    await key(t, LogicalKeyboardKey.arrowUp, then: 0.6);
    for (var i = 0; i < 12 && !focusedText(t).contains('Watch together'); i++) {
      await key(t, LogicalKeyboardKey.arrowRight);
    }
    await key(t, LogicalKeyboardKey.select);
  } else {
    final g = await t.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: const Offset(500, 300));
    await g.moveTo(const Offset(520, 320));
    await wait(t, 0.6);
    await t.tap(find.byIcon(Icons.groups_outlined).last);
    await g.removePointer();
  }
  await waitText(t, 'Watching together');
  await wait(t, 1.5);
  expect(isPlaying(t), isFalse);
  await tapText(t, 'Close');
  await wait(t, 1.5);
  await waitText(t, 'Nobody has joined yet');
  if (tv) expect(focusedText(t), contains('Play'));
  cardFits(t);
  await shot('$layout-4-host-alone');
  final at = pos(t);
  mark('code2', '${PartySession.instance.state!['code']}');
  await on(t, 'joined2');
  await waitText(t, 'Everyone\'s ready', max: 40);
  expect(icons(Icons.check_circle), 2);
  mark('ready2', '$at');
  await staysPaused(t, 8, at);
  mark('pressing2');
  await wait(t, 0.3);
  if (tv) expect(focusedText(t), contains('Play for everyone'));
  await pressPlay(t);
  await waitFor(t, () => isPlaying(t) && pos(t) > at + 0.5, 'playing', max: 8);
  mark('go2');
  await wait(t, 20);
  mark('end');
  await wait(t, 3);
}

Future<void> join(WidgetTester t, String code) async {
  unawaited(showJoinParty(navigatorKey.currentContext!));
  await waitText(t, 'Join watch together');
  await t.enterText(find.byType(TextField).last, code);
  await tapText(t, 'Join');
}

Future<void> guestSide(WidgetTester t) async {
  Future<void> near(String what, double at, double within) async {
    say('CHECK $what mine ${pos(t)} theirs $at');
    expect(pos(t), closeTo(at, within), reason: what);
  }

  await join(t, await on(t, 'code'));
  await waitText(t, 'Waiting for');
  mark('joined');
  await waitFor(t, () => playerPage != null, 'the player to open by itself');
  sample(t);
  await waitText(t, 'Loading it for everyone');
  cardFits(t);
  await shot('$layout-1-guest-loading');
  await waitText(t, 'Everyone\'s ready', max: 60);
  expect(icons(Icons.check_circle), 2);
  expect(shows('to press Play'), isTrue);
  expect(shows('Play for everyone'), isFalse);
  cardFits(t);
  await shot('$layout-2-guest-ready');
  // A guest can't start it
  await t.tapAt(const Offset(30, 200));
  unawaited(player(t).playOrPause());
  await wait(t, 0.5);
  while (!marked('pressing1')) {
    await staysPaused(t, 0.4, 0);
    if (marked('failed')) fail('host failed');
  }
  await on(t, 'go1');
  await waitFor(t, () => isPlaying(t) && pos(t) > 0.3, 'playing with them', max: 5);
  await on(t, 'pausing');
  await wait(t, 2.5);
  expect(isPlaying(t), isFalse);
  await near('paused', double.parse(await on(t, 'paused')), 0.5);
  // A guest's own press changes nothing
  await pressPlay(t);
  await wait(t, 2.5);
  expect(isPlaying(t), isFalse, reason: 'the leader controls it');
  mark('paused-ok');
  await on(t, 'resumed');
  expect(isPlaying(t), isTrue);
  mark('resumed-ok');
  await near('jumped', double.parse(await on(t, 'jumped')), 1.5);

  await waitFor(t, () => playerPage?.args.videoId == 'tt9004:1:2', 'the next episode', max: 150);
  await on(t, 'without');
  await waitFor(t, () => isPlaying(t) && pos(t) > 6, 'catching up', max: 30);
  await wait(t, 3);
  mark('caught-up');
  await on(t, 'ended');
  await wait(t, 4);
  await stopApp(t);

  await startApp(t, tv: layout == 'tv', phone: layout == 'phone');
  await join(t, await on(t, 'code2'));
  mark('joined2');
  await waitText(t, 'Everyone\'s ready', max: 60);
  await near('mid-video', double.parse(await on(t, 'ready2')), 1);
  while (!marked('pressing2')) {
    expect(isPlaying(t), isFalse);
    await wait(t, 0.2);
    if (marked('failed')) fail('host failed');
  }
  await on(t, 'go2');
  await waitFor(t, () => isPlaying(t), 'playing with them', max: 5);
  await on(t, 'end');
}
