import 'dart:convert';

import 'package:http/http.dart' as http;

import 'anilist.dart';
import 'models.dart';
import 'settings.dart';

/// TMDB, for movie collections and as a backup for "More like this" and
/// actor pages. Needs your own free API key (the same one AIOMetadata uses).
class Tmdb {
  final String key;
  Tmdb(this.key);
  static final Map<String, dynamic> _cache = {};

  bool get _isBearer => key.length > 60; // v4 "read access token"

  Future<dynamic> get(String path, [Map<String, String> q = const {}]) async {
    final uri = Uri.https('api.themoviedb.org', '/3$path', {
      ...q,
      if (!_isBearer) 'api_key': key,
    });
    final cacheKey = uri.toString();
    if (_cache.containsKey(cacheKey)) return _cache[cacheKey];
    final r = await http.get(uri, headers: {
      'Accept': 'application/json',
      if (_isBearer) 'Authorization': 'Bearer $key',
    }).timeout(const Duration(seconds: 15));
    if (r.statusCode == 401) throw Exception('TMDB rejected the API key');
    if (r.statusCode != 200) throw Exception('TMDB returned ${r.statusCode}');
    return _cache[cacheKey] = jsonDecode(utf8.decode(r.bodyBytes));
  }

  /// TMDB id for a title, using its ids or looking up the IMDb id.
  Future<int?> tmdbId(MetaDetail meta) async {
    final direct = int.tryParse(meta.ids['tmdb'] ?? '');
    if (direct != null) return direct;
    final imdb = meta.ids['imdb'];
    if (imdb == null) return null;
    final j = await get('/find/$imdb', {'external_source': 'imdb_id'});
    final list = (j[meta.type == 'movie' ? 'movie_results' : 'tv_results'] as List?) ?? const [];
    return list.isEmpty ? null : ((list.first as Map)['id'] as num).toInt();
  }

  static String? img(String? path, [String size = 'w342']) =>
      path == null ? null : 'https://image.tmdb.org/t/p/$size$path';
}

class MovieCollection {
  final int id;
  final String name;
  final String? overview;
  final String? poster;
  final String? background;
  final List<MetaPreview> parts; // in release order
  MovieCollection(this.id, this.name, this.overview, this.poster, this.background, this.parts);
}

/// The franchise a movie belongs to (TMDB key needed), or null.
Future<MovieCollection?> movieCollectionFor(AppState app, MetaDetail meta) async {
  if (app.tmdbKey.isEmpty || meta.type != 'movie') return null;
  final tmdb = Tmdb(app.tmdbKey);
  final id = await tmdb.tmdbId(meta);
  if (id == null) return null;
  final movie = await tmdb.get('/movie/$id');
  final c = movie['belongs_to_collection'];
  if (c is! Map || c['id'] == null) return null;
  return collectionById(app, (c['id'] as num).toInt());
}

Future<MovieCollection?> collectionById(AppState app, int id) async {
  final tmdb = Tmdb(app.tmdbKey);
  final j = await tmdb.get('/collection/$id');
  final parts = ((j['parts'] as List?) ?? const []).cast<Map>().toList()
    ..removeWhere((p) => (p['release_date'] ?? '').toString().isEmpty)
    ..sort((a, b) => '${a['release_date']}'.compareTo('${b['release_date']}'));
  // Use IMDb ids where possible so your addons, badges and history match.
  final items = await Future.wait(parts.map((p) async {
    String movieId = 'tmdb:${p['id']}';
    try {
      final ext = await tmdb.get('/movie/${p['id']}/external_ids');
      final imdb = ext['imdb_id'];
      if (imdb is String && imdb.startsWith('tt')) movieId = imdb;
    } catch (_) {}
    return MetaPreview(movieId, 'movie', '${p['title'] ?? p['name']}', Tmdb.img(p['poster_path'] as String?),
        '${p['release_date']}'.split('-').first);
  }));
  return MovieCollection(
    id,
    '${j['name']}',
    j['overview'] as String?,
    Tmdb.img(j['poster_path'] as String?),
    Tmdb.img(j['backdrop_path'] as String?, 'w1280'),
    items,
  );
}

