import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/lists.dart';
import 'package:stream_player/screens/browse_screen.dart';

void main() {
  test('a list is read as the server sends it', () {
    final l = UserList.fromJson({
      'id': 4, 'name': 'Heists', 'query': 'heist shows', 'auto': true, 'pinned': true, 'count': 12,
      'posters': ['https://p/1.jpg'], 'updated_at': '2026-12-22T08:00:00', 'has': true,
    });
    expect((l.id, l.name, l.query, l.auto, l.pinned, l.count, l.has), (4, 'Heists', 'heist shows', true, true, 12, true));
    expect(l.homeKey, 'list:4');
    final bare = UserList.fromJson({'id': 5, 'name': 'Mine'});
    expect((bare.auto, bare.pinned, bare.count, bare.has, bare.query), (false, false, 0, false, ''));
  });

  test('a category makes a tidy name', () {
    expect(listNameFor('  time travel   anime '), 'Time travel anime');
    expect(listNameFor(''), '');
    expect(listNameFor('x' * 200).length, 80);
  });

  test('mixed lists take turns between movies, shows and anime', () {
    expect(takeTurns([['m1', 'm2', 'm3'], ['s1'], ['a1', 'a2']]), ['m1', 's1', 'a1', 'm2', 'a2', 'm3']);
    expect(takeTurns<String>([]), isEmpty);
  });

  test('a pinned list goes under what you are in the middle of', () {
    expect(orderWithPinned(['continue', 'new', 'nextup', 'because', 'cat'], 'list:1'),
        ['continue', 'new', 'nextup', 'list:1', 'because', 'cat']);
    expect(orderWithPinned(['cat', 'list:1'], 'list:1'), ['list:1', 'cat']);
    expect(orderWithPinned(['continue', 'list:1', 'cat', 'list:2'], 'list:2'), ['continue', 'list:1', 'list:2', 'cat']);
  });

  test('titles keep what a list needs, and kids only see what suits them', () {
    final anime = BrowseItem.fromJson({
      'id': 'mal:1', 'type': 'series', 'name': 'Gate', 'poster': 'https://p/1.jpg', 'year': '2011', 'kind': 'anime',
      'genres': ['Anime', 'Thriller'], 'aliases': ['kitsu:5'], 'anime': {'mal': 1, 'anilist': 9, 'title': 'Gate'},
    });
    final again = BrowseItem.fromJson(anime.toListItem());
    expect((again.id, again.name, again.malId, again.anilistId, again.kind), ('mal:1', 'Gate', 1, 9, 'anime'));
    expect(again.aliases, ['kitsu:5']);
    expect(again.fitsKids('older'), isFalse);

    BrowseItem from(String? level) =>
        BrowseItem.fromJson({'id': 'tt1', 'type': 'movie', 'name': 'T', if (level != null) 'kids_ok': level});
    expect(from(null).fitsKids('older'), isFalse); // nothing known about it
    expect(from('young').fitsKids('young'), isTrue);
    expect(from('young').fitsKids('older'), isTrue);
    expect(from('older').fitsKids('young'), isFalse);
  });
}
