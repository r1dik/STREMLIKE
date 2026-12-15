import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/models.dart';

// Run with: flutter test unit_test   (from app/)

final now = DateTime.utc(2026, 12, 15, 2);

Map<String, dynamic> ep(int season, int episode, [String? released]) => {
      'id': 'show:$season:$episode',
      'title': 'Episode $episode',
      'season': season,
      'episode': episode,
      if (released != null) 'released': released,
    };

MetaDetail show(List<Map<String, dynamic>> videos) =>
    MetaDetail.fromJson({'id': 'show', 'type': 'series', 'name': 'Show', 'videos': videos});

void main() {
  // Black Clover, Dec 2026: 1-11 aired, 12 airs Dec 19, 13-15 have no date yet.
  final blackClover = show([
    for (var e = 1; e <= 11; e++) ep(2, e, '2026-09-${e + 10}T15:00:00.000Z'),
    ep(2, 12, '2026-12-19T15:00:00.000Z'),
    ep(2, 13),
    ep(2, 14),
    ep(2, 15),
  ]);

  Episode byNumber(MetaDetail m, int s, int e) => m.videos.firstWhere((v) => v.season == s && v.episode == e);

  test('next episode not out yet: nothing, never a later one', () {
    expect(blackClover.nextAfter(2, 11, now: now), isNull);
  });

  test('undated episodes after an unaired one are unaired', () {
    expect(byNumber(blackClover, 2, 12).releasedAt(now), isFalse);
    for (final e in [13, 14, 15]) {
      expect(byNumber(blackClover, 2, e).releasedAt(now), isFalse, reason: 'episode $e');
    }
    expect(byNumber(blackClover, 2, 11).releasedAt(now), isTrue);
  });

  test('once the episode airs it shows up, and only that one', () {
    final after = DateTime.utc(2026, 12, 20);
    expect(blackClover.nextAfter(2, 11, now: after)?.episode, 12);
    expect(blackClover.nextAfter(2, 12, now: after), isNull);
  });

  test('undated episodes after the newest aired one are unaired', () {
    final m = show([ep(1, 1, '2026-11-01T00:00:00Z'), ep(1, 2, '2026-11-08T00:00:00Z'), ep(1, 3)]);
    expect(m.nextAfter(1, 1, now: now)?.episode, 2);
    expect(m.nextAfter(1, 2, now: now), isNull);
  });

  test('a gap in the dates before an aired episode counts as aired', () {
    final m = show([ep(1, 1, '2020-01-01T00:00:00Z'), ep(1, 2), ep(1, 3, '2020-01-15T00:00:00Z')]);
    expect(m.nextAfter(1, 1, now: now)?.episode, 2);
    expect(byNumber(m, 1, 2).releasedAt(now), isTrue);
  });

  test('shows with no dates at all are all out', () {
    final m = show([ep(1, 1), ep(1, 2), ep(2, 1)]);
    expect(m.nextAfter(1, 2, now: now)?.season, 2);
    expect(m.videos.every((v) => v.releasedAt(now)), isTrue);
  });

  test('new season: next after the season finale is the aired S2E1', () {
    final m = show([
      ep(1, 1, '2025-01-01T00:00:00Z'),
      ep(1, 2, '2025-01-08T00:00:00Z'),
      ep(2, 1, '2026-12-01T00:00:00Z'),
      ep(2, 2, '2026-12-22T00:00:00Z'),
    ]);
    expect(m.nextAfter(1, 2, now: now)?.season, 2);
    expect(m.nextAfter(2, 1, now: now), isNull);
  });

  test('specials are skipped and do not block', () {
    final m = show([ep(0, 1, '2030-01-01T00:00:00Z'), ep(1, 1, '2026-01-01T00:00:00Z'), ep(1, 2, '2026-01-08T00:00:00Z')]);
    expect(m.nextAfter(1, 1, now: now)?.episode, 2);
    expect(m.nextAfter(0, 0, now: now)?.episode, 1);
  });
}
