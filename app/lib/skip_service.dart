import 'dart:convert';

import 'package:http/http.dart' as http;

import 'tracker_client.dart';

class Segment {
  final double start; // seconds
  final double? end; // null = until the end of the video
  final String source;
  const Segment(this.start, this.end, this.source);

  /// A time saved for the whole season / show and used on an episode that
  /// has nothing better. Recaps and cold opens can move the intro, so it's
  /// only offered as a button, never skipped automatically.
  bool get guess => source == 'your season mark';

  bool contains(double t, double duration) =>
      t >= start && t < (end ?? duration) - 0.5;
}

class SkipTimes {
  Segment? intro;
  Segment? recap;
  Segment? outro;
  bool get isEmpty => intro == null && recap == null && outro == null;
}

/// Finds intro / recap / outro times from (in order):
///   1. times you marked yourself for this exact episode
///   2. SkipDB and IntroDB for IMDb ids (TV and movies), per episode
///   3. AniSkip for anime ids (mal:, kitsu:, anilist:), per episode
///   4. times you marked for the whole season or show (a fallback: the intro
///      often moves when an episode has a longer recap or cold open)
class SkipService {
  static final http.Client _http = http.Client();
  static const _timeout = Duration(seconds: 6);
  static final Map<String, int?> _malCache = {};

  Future<dynamic> _getJson(String url) async {
    final r = await _http.get(Uri.parse(url)).timeout(_timeout);
    if (r.statusCode != 200) return null;
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  static double? _sec(dynamic ms) => ms is num ? ms / 1000.0 : null;

  Future<SkipTimes> find({
    required String metaId,
    required String type,
    int? season,
    int? episode,
    required double duration,
    TrackerClient? tracker,
  }) async {
    final out = SkipTimes();

    void fill(String kind, Segment? s) {
      if (s == null) return;
      if (s.end != null && s.end! <= s.start) return;
      switch (kind) {
        case 'intro':
          out.intro ??= s;
        case 'recap':
          out.recap ??= s;
        case 'outro':
          out.outro ??= s;
      }
    }

    // Your own saved times: this episode's win; season-wide ones wait.
    Map<String, dynamic> mine = const {};
    final mineF = tracker == null
        ? Future.value(<String, dynamic>{})
        : tracker
            .skips(metaId, season, episode: episode)
            .catchError((_) => <String, dynamic>{});
    Segment? markOf(String kind) {
      final m = mine[kind];
      if (m is! Map || m['start'] is! num) return null;
      final exact = m['scope'] == 'episode' || type == 'movie';
      return Segment((m['start'] as num).toDouble(), (m['end'] as num?)?.toDouble(),
          exact ? 'you' : 'your season mark');
    }

    // Queried in parallel, applied in priority order (first value wins).
    final lookups = <Future<Map<String, Segment?>>>[];
    Future<Map<String, Segment?>> safe(Future<Map<String, Segment?>> f) =>
        f.catchError((_) => <String, Segment?>{});

    // 2. TV/movie databases keyed by IMDb id.
    if (metaId.startsWith('tt')) {
      final isMovie = type == 'movie' || season == null;
      lookups.add(safe(_skipDb(metaId, season, episode, duration, isMovie)));
      lookups.add(safe(_introDb(metaId, season, episode, isMovie)));
    }

    // 3. Anime.
    final anime = RegExp(r'^(mal|kitsu|anilist)[:_](\d+)').firstMatch(metaId);
    if (anime != null && episode != null) {
      lookups.add(safe(_aniSkip(anime.group(1)!, anime.group(2)!, episode, duration)));
    }

    mine = await mineF;
    for (final kind in ['intro', 'outro']) {
      final m = markOf(kind);
      if (m != null && !m.guess) fill(kind, m);
    }
    for (final r in await Future.wait(lookups)) {
      r.forEach(fill);
    }
    for (final kind in ['intro', 'outro']) {
      final m = markOf(kind);
      if (m != null && m.guess) fill(kind, m);
    }
    return out;
  }

  Future<Map<String, Segment?>> _skipDb(
      String imdb, int? season, int? episode, double duration, bool isMovie) async {
    final q = {
      'imdb_id': imdb,
      if (!isMovie && season != null) 'season': '$season',
      if (!isMovie && episode != null) 'episode': '$episode',
      if (duration > 0) 'duration': duration.toStringAsFixed(0),
    };
    final j = await _getJson(
        Uri.https('api.skipdb.tv', '/api/segments', q).toString());
    final segs = (j is Map ? j['segments'] : null) as Map?;
    if (segs == null) return {};
    Segment? seg(String k) {
      final s = segs[k];
      if (s is! Map || s['match'] == 'out-of-range') return null;
      final start = _sec(s['start_ms']);
      if (start == null) return null;
      return Segment(start, _sec(s['end_ms']), 'SkipDB');
    }

    return {'intro': seg('intro'), 'recap': seg('recap'), 'outro': seg('outro')};
  }

  Future<Map<String, Segment?>> _introDb(
      String imdb, int? season, int? episode, bool isMovie) async {
    final q = {
      'imdb_id': imdb,
      if (isMovie) 'is_movie': 'true',
      if (!isMovie && season != null) 'season': '$season',
      if (!isMovie && episode != null) 'episode': '$episode',
    };
    final j = await _getJson(Uri.https('api.introdb.app', '/segments', q).toString());
    if (j is! Map) return {};
    Segment? seg(String k) {
      final s = j[k];
      if (s is! Map) return null;
      final start = (s['start_sec'] as num?)?.toDouble() ?? _sec(s['start_ms']);
      final end = (s['end_sec'] as num?)?.toDouble() ?? _sec(s['end_ms']);
      if (start == null) return null;
      return Segment(start, end, 'IntroDB');
    }

    return {'intro': seg('intro'), 'recap': seg('recap'), 'outro': seg('outro')};
  }

  Future<int?> _malId(String source, String id) async {
    if (source == 'mal') return int.tryParse(id);
    final key = '$source:$id';
    if (_malCache.containsKey(key)) return _malCache[key];
    final j = await _getJson(Uri.https('arm.haglund.dev', '/api/v2/ids', {
      'source': source,
      'id': id,
      'include': 'myanimelist',
    }).toString());
    final mal = j is Map ? (j['myanimelist'] as num?)?.toInt() : null;
    _malCache[key] = mal;
    return mal;
  }

  Future<Map<String, Segment?>> _aniSkip(
      String source, String id, int episode, double duration) async {
    final mal = await _malId(source, id);
    if (mal == null) return {};
    final types = ['op', 'ed', 'mixed-op', 'mixed-ed', 'recap']
        .map((t) => 'types[]=$t')
        .join('&');
    final j = await _getJson('https://api.aniskip.com/v2/skip-times/$mal/$episode'
        '?$types&episodeLength=${duration.toStringAsFixed(0)}');
    if (j is! Map || j['found'] != true) return {};
    final out = <String, Segment?>{};
    for (final r in (j['results'] as List? ?? const [])) {
      if (r is! Map) continue;
      final iv = r['interval'];
      if (iv is! Map) continue;
      final start = (iv['startTime'] as num?)?.toDouble();
      final end = (iv['endTime'] as num?)?.toDouble();
      if (start == null) continue;
      final kind = switch (r['skipType']) {
        'op' || 'mixed-op' => 'intro',
        'ed' || 'mixed-ed' => 'outro',
        'recap' => 'recap',
        _ => null,
      };
      if (kind != null) out[kind] ??= Segment(start, end, 'AniSkip');
    }
    return out;
  }
}
