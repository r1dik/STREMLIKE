import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/desktop.dart';
import 'package:stream_player/main.dart' show navigatorKey;
import 'package:stream_player/screens/channels_screen.dart';
import 'package:stream_player/screens/tune_screen.dart';

import 'support.dart';

// TV channels in the real app, against the real server and a pretend addon.

const couriers = {'id': 'tt9010', 'type': 'series', 'name': 'Space Couriers', 'kind': 'shows'};
const blade = {'id': 'kitsu:9012', 'type': 'series', 'name': 'Blade Academy', 'kind': 'anime'};
const broken = {'id': 'tt9013', 'type': 'series', 'name': 'Broken Show', 'kind': 'shows'};
const japan = {'id': 'kitsu:9014', 'type': 'series', 'name': 'Japan Only', 'kind': 'anime'};

Future<int> list(String name, List<Map<String, Object>> items) async =>
    (await api('POST', '/lists', body: {'name': name, 'items': items}) as Map)['id'] as int;

/// A channel from a list, where the day (4 PM) began [ago] minutes ago.
Future<int> channel(String name, int listId, {int ago = 10}) async {
  final u = DateTime.now().toUtc();
  var tz = 16 * 60 + ago - (u.hour * 60 + u.minute);
  if (tz > 14 * 60) tz -= 24 * 60;
  if (tz < -14 * 60) tz += 24 * 60;
  return (await api('POST', '/channels', body: {'name': name, 'list_id': listId, 'tz': tz}) as Map)['id'] as int;
}

Future<Map> look(int id) async => await api('GET', '/channels/$id') as Map;

