import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';
import 'settings.dart';

/// One episode airing at a given time.
class Airing {
  final DateTime at; // local time
  final int? episode;
  final int? season;
  final String title;
  final String? episodeTitle;
  final String? image;
  final int popularity;
  // Ways to open it in the app:
  final int? anilistId;
  final int? malId;
  final String? metaId; // set for "My shows" items
  final String? type;
  final String? videoId;

  Airing({
    required this.at,
    required this.title,
    this.episode,
    this.season,
    this.episodeTitle,
    this.image,
    this.popularity = 0,
    this.anilistId,
    this.malId,
    this.metaId,
    this.type,
    this.videoId,
  });
}

/// Monday 00:00 (local) of the week containing [d].
DateTime weekStart(DateTime d) {
  return DateTime(d.year, d.month, d.day - (d.weekday - DateTime.monday));
}

/// Same time a week later, safe across daylight-saving changes.
DateTime weekEnd(DateTime start) => DateTime(start.year, start.month, start.day + 7);

/// Anime airing schedule from AniList (Japanese broadcast times; legal
/// simulcasts usually go up within an hour or so after).
class AniListSchedule {
  static final Map<int, Future<List<Airing>>> _cache = {};
  static const _query = r'''
query ($start: Int, $end: Int, $page: Int) {
  Page(page: $page, perPage: 50) {
    pageInfo { hasNextPage }
    airingSchedules(airingAt_greater: $start, airingAt_lesser: $end, sort: TIME) {
      airingAt
      episode
      media {
        id
        idMal
        isAdult
        popularity
        title { romaji english }
        coverImage { large }
      }
    }
  }
}''';

  static Future<List<Airing>> week(DateTime start, {bool refresh = false}) {
    final key = start.millisecondsSinceEpoch;
    if (refresh) _cache.remove(key);
    return _cache.putIfAbsent(key, () => _fetch(start).catchError((Object e) {
          _cache.remove(key); // let a later visit retry
          throw e;
        }));
  }

  static Future<List<Airing>> _fetch(DateTime start) async {
    final end = weekEnd(start);
    final out = <Airing>[];
    for (var page = 1; page <= 12; page++) {
      final res = await http
          .post(
            Uri.parse('https://graphql.anilist.co'),
            headers: {'Content-Type': 'application/json', 'Accept': 'application/json'},
            body: jsonEncode({
              'query': _query,
              'variables': {
                'start': start.millisecondsSinceEpoch ~/ 1000 - 1,
                'end': end.millisecondsSinceEpoch ~/ 1000,
                'page': page,
              },
            }),
          )
          .timeout(const Duration(seconds: 20));
      if (res.statusCode == 429) {
        throw Exception('AniList is rate limiting; try again in a minute.');
      }
      if (res.statusCode != 200) throw Exception('AniList returned ${res.statusCode}');
      final data = (jsonDecode(utf8.decode(res.bodyBytes)) as Map)['data']['Page'] as Map;
      for (final s in (data['airingSchedules'] as List).cast<Map<String, dynamic>>()) {
        final m = s['media'] as Map<String, dynamic>?;
        if (m == null || m['isAdult'] == true) continue;
        final t = m['title'] as Map? ?? const {};
        out.add(Airing(
          at: DateTime.fromMillisecondsSinceEpoch((s['airingAt'] as num).toInt() * 1000),
          episode: (s['episode'] as num?)?.toInt(),
          title: (t['english'] ?? t['romaji'] ?? 'Unknown').toString(),
          image: (m['coverImage'] as Map?)?['large'] as String?,
          popularity: (m['popularity'] as num?)?.toInt() ?? 0,
          anilistId: (m['id'] as num?)?.toInt(),
          malId: (m['idMal'] as num?)?.toInt(),
        ));
      }
      if ((data['pageInfo'] as Map)['hasNextPage'] != true) break;
    }
    return out;
  }
}

/// Upcoming episodes of shows you follow: series in your library plus series
/// you've been watching, using release dates from your metadata addon.
Future<List<Airing>> myShowsWeek(AppState app, DateTime start) async {
  final t = app.tracker;
  if (t == null) return [];
  final end = weekEnd(start);
  // The server works the week out in one request (with its cached details).
  if (app.trackerFeatures.contains('airing')) {
    try {
      final list = await t.episodesAiring(start, end);
      return [
        for (final e in list)
          if (DateTime.tryParse('${e['released']}')?.toLocal() case final r?)
            Airing(
              at: r,
              title: '${e['name'] ?? ''}',
              season: (e['season'] as num?)?.toInt(),
              episode: (e['episode'] as num?)?.toInt(),
              episodeTitle: '${e['title'] ?? ''}',
              image: e['poster'] as String?,
              metaId: '${e['meta_id']}',
              type: '${e['type'] ?? 'series'}',
              videoId: '${e['video_id']}',
            ),
      ];
    } catch (_) {
      // work it out here instead
    }
  }
  final ids = <String, String>{}; // metaId -> type
  final lists = await Future.wait([
    t.library().catchError((_) => <Map<String, dynamic>>[]),
    t.nextUp().catchError((_) => <Map<String, dynamic>>[]),
    t.continueWatching().catchError((_) => <Map<String, dynamic>>[]),
  ]);
  for (final list in lists) {
    for (final e in list) {
      final type = '${e['type'] ?? 'series'}';
      if (type != 'movie') ids['${e['meta_id']}'] = type;
    }
  }
  final metas = await Future.wait(ids.entries.map((e) =>
      app.addons.meta(app.manifests, e.value, e.key).catchError((_) => null)));
  final out = <Airing>[];
  for (final MetaDetail? meta in metas) {
    if (meta == null) continue;
    for (final v in meta.videos) {
      final r = v.released == null ? null : DateTime.tryParse(v.released!)?.toLocal();
      if (r == null || r.isBefore(start) || !r.isBefore(end)) continue;
      out.add(Airing(
        at: r,
        title: meta.name,
        season: v.season,
        episode: v.episode,
        episodeTitle: v.title,
        image: meta.poster,
        metaId: meta.id,
        type: meta.type,
        videoId: v.id,
      ));
    }
  }
  out.sort((a, b) => a.at.compareTo(b.at));
  return out;
}

