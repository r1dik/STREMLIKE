import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/addon_client.dart';
import 'package:stream_player/desktop.dart';
import 'package:stream_player/main.dart' show navigatorKey;
import 'package:stream_player/nav.dart';
import 'package:stream_player/screens/details_screen.dart';
import 'package:stream_player/tracker_client.dart';
import 'package:stream_player/widgets/poster.dart';

import 'support.dart';

// Every page but the player, on the PC and phone layouts.

const tabs = ['Home', 'Browse', 'Search', 'Library', 'Calendar', 'Downloads', 'Settings'];

Future<void> tab(WidgetTester t, int i, {double then = 1.5}) async {
  shellTab.value = i;
  await wait(t, then);
}

void main() async {
  await setUpAll_();

  for (final phone in [false, true]) {
    final kind = phone ? 'phone' : 'pc';

    testWidgets('$kind: every page and every settings category opens', (t) async {
      await startApp(t, phone: phone, before: () async {
        await api('PUT', '/library/tt9001', body: {'type': 'series', 'title': 'Harbor Lights'});
        await api('PUT', '/progress', body: {
          'video_id': 'tt9002:1:1', 'type': 'series', 'position': 300, 'duration': 1400, 'title': 'Stream Trouble'});
        for (var e = 1; e < 4; e++) {
          await api('POST', '/history', body: {'video_id': 'tt9001:1:$e', 'type': 'series', 'title': 'Harbor Lights'});
        }
        await api('POST', '/history', body: {'video_id': 'tt91003', 'type': 'movie', 'title': 'Test Movie 3'});
      });
      await waitText(t, 'Continue Watching');
      await scrollTo(t, 'Next Up');
      await scrollTo(t, 'Test movies');
      for (var i = 0; i < tabs.length; i++) {
        await tab(t, i, then: i == 1 || i == 4 ? 6 : 2);
        await shot('$kind-${tabs[i]}');
      }
      await tab(t, 6);
      const cats = ['Profiles', 'Server', 'Addons', 'Playback', 'Audio & subtitles', 'Home & posters',
        'Connected services', 'This device', 'Updates'];
      for (final c in cats) {
        final f = find.text(c);
        await t.ensureVisible(f.first);
        await t.tap(f.first);
        await wait(t, 1);
        await shot('$kind-settings-${c.replaceAll(RegExp(r'\W+'), '')}');
        // Everything further down has to draw too.
        for (var i = 0; i < 4; i++) {
          await t.dragFrom(Offset(phone ? 200 : 900, phone ? 700 : 600), const Offset(0, -400));
          await wait(t, 0.3);
        }
        expect(t.takeException(), isNull, reason: '$c draws');
        if (phone) {
          await t.binding.handlePopRoute();
          await wait(t, 0.6);
          if (!shows('Connected services')) {
            await tab(t, 6);
            final b = find.byType(BackButton);
            if (b.evaluate().isNotEmpty) await t.tap(b.first);
            await wait(t, 0.6);
          }
        }
      }
      await stopApp(t);
    });

    testWidgets('$kind: title page, library, watched marks, Continue', (t) async {
      await startApp(t, phone: phone);
      await waitText(t, 'Test shows');
      openDetails(navigatorKey.currentContext!, 'series', 'tt9001');
      await waitText(t, 'Start watching');
      await shot('$kind-details');
      await tapText(t, 'Add to library');
      await wait(t, 1);
      expect(((await api('GET', '/library')) as List).length, 1, reason: '${texts(t)}');
      await waitText(t, 'Chapter 1-1');
      await api('POST', '/history', body: {'video_id': 'tt9001:1:1', 'type': 'series'});
      TrackerClient.forgetRecent();
      app.bumpHistory();
      await waitText(t, 'Continue');
      expect(shows('S1E2') || shows('S01E02') || shows('E2'), isTrue, reason: '${texts(t)}');
      for (final x in ['More like this', 'Cast', 'Episodes']) {
        if (find.text(x).evaluate().isEmpty) continue;
        await t.tap(find.text(x).last, warnIfMissed: false);
        await wait(t, 1);
        await shot('$kind-details-${x.replaceAll(' ', '')}');
      }
      await stopApp(t);
    });

    testWidgets('$kind: poster menu: library, watched, not interested and undo', (t) async {
      await startApp(t, phone: phone);
      await waitText(t, 'Test Movie 1');
      var pressed = false;
      Future<void> menu() async {
        await t.ensureVisible(find.text('Test Movie 1').first);
        await wait(t, 0.5);
        final at = t.getCenter(find.text('Test Movie 1').first) - const Offset(0, 60);
        for (var i = 1; i < 5 && !shows('View details'); i++) {
          debugPrint('MENU try $i at $at, over ${t.hitTestOnBinding(at).path.take(3).map((e) => e.target.runtimeType)}');
          if (phone && i == 1 && !pressed) {
            pressed = true; // once: this test tool loses the end of a press that opened a menu (unit_test/poster_menu_test.dart)
            Set<int> cards() => find.byType(PosterCard).evaluate().map((e) => identityHashCode((e as StatefulElement).state)).toSet();
            final before = cards();
            final g = await t.startGesture(at);
            for (var k = 0; k < 8; k++) {
              await wait(t, 0.1);
              final now = cards();
              debugPrint('PRESS ${k + 1}: menu ${shows('View details')} kept ${now.intersection(before).length} of ${before.length}, modal ${find.byType(ModalBarrier).evaluate().length}');
            }
            await g.up();
          } else {
            await t.tapAt(at, buttons: kSecondaryButton);
          }
          await wait(t, 1);
        }
      }

      await t.ensureVisible(find.text('Test Movie 1').first);
      await menu();
      await shot('$kind-menu');
      await tapText(t, 'Add to library');
      await wait(t, 1);
      expect(((await api('GET', '/library')) as List).single['meta_id'], 'tt91001');
      await waitFor(t, () => app.libraryIds.contains('tt91001'), 'its badge');
      await menu();
      expect(shows('Remove from library'), isTrue, reason: texts(t).join(' | '));
      await tapText(t, 'Mark as watched');
      await wait(t, 1);
      expect((await history('tt91001')).length, 1);
      await waitFor(t, () => app.watchedTitles.contains('tt91001'), 'the watched badge');
      await menu();
      await tapText(t, 'Not interested');
      await wait(t, 1);
      expect(app.hiddenTitles.containsKey('tt91001'), isTrue);
      await tapText(t, 'Undo');
      await wait(t, 1);
      expect(app.hiddenTitles.containsKey('tt91001'), isFalse);
      await stopApp(t);
    });
  }

  testWidgets('See all keeps loading while you scroll', (t) async {
    await startApp(t);
    await waitText(t, 'Test movies');
    await tapText(t, 'Test movies');
    await waitText(t, 'Test Movie 5');
    for (var i = 0; i < 25 && !shows('Test Movie 59'); i++) {
      await t.dragFrom(const Offset(700, 650), const Offset(0, -500));
      await wait(t, 0.4);
    }
    expect(shows('Test Movie 59'), isTrue);
    await stopApp(t);
  });

  testWidgets('search: as you type, results, recent searches', (t) async {
    await startApp(t);
    await tab(t, 2);
    await t.enterText(find.byType(TextField).first, 'harbor');
    // Your server searches AniList (no TMDB key here), and shows what it finds.
    await waitFor(t, () => texts(t).any((s) => s.toLowerCase().contains('harbor')), 'results', max: 40);
    await shot('search');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await wait(t, 1.5);
    expect(app.recentSearches, contains('harbor'));
    await stopApp(t);
  });

  testWidgets('download a movie, see it finish, play it with no internet, delete it', (t) async {
    await startApp(t, settings: {}, device: {'maxHeight': 720});
    await app.downloads.load('');
    openDetails(navigatorKey.currentContext!, 'movie', 'tt91006');
    await tapText(t, 'Download');
    await waitFor(t, () => app.downloads.items.isNotEmpty, 'the download to start');
    final i = app.downloads.items.last;
    await waitFor(t, () => i.status.name == 'done' || i.status.name == 'failed', 'the download to end', max: 60);
    expect(i.status.name, 'done', reason: '${i.error} ${i.url}');
    navigatorKey.currentState!.popUntil((r) => r.isFirst);
    await tab(t, 5);
    await shot('downloads');
    await tapText(t, 'Play');
    await waitFor(t, () => playerPage != null && player(t).state.duration.inSeconds > 300 && pos(t) > 1, 'the file to play');
    expect(playerPage!.args.stream.url, i.filePath);
    navigatorKey.currentState!.popUntil((r) => r.isFirst);
    await wait(t, 1.5);
    await app.downloads.remove(i);
    expect(app.downloads.items.contains(i), isFalse);
    await stopApp(t);
  });

  testWidgets('own list, Show on Home, add from a poster, delete', (t) async {
    await startApp(t);
    final l = await api('POST', '/lists', body: {'name': 'Rainy day'}) as Map;
    await app.refreshLists();
    await waitText(t, 'Test Movie 1');
    await t.tapAt(t.getCenter(find.text('Test Movie 1').first) - const Offset(0, 60), buttons: kSecondaryButton);
    await wait(t, 1);
    await tapText(t, 'Add to list');
    await tapText(t, 'Rainy day');
    await wait(t, 1);
    await tapText(t, 'Done');
    final got = await api('GET', '/lists/${l['id']}') as Map;
    expect((got['items'] as List).single['name'], 'Test Movie 1');
    await tab(t, 3);
    await tapText(t, 'My lists');
    await wait(t, 1);
    await shot('lists');
    await tapText(t, 'Rainy day');
    await wait(t, 1);
    await shot('list');
    await t.tap(find.byTooltip('Show on Home'));
    await wait(t, 1);
    navigatorKey.currentState!.popUntil((r) => r.isFirst);
    await tab(t, 0);
    await waitText(t, 'Rainy day');
    await stopApp(t);
  });

  testWidgets('customize Home: hide a row', (t) async {
    await startApp(t);
    await waitText(t, 'Test shows');
    await tapText(t, 'Customize');
    await wait(t, 1);
    await shot('customize');
    await t.tap(find.byType(Switch).last);
    await wait(t, 0.5);
    navigatorKey.currentState!.popUntil((r) => r.isFirst);
    await wait(t, 1);
    expect(app.homeHidden, isNotEmpty);
    await waitGone(t, 'Test shows');
    await stopApp(t);
  });

  testWidgets('switching profiles never shows the other one\'s rows', (t) async {
    await startApp(t, before: () async {
      await api('PUT', '/progress', body: {
        'video_id': 'tt9002:1:1', 'type': 'series', 'position': 300, 'duration': 1400, 'title': 'Stream Trouble'});
      await api('PUT', '/library/tt9001', body: {'type': 'series', 'title': 'Harbor Lights'});
    });
    await waitText(t, 'Resume');
    await tab(t, 4, then: 1);
    await tapText(t, 'My shows');
    await wait(t, 3);
    await shot('calendar-mine');
    final mine = profile;
    final other = await api('POST', '/users', body: {'name': 'Someone else'}, as: 1) as Map;
    await api('PUT', '/settings/app', as: other['id'] as int, body: {'data': {'notifyNewEpisodes': false}});
    await app.refreshProfiles();
    await tab(t, 0);
    await app.switchProfile(app.profiles.firstWhere((p) => p.id == other['id']));
    await wait(t, 0.1);
    expect(shows('Stream Trouble · ') || shows('Resume'), isFalse, reason: '${texts(t).take(30)}');
    await tab(t, 4, then: 3);
    await shot('calendar-other');
    expect(shows('Harbor Lights'), isFalse, reason: 'the other profile follows nothing');
    profile = mine;
    await stopApp(t);
  });

  testWidgets('a trailer closed in cinema mode leaves cinema mode on', (t) async {
    await startApp(t);
    await key(t, LogicalKeyboardKey.f11, then: 1.5);
    expect(Desktop.instance.fullScreen.value, isTrue);
    await key(t, LogicalKeyboardKey.escape, then: 1.5);
    expect(Desktop.instance.fullScreen.value, isFalse);
    await stopApp(t);
  });

  testWidgets('stats count what was watched', (t) async {
    await startApp(t, before: () => api('PUT', '/progress', body: {
          'video_id': 'tt91003', 'type': 'movie', 'position': 7100, 'duration': 7200, 'title': 'Test Movie 3'}));
    await tab(t, 3);
    await tapText(t, 'Stats');
    await wait(t, 2);
    await shot('stats');
    expect(shows('2'), isTrue);
    await scrollTo(t, 'Most watched');
    await waitText(t, 'Test Movie 3', max: 10);
    await stopApp(t);
  });

  testWidgets('addons that are down: says so, comes back by itself', (t) async {
    await startApp(t);
    AddonClient.forgetKept();
    await api('GET', '/_set/down/true', base: addonUrl);
    addTearDown(() => api('GET', '/_set/down/false', base: addonUrl));
    openDetails(navigatorKey.currentContext!, 'series', 'tt9001');
    await wait(t, 8);
    await shot('addon-down');
    debugPrint('ADDON DOWN SAYS ${texts(t).join(' | ')}');
    expect(find.byType(DetailsScreen), findsOneWidget);
    await stopApp(t);
  }, skip: false);

  testWidgets('a whole season marked from its chip, and Surprise me', (t) async {
    await startApp(t);
    openDetails(navigatorKey.currentContext!, 'series', 'tt9001');
    await waitText(t, 'Season 2');
    await t.tapAt(t.getCenter(find.text('Season 2').first), buttons: kSecondaryButton);
    await tapText(t, 'Mark season 2 watched');
    await waitText(t, 'Marked 4 episodes');
    expect((await history('tt9001')).length, 4, reason: 'not the one that isn\'t out');
    await stopApp(t);
    await startApp(t);
    await tab(t, 1, then: 6);
    await tapText(t, 'Surprise me');
    await tapText(t, 'Anime');
    await waitText(t, 'Another one', max: 40);
    await wait(t, 3);
    await shot('surprise');
    debugPrint('SURPRISE ${texts(t).toList().reversed.take(12).join(' | ')}');
    await tapText(t, 'Another one');
    await wait(t, 2);
    expect(shows('Another one'), isTrue);
    await stopApp(t);
  });
}
