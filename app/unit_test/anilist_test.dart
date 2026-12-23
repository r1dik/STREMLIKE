import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stream_player/settings.dart';
import 'package:stream_player/watch_sync.dart';

import 'support/fakes.dart';

// Run with: flutter test unit_test   (from app/)
// Finishing an episode moves AniList forward, with a pretend AniList.

void main() {
  useLocalServers();

  test('AniList moves forward only, for clear matches only', () async {
    SharedPreferences.setMockInitialValues({'anilistToken': 'test'});
    final app = AppState();
    await app.load();
    expect(app.anilistToken, 'test');
    var progress = 2;
    final saved = <Map<String, dynamic>>[];
    final site = MockClient((r) async {
      if (r.url.host == 'arm.haglund.dev') {
        final id = r.url.queryParameters['id'];
        return http.Response(
            jsonEncode(id == 'tt1'
                // Two entries for season 1: not clear which one.
                ? [{'anilist': 1, 'themoviedb-season': 1}, {'anilist': 2, 'themoviedb-season': 1}]
                : [{'anilist': 77, 'themoviedb-season': 1}, {'anilist': 78, 'themoviedb-season': 2}]),
            200);
      }
      expect(r.headers['Authorization'], 'Bearer test');
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      final vars = Map<String, dynamic>.from(body['variables'] as Map);
      if ('${body['query']}'.contains('mutation')) {
        saved.add(vars);
        progress = vars['p'] as int;
        return http.Response('{"data":{"SaveMediaListEntry":{"id":1}}}', 200);
      }
      return http.Response(
          jsonEncode({
            'data': {
              'Media': {'episodes': 12, 'title': {'english': 'Robot Garden'}, 'mediaListEntry': {'progress': progress}}
            }
          }),
          200);
    });
    Future<List<String>> watch(String meta, int s, int e) =>
        http.runWithClient(() => reportWatched(app, metaId: meta, type: 'series', season: s, episode: e), () => site);

    expect(await watch('tt2', 2, 3), ['AniList: Robot Garden → episode 3']);
    expect(saved.single, {'id': 78, 'p': 3, 's': 'CURRENT'});
    expect(await watch('tt2', 2, 1), isEmpty, reason: 'an earlier episode never moves it back');
    expect(await watch('tt2', 2, 13), isEmpty, reason: 'numbering that doesn\'t fit');
    expect(await watch('tt1', 1, 5), isEmpty, reason: 'two possible seasons');
    expect(saved, hasLength(1));
    expect(await watch('anilist:78', 1, 12), ['AniList: Robot Garden completed']);
    expect(saved.last['s'], 'COMPLETED');
  });
}