/// An anime from one season (Winter/Spring/Summer/Fall of a year).
class SeasonAnime {
  final int anilistId;
  final int? malId;
  final String title;
  final String? altTitle;
  final String? image;
  final String? format; // TV, TV_SHORT, ONA, MOVIE...
  final int? episodes;
  final int? score; // 0-100
  final int popularity;
  final List<String> genres;
  final DateTime? firstAiring; // local time of the first episode
  SeasonAnime({
    required this.anilistId,
    required this.title,
    this.malId,
    this.altTitle,
    this.image,
    this.format,
    this.episodes,
    this.score,
    this.popularity = 0,
    this.genres = const [],
    this.firstAiring,
  });
}

/// Everything that aired in a season, from AniList (most popular first).
class AniListSeason {
  static const seasons = ['WINTER', 'SPRING', 'SUMMER', 'FALL'];

  /// The season a date falls in (AniList's: Winter = Jan-Mar...).
  static (String, int) of(DateTime d) => (seasons[(d.month - 1) ~/ 3], d.year);

  static final Map<String, Future<List<SeasonAnime>>> _cache = {};

  static const _query = r'''
query ($season: MediaSeason, $year: Int, $page: Int, $search: String) {
  Page(page: $page, perPage: 50) {
    pageInfo { hasNextPage }
    media(season: $season, seasonYear: $year, type: ANIME, search: $search, isAdult: false,
          sort: POPULARITY_DESC, format_in: [TV, TV_SHORT, ONA, OVA, MOVIE, SPECIAL]) {
      id idMal format episodes averageScore popularity genres
      title { english romaji }
      coverImage { large }
      startDate { year month day }
      airingSchedule(page: 1, perPage: 1) { nodes { airingAt } }
    }
  }
}''';

  static Future<List<SeasonAnime>> get(String season, int year, {String search = ''}) {
    final key = '$season|$year|${search.trim().toLowerCase()}';
    return _cache.putIfAbsent(key, () => _fetch(season, year, search.trim()).catchError((Object e) {
          _cache.remove(key);
          throw e;
        }));
  }

  static Future<List<SeasonAnime>> _fetch(String season, int year, String search) async {
    final out = <SeasonAnime>[];
    for (var page = 1; page <= 6; page++) {
      final res = await http
          .post(
            Uri.parse('https://graphql.anilist.co'),
            headers: {'Content-Type': 'application/json', 'Accept': 'application/json'},
            body: jsonEncode({
              'query': _query,
              'variables': {
                'season': season,
                'year': year,
                'page': page,
                if (search.isNotEmpty) 'search': search,
              },
            }),
          )
          .timeout(const Duration(seconds: 20));
      if (res.statusCode == 429) throw Exception('AniList is rate limiting; try again in a minute.');
      if (res.statusCode != 200) throw Exception('AniList returned ${res.statusCode}');
      final data = (jsonDecode(utf8.decode(res.bodyBytes)) as Map)['data']['Page'] as Map;
      for (final m in (data['media'] as List).cast<Map<String, dynamic>>()) {
        final t = m['title'] as Map? ?? const {};
        final english = t['english'] as String?;
        final romaji = t['romaji'] as String?;
        DateTime? first;
        final nodes = ((m['airingSchedule'] as Map?)?['nodes'] as List?) ?? const [];
        if (nodes.isNotEmpty && nodes.first is Map && (nodes.first as Map)['airingAt'] != null) {
          first = DateTime.fromMillisecondsSinceEpoch(((nodes.first as Map)['airingAt'] as num).toInt() * 1000);
        } else {
          final sd = m['startDate'] as Map? ?? const {};
          if (sd['year'] != null && sd['month'] != null && sd['day'] != null) {
            first = DateTime((sd['year'] as num).toInt(), (sd['month'] as num).toInt(), (sd['day'] as num).toInt());
          }
        }
        out.add(SeasonAnime(
          anilistId: (m['id'] as num).toInt(),
          malId: (m['idMal'] as num?)?.toInt(),
          title: english ?? romaji ?? 'Unknown',
          altTitle: english != null && romaji != null && romaji != english ? romaji : null,
          image: (m['coverImage'] as Map?)?['large'] as String?,
          format: m['format'] as String?,
          episodes: (m['episodes'] as num?)?.toInt(),
          score: (m['averageScore'] as num?)?.toInt(),
          popularity: (m['popularity'] as num?)?.toInt() ?? 0,
          genres: [for (final g in (m['genres'] as List? ?? const [])) '$g'],
          firstAiring: first,
        ));
      }
      if ((data['pageInfo'] as Map)['hasNextPage'] != true) break;
    }
    return out;
  }
}