/// "More like this": your addons' similar-titles list (AIOMetadata has one),
/// then AniList recommendations for anime, then TMDB.
Future<List<MetaPreview>> similarTitles(AppState app, MetaDetail meta) async {
  for (final m in app.manifests) {
    for (final c in m.catalogs.where((c) =>
        c.type == (meta.type == 'movie' ? 'movie' : 'series') &&
        c.extra.any((e) => e.name == 'similar'))) {
      try {
        final r = await app.addons.catalog(m, c, more: {'similar': meta.id});
        final out = r.where((x) => x.id != meta.id).toList();
        if (out.isNotEmpty) return out;
      } catch (_) {}
    }
  }

  // Anime: AniList's own recommendations.
  final aniId = await AniList.mediaIdFor(meta.id, null);
  if (aniId != null) {
    try {
      final r = await AniList('').recommendations(aniId);
      if (r.isNotEmpty) return r;
    } catch (_) {}
  }

  if (app.tmdbKey.isNotEmpty) {
    try {
      final tmdb = Tmdb(app.tmdbKey);
      final id = await tmdb.tmdbId(meta);
      if (id != null) {
        final kind = meta.type == 'movie' ? 'movie' : 'tv';
        final j = await tmdb.get('/$kind/$id/recommendations');
        return [
          for (final r in ((j['results'] as List?) ?? const []).cast<Map>())
            MetaPreview('tmdb:${r['id']}', meta.type == 'movie' ? 'movie' : 'series',
                '${r['title'] ?? r['name']}', Tmdb.img(r['poster_path'] as String?),
                '${r['release_date'] ?? r['first_air_date'] ?? ''}'.split('-').first),
        ];
      }
    } catch (_) {}
  }
  return [];
}

class Person {
  final String name;
  final String? photo;
  final String? bio;
  final String? born;
  final String? birthPlace;
  final List<MetaPreview> credits;
  final List<String> creditDates; // parallel to credits, for sorting
  Person(this.name, this.photo, this.bio, this.born, this.birthPlace, this.credits, this.creditDates);
}

// Cached per actor, so opening someone twice (or after hovering) is instant.
final Map<String, Future<Person?>> _addonPeople = {};
final Map<String, Future<Person?>> _tmdbPeople = {};

/// Starts loading an actor in the background (e.g. when you hover them).
void prefetchPerson(AppState app, String personId) {
  addonPerson(app, personId);
  tmdbPerson(app, personId);
}

/// From your addons (AIOMetadata serves these). Can be slow: the addon builds
/// the whole filmography first.
Future<Person?> addonPerson(AppState app, String personId) =>
    _addonPeople.putIfAbsent(personId, () async {
      try {
        final raw = await app.addons.rawMeta(app.manifests, 'person', personId);
        if (raw == null) return null;
        final credits = <MetaPreview>[], dates = <String>[];
        for (final c in ((raw['credits'] as List?) ?? const []).whereType<Map<String, dynamic>>()) {
          if (c['id'] == null || c['type'] == null) continue;
          credits.add(MetaPreview.fromJson(c));
          dates.add('${c['released'] ?? c['releaseInfo'] ?? ''}');
        }
        return Person('${raw['name'] ?? ''}', raw['poster'] as String?, raw['description'] as String?,
            raw['birthday'] as String?, raw['birthPlace'] as String?, credits, dates);
      } catch (_) {
        _addonPeople.remove(personId); // allow a retry later
        return null;
      }
    });

/// From TMDB (fast), when you've added a TMDB key. Null otherwise.
Future<Person?> tmdbPerson(AppState app, String personId) {
  final tm = RegExp(r'^tmdb:(\d+)$').firstMatch(personId);
  if (tm == null || app.tmdbKey.isEmpty) return Future.value(null);
  return _tmdbPeople.putIfAbsent(personId, () async {
    try {
      final j = await Tmdb(app.tmdbKey)
          .get('/person/${tm.group(1)}', {'append_to_response': 'combined_credits'});
      final cast = ((j['combined_credits']?['cast'] as List?) ?? const []).cast<Map>().toList()
        ..sort((a, b) => ((b['vote_count'] ?? 0) as num).compareTo((a['vote_count'] ?? 0) as num));
      final seen = <String>{};
      final credits = <MetaPreview>[], dates = <String>[];
      for (final c in cast) {
        final movie = c['media_type'] == 'movie';
        final id = 'tmdb:${c['id']}';
        if (!seen.add('${c['media_type']}$id')) continue;
        final date = '${c['release_date'] ?? c['first_air_date'] ?? ''}';
        credits.add(MetaPreview(id, movie ? 'movie' : 'series', '${c['title'] ?? c['name']}',
            Tmdb.img(c['poster_path'] as String?), date.split('-').first));
        dates.add(date);
      }
      return Person('${j['name']}', Tmdb.img(j['profile_path'] as String?, 'w300'),
          j['biography'] as String?, j['birthday'] as String?, j['place_of_birth'] as String?,
          credits, dates);
    } catch (_) {
      _tmdbPeople.remove(personId);
      return null;
    }
  });
}