Future<Map> ready(int id, {int shows = 1}) async {
  for (var i = 0; i < 80; i++) {
    final c = await look(id);
    if ((c['slots'] as List).isNotEmpty && c['loading'] == 0 && c['shows'] as int >= shows) return c;
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  fail('Channel $id never got ready: ${await look(id)}');
}

Future<void> guide(WidgetTester t) async {
  navigatorKey.currentState!.push(MaterialPageRoute<void>(builder: (_) => const ChannelsScreen()));
  await waitText(t, 'On now');
}

String get onScreen => playerPage!.args.channel!.channel.name;

Future<void> channelPlays(WidgetTester t, String name) async {
  await waitFor(t, () => find.byType(TuneScreen).evaluate().isEmpty && playerPage?.args.channel?.channel.name == name,
      'channel $name', max: 60);
  await waitFor(t, () => player(t).state.duration.inSeconds > 60 && pos(t) > 1.2, '$name to play', max: 45);
}

void main() async {
  await setUpAll_();

  testWidgets('pc: make a channel, join part way, nothing saved, change channel, start over', (t) async {
    await startApp(t, before: () async {
      await list('Space night', [couriers]);
      final two = await channel('Swords', await list('Swords', [blade, japan]), ago: 12);
      await ready(two);
    });
    await waitText(t, 'TV channels');
    await tapText(t, 'TV channels');
    await waitText(t, 'Swords');
    await tapText(t, 'New channel');
    await waitText(t, 'Toonami');
    await shot('pc-new-channel');
    await scrollTo(t, 'Space night');
    await tapText(t, 'Space night');
    await waitFor(t, () => find.text('On now').evaluate().length == 2, 'both channels', max: 40);
    await wait(t, 1.5);
    await shot('pc-guide');
    await t.tap(find.text('Blade Academy').first); // what's on now (the rest of the day follows)
    await channelPlays(t, 'Swords');
    expect(pos(t), inInclusiveRange(11 * 60, 14.5 * 60), reason: 'joins where the channel is');
    await shot('pc-channel');
    final p = player(t);
    await key(t, LogicalKeyboardKey.keyF, then: 1.5);
    expect(Desktop.instance.fullScreen.value, isTrue);
    await key(t, LogicalKeyboardKey.pageUp, then: 0.5);
    await channelPlays(t, 'Space night');
    expect(Desktop.instance.fullScreen.value, isTrue, reason: 'stays full screen');
    expect(p, isNot(same(player(t))));
    await wait(t, 12);
    await seekTo(t, 1190); // the credits: would count as watched, or offer Up next
    await wait(t, 2);
    expect(shows('Up next'), isFalse);
    expect(await history(), isEmpty, reason: 'a channel marks nothing watched');
    expect(await api('GET', '/continue-watching'), isEmpty);
    // To the end: the next one starts by itself, from its beginning.
    final was = playerPage!.args.channel!.tuned.slot.id;
    await seekTo(t, 1226);
    await waitFor(t, () => playerPage?.args.channel != null && playerPage!.args.channel!.tuned.slot.id != was, 'the next programme', max: 60);
    await channelPlays(t, 'Space night');
    expect(pos(t), lessThan(30));
    expect(Desktop.instance.fullScreen.value, isTrue);
    await key(t, LogicalKeyboardKey.pageDown, then: 0.5);
    await channelPlays(t, 'Swords');
    final video = playerPage!.args.videoId;
    // The mouse moves: the controls show.
    final m = TestPointer(9, PointerDeviceKind.mouse);
    for (var i = 0; i < 5; i++) {
      await t.sendEventToBinding(m.hover(Offset(300.0 + i * 20, 300)));
      await wait(t, 0.15);
    }
    await shot('pc-controls');
    await t.tap(find.byTooltip('Start over').last, warnIfMissed: false);
    await waitFor(t, () => playerPage != null && playerPage!.args.channel == null, 'Start over', max: 30);
    await playing(t, video);
    expect(pos(t), lessThan(30), reason: 'from the beginning');
    await seekTo(t, 400);
    await wait(t, 14);
    final cw = await api('GET', '/continue-watching') as List;
    expect(cw.map((e) => (e as Map)['video_id']), [video], reason: 'from then on it\'s saved as usual');
    await stopApp(t);
  });

  testWidgets('a show that will not play here is replaced, and the guide says so', (t) async {
    late int id;
    await startApp(t, before: () async {
      final l = await list('Trouble', [broken]);
      id = await channel('Trouble', l);
      await ready(id);
      await api('POST', '/lists/$l/items', body: {'items': [couriers]});
      await ready(id, shows: 2);
    });
    await guide(t);
    expect(shows('Broken Show'), isTrue);
    await wait(t, 1.5); // the page slides in
    await t.tap(find.text('Broken Show').first);
    await channelPlays(t, 'Trouble');
    expect(playerPage!.args.showName, 'Space Couriers');
    await key(t, LogicalKeyboardKey.escape, then: 0.5);
    navigatorKey.currentState!.pop();
    await waitText(t, 'Instead of Broken Show');
    await shot('pc-swap');
    await stopApp(t);
  });

  testWidgets('anime with no English is skipped, and shows can be taken off', (t) async {
    late int id;
    await startApp(t, phone: true, before: () async {
      id = await channel('Mix', await list('Mix', [couriers, blade, japan]));
      await ready(id, shows: 2);
      for (var i = 0; i < 160 && (await look(id))['checking'] != 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    });
    await guide(t);
    await shot('phone-guide');
    await tapText(t, 'Schedule & shows');
    await waitText(t, 'On now');
    await shot('phone-schedule');
    await tapText(t, 'Shows');
    await waitText(t, 'Japan Only');
    expect(shows('Skipped: nothing ready to play'), isTrue, reason: texts(t).join(' | '));
    await shot('phone-shows');
    await t.tap(find.text('Take off').first);
    await waitText(t, 'Put back');
    await tapText(t, 'Schedule');
    await wait(t, 1);
    await tapText(t, 'Watch');
    await channelPlays(t, 'Mix');
    await shot('phone-channel');
    await stopApp(t);
  });

  testWidgets('Fire TV: guide, up and down, the menu, all by remote', (t) async {
    const ok = LogicalKeyboardKey.select, back = LogicalKeyboardKey.goBack;
    const up = LogicalKeyboardKey.arrowUp, down = LogicalKeyboardKey.arrowDown, right = LogicalKeyboardKey.arrowRight;
    await startApp(t, tv: true, before: () async {
      await ready(await channel('One', await list('One', [couriers]), ago: 5));
      await ready(await channel('Two', await list('Two', [blade]), ago: 7));
    });
    await guide(t);
    await wait(t, 1);
    await shot('tv-guide');
    expect(focusedText(t), contains('Space Couriers'));
    await key(t, down, times: 2);
    debugPrint('GUIDE DOWN ${focusedText(t)}');
    await key(t, up, times: 2);
    debugPrint('GUIDE UP ${focusedText(t)}');
    for (var i = 0; i < 6 && !focusedText(t).contains('Space Couriers'); i++) {
      await key(t, focusedText(t).contains('Blade') ? up : down);
      debugPrint('GUIDE ${focusedText(t)}');
    }
    await key(t, ok, then: 1);
    await channelPlays(t, 'One');
    await shot('tv-channel');
    expect(pos(t), inInclusiveRange(4 * 60, 8 * 60));
    await key(t, up, then: 1);
    await channelPlays(t, 'Two');
    await key(t, down, then: 1);
    await channelPlays(t, 'One');
    await key(t, ok, then: 0.6);
    expect(player(t).state.playing, isTrue, reason: 'OK opens the menu');
    final menu = <String>[];
    for (var i = 0; i < 6; i++) {
      menu.add(focusedText(t));
      await key(t, right);
    }
    debugPrint('MENU $menu');
    expect(menu.any((m) => m.contains('Start over')), isTrue, reason: '$menu');
    await shot('tv-menu');
    await key(t, back, then: 0.5);
    await key(t, back, then: 1.5);
    expect(playerPage, isNull);
    expect(shows('On now'), isTrue);
    await stopApp(t);
  });
}
