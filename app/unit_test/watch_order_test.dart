import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stream_player/device.dart';
import 'package:stream_player/models.dart';
import 'package:stream_player/screens/watch_order_screen.dart';
import 'package:stream_player/settings.dart';
import 'package:stream_player/theme.dart';
import 'package:stream_player/watch_order.dart';

// Run with: flutter test unit_test   (from app/)

Map<String, dynamic> entry(int key, String name,
        {String role = 'main', String format = 'Season', String? date = '2012-01-08', String status = 'out',
        int seen = 0, int? total = 12, bool known = true, List<String> notes = const [], String? storyNote,
        bool own = false, List<int>? first, List<int>? last, bool whole = false}) =>
    {
      'key': key, 'name': name, 'role': role, 'format': format, 'type': format == 'Movie' ? 'movie' : 'series',
      'date': date, 'status': status, 'episodes': total, 'minutes': format == 'Movie' ? 117 : 24, 'poster': null,
      'genres': ['Anime', 'Mystery'], 'notes': notes, 'story_note': storyNote, 'own_order': own, 'ids': ['mal:$key'],
      'whole': whole, 'first': first, 'last': last,
      'watched': {'seen': seen, 'total': total, 'done': total != null && seen >= total, 'known': known},
    };

Map<String, dynamic> ghosts({bool allSeen = false}) => {
      'found': true, 'name': 'Ghosts', 'start': 2, 'unsettled': true, 'cut': false,
      'release': [1, 2, 3, 4, 5], 'story': [4, 3, 1, 2, 5],
      'sections': {'recaps': [6], 'spinoffs': [7]},
      'entries': [
        entry(1, 'Ghosts', seen: 12, date: '2009-07-03'),
        entry(2, 'Ghosts Again', seen: allSeen ? 12 : 3),
        entry(3, 'Ghosts Black', seen: allSeen ? 12 : 0, notes: ['Set before Ghosts, but made later'], date: '2012-12-31'),
        entry(4, 'Origin, a movie with a very long name that has to fit on a phone as well as on a TV: Part One',
            format: 'Movie', total: 1, seen: allSeen ? 1 : 0, date: '2016-01-08'),
        entry(5, 'Ghosts Next', status: 'upcoming', date: null, total: null,
            storyNote: 'Not clear if this comes before or after Ghosts Again, so it\'s placed by release'),
        entry(6, 'Origin Cut', role: 'recap', format: 'Movie', total: 1, notes: ['Recap of Origin']),
        entry(7, 'Ghost Kitchen', role: 'spinoff', own: true),
      ],
    };

