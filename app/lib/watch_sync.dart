import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'anilist.dart';
import 'settings.dart';
import 'trakt.dart';

/// After you finish (or mark) a movie/episode: update AniList and Trakt.
/// Each returns a short message when something changed.
Future<List<String>> reportWatched(AppState app,
    {required String metaId, required String type, int? season, int? episode}) async {
  final results = await Future.wait([
    syncWatchedToAniList(app, metaId: metaId, season: season, episode: episode),
    Trakt.markWatched(metaId: metaId, type: type, season: season, episode: episode)
        .catchError((_) => null),
  ]);
  return results.whereType<String>().toList();
}

/// Shares intro/credits times you marked with SkipDB (an open database other
/// players use), when you've turned that on. Only for IMDb titles.
class SkipDbShare {
  static const kShare = 'skipdbShare';
  static const kKey = 'skipdbKey';
  static const _base = 'https://api.skipdb.tv';

  static Future<String?> _apiKey() async {
    final p = await SharedPreferences.getInstance();
    final existing = p.getString(kKey) ?? '';
    if (existing.isNotEmpty) return existing;
    final r = await http.post(Uri.parse('$_base/api/keys/anonymous')).timeout(const Duration(seconds: 15));
    if (r.statusCode != 201 && r.statusCode != 200) return null;
    final key = (jsonDecode(r.body) as Map)['key'] as String?;
    if (key != null) await p.setString(kKey, key);
    return key;
  }

  /// Returns a message for the user, or null when sharing is off / not possible.
  static Future<String?> submit({
    required String metaId,
    required String kind, // intro | outro
    int? season,
    int? episode,
    required double start,
    double? end,
    required double duration,
  }) async {
    final p = await SharedPreferences.getInstance();
    if (p.getBool(kShare) != true || !metaId.startsWith('tt')) return null;
    final len = (end ?? duration) - start;
    if (len < 5 || (kind == 'intro' && len > 300) || (kind == 'outro' && len > 900)) {
      return 'Not shared: SkipDB needs intros of 5 s-5 min and credits up to 15 min';
    }
    try {
      final key = await _apiKey();
      if (key == null) return 'Couldn\'t share with SkipDB right now';
      final r = await http
          .post(
            Uri.parse('$_base/api/segments'),
            headers: {'Content-Type': 'application/json', 'X-API-Key': key},
            body: jsonEncode({
              'imdb_id': metaId,
              'segment_type': kind,
              if (season != null && episode != null) 'season': season,
              if (season != null && episode != null) 'episode': episode,
              'start_ms': (start * 1000).round(),
              if (end != null) 'end_ms': (end * 1000).round(),
              'duration_ms': (duration * 1000).round(),
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (r.statusCode == 409) return 'SkipDB already has these times';
      if (r.statusCode >= 400) return 'SkipDB didn\'t accept it (${r.statusCode})';
      return 'Shared with SkipDB - thanks!';
    } catch (_) {
      return 'Couldn\'t share with SkipDB right now';
    }
  }
}