/// FilledButton.icon makes a kind of its own, which byType misses.
final filled = find.byWidgetPredicate((w) => w is FilledButton);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => Device.isTv = false);

  test('the order is read as the server sends it', () {
    final o = WatchOrder.fromJson(ghosts());
    expect([for (final e in o.release) e.key], [1, 2, 3, 4, 5]);
    expect([for (final e in o.story!) e.key], [4, 3, 1, 2, 5]);
    expect(o.sections.keys, ['recaps', 'spinoffs']);
    expect(WatchOrder.nextIn(o.release)!.key, 2);
    expect(WatchOrder.nextIn(o.story!)!.key, 4);
    expect(o.release[1].facts, 'Season  ·  2012  ·  12 episodes');
    expect(o.release[1].progress, '3 of 12 watched');
    expect(o.release[3].facts, 'Movie  ·  2016  ·  1 h 57 min');
    expect(o.release[4].facts, 'Season  ·  Not out yet');
    // Hidden from a kids profile: gone everywhere.
    final kids = WatchOrder.fromJson(ghosts(), show: (e) => e.key != 6 && e.key != 2);
    expect([for (final e in kids.release) e.key], [1, 3, 4, 5]);
    expect(kids.sections.keys, ['spinoffs']);
    final bare = WatchOrder.fromJson({'entries': [{'key': 1, 'name': 'A'}], 'release': [1, 9]});
    expect((bare.release.single.name, bare.story, bare.release.single.known), ('A', null, true));
    expect(WatchOrder.nextIn([OrderEntry.fromJson(entry(1, 'A', known: false))]), null);
  });

  test('it says what the order means', () {
    expect(WatchOrder.fromJson(ghosts()).about(byStory: false), startsWith('The order they came out. Best'));
    expect(WatchOrder.fromJson(ghosts()).about(byStory: true), contains("doesn't say"));
    expect(WatchOrder.fromJson({...ghosts(), 'story': null}).about(byStory: false), contains("doesn't say how all"));
    expect(WatchOrder.fromJson({...ghosts(), 'story': null, 'unsettled': false}).about(byStory: false), contains('also the order of the story'));
  });

  test('Play starts the right episode of the right season', () {
    MetaDetail show(String id) => MetaDetail(id: id, type: 'series', name: 'Titan', videos: [
          for (final (s, n) in const [(0, 2), (1, 3), (3, 6)])
            for (var e = 1; e <= n; e++) Episode('$id:$s:$e', 'E$e', s, e, s == 3 && e == 6 ? '2999-01-01' : '2019-01-0$e', null, null),
        ]);
    final part2 = OrderEntry.fromJson(entry(3, 'Titan 3 Part 2', first: [3, 4], last: [3, 6]));
    final tt = show('tt1');
    expect(part2.nextEpisode(tt, {}, const [])!.id, 'tt1:3:4');
    expect(part2.nextEpisode(tt, {'tt1:3:4'}, const [])!.id, 'tt1:3:5');
    // Partway through one of its own episodes; another season's doesn't count.
    expect(
        part2.nextEpisode(tt, {}, [
          {'video_id': 'tt1:1:2', 'updated_at': '2026-02'},
          {'video_id': 'tt1:3:5', 'updated_at': '2026-01'},
        ])!.id,
        'tt1:3:5');
    // All seen: from its first episode, never an unaired one.
    expect(part2.nextEpisode(tt, {'tt1:3:4', 'tt1:3:5'}, const [])!.id, 'tt1:3:4');
    // Not known which episodes are its own: no guess (its page opens).
    expect(OrderEntry.fromJson(entry(3, 'T')).nextEpisode(tt, {}, const []), null);
    expect(OrderEntry.fromJson(entry(3, 'T', whole: true)).nextEpisode(tt, {}, const [])!.id, 'tt1:1:1');
    // Any other id is a page about just this one.
    expect(OrderEntry.fromJson(entry(3, 'T')).nextEpisode(show('mal:3'), {}, const [])!.id, 'mal:3:1:1');
  });

  Future<void> open(WidgetTester t, Size size, Map<String, dynamic>? Function() answer) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(ChangeNotifierProvider.value(
      value: AppState(),
      child: MaterialApp(
        theme: buildTheme(),
        home: WatchOrderScreen(type: 'series', id: 'mal:2', name: 'Ghosts Again', load: () async => answer()),
      ),
    ));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
  }

  for (final (name, size) in const [('phone', Size(360, 740)), ('TV', Size(960, 540)), ('PC', Size(1400, 860))]) {
    testWidgets('the page fits a $name, and switches to story order', (t) async {
      Device.isTv = name == 'TV';
      await open(t, size, ghosts);
      expect(find.text('1 of 4 watched'), findsOneWidget);
      expect(find.text('Continue: Ghosts Again'), findsOneWidget);
      expect(find.textContaining("You're here"), findsOneWidget);
      expect(find.textContaining('Not clear if'), findsNothing);
      await t.tap(find.text('Story order'));
      await t.pump();
      expect(find.textContaining('Start with: Origin').evaluate().length + find.textContaining('Next: Origin').evaluate().length, 1);
      await t.scrollUntilVisible(find.text('Ghost Kitchen'), 200);
      expect(find.text('Spin-offs'), findsOneWidget);
      expect(t.takeException(), null);
    });
  }

  testWidgets('a TV remote reaches the orders and every title', (t) async {
    Device.isTv = true;
    await open(t, const Size(960, 540), ghosts);
    BuildContext focused() => FocusManager.instance.primaryFocus!.context!;
    bool inside(Finder f) => f.evaluate().any((e) {
          var hit = e == focused();
          focused().visitAncestorElements((a) {
            hit = hit || a == e;
            return !hit;
          });
          return hit;
        });
    expect(inside(filled), isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pump();
    expect(inside(find.byType(ChoiceChip)), isTrue);
    final reached = <String>{};
    for (var i = 0; i < 12; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pump(const Duration(milliseconds: 300));
      for (final e in ['Ghosts Black', 'Ghosts Next', 'Origin Cut', 'Ghost Kitchen']) {
        final tile = find.ancestor(of: find.text(e), matching: find.byType(InkWell));
        if (inside(tile)) reached.add(e);
      }
    }
    expect(reached, {'Ghosts Black', 'Ghosts Next', 'Origin Cut', 'Ghost Kitchen'});
  });

  testWidgets('everything watched, not an anime, and a server problem', (t) async {
    Device.isTv = true;
    await open(t, const Size(960, 540), () => ghosts(allSeen: true));
    expect(find.text('4 of 4 watched'), findsOneWidget);
    expect(filled, findsNothing);
    await t.pumpWidget(const SizedBox());
    await open(t, const Size(960, 540), () => null);
    expect(find.textContaining("doesn't list this one"), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    var busy = true;
    await open(t, const Size(960, 540), () => busy ? throw Exception('AniList is busy, try again in a minute') : ghosts());
    expect(find.text('AniList is busy, try again in a minute'), findsOneWidget);
    busy = false;
    await t.tap(find.text('Try again'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('1 of 4 watched'), findsOneWidget);
  });
}
