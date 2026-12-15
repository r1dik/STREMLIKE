import 'kids.dart';

// Data types for the Stremio addon protocol.
// Spec: https://github.com/Stremio/stremio-addon-sdk/tree/master/docs/api

List<String> _strings(dynamic v) =>
    v is List ? v.whereType<String>().toList() : const <String>[];

int? _int(dynamic v) => v is int ? v : (v is num ? v.toInt() : int.tryParse('$v'));

class ResourceDecl {
  final String name;
  final List<String>? types;
  final List<String>? idPrefixes;
  ResourceDecl(this.name, this.types, this.idPrefixes);

  factory ResourceDecl.fromJson(dynamic j) {
    if (j is String) return ResourceDecl(j, null, null);
    final m = j as Map<String, dynamic>;
    return ResourceDecl(
      m['name'] as String? ?? '',
      m['types'] == null ? null : _strings(m['types']),
      m['idPrefixes'] == null ? null : _strings(m['idPrefixes']),
    );
  }
}

class CatalogExtra {
  final String name;
  final bool isRequired;
  CatalogExtra(this.name, this.isRequired);
}

class CatalogDecl {
  final String type;
  final String id;
  final String name;
  final List<CatalogExtra> extra;
  CatalogDecl(this.type, this.id, this.name, this.extra);

  bool supportsExtra(String n) => extra.any((e) => e.name == n);
  bool get hasRequiredExtra => extra.any((e) => e.isRequired);

  factory CatalogDecl.fromJson(Map<String, dynamic> m) {
    final extras = <CatalogExtra>[];
    if (m['extra'] is List) {
      for (final e in m['extra'] as List) {
        if (e is Map) {
          extras.add(CatalogExtra('${e['name']}', e['isRequired'] == true));
        }
      }
    }
    // Older manifests: extraSupported / extraRequired string lists
    final required = _strings(m['extraRequired']);
    for (final n in _strings(m['extraSupported'])) {
      if (!extras.any((e) => e.name == n)) {
        extras.add(CatalogExtra(n, required.contains(n)));
      }
    }
    return CatalogDecl(
      '${m['type']}',
      '${m['id']}',
      (m['name'] as String?) ?? '${m['id']}',
      extras,
    );
  }
}

class Manifest {
  final String transportUrl; // full https://.../manifest.json
  final String id;
  final String name;
  final List<String> types;
  final List<String>? idPrefixes;
  final List<ResourceDecl> resources;
  final List<CatalogDecl> catalogs;

  Manifest({
    required this.transportUrl,
    required this.id,
    required this.name,
    required this.types,
    required this.idPrefixes,
    required this.resources,
    required this.catalogs,
  });

  String get baseUrl => transportUrl.replaceFirst(RegExp(r'/manifest\.json$'), '');

  factory Manifest.fromJson(String url, Map<String, dynamic> m) => Manifest(
        transportUrl: url,
        id: '${m['id']}',
        name: (m['name'] as String?) ?? '${m['id']}',
        types: _strings(m['types']),
        idPrefixes: m['idPrefixes'] == null ? null : _strings(m['idPrefixes']),
        resources: (m['resources'] as List? ?? const [])
            .map(ResourceDecl.fromJson)
            .toList(),
        catalogs: (m['catalogs'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(CatalogDecl.fromJson)
            .toList(),
      );

  /// Whether this addon can answer `resource` for this type and id.
  bool supports(String resource, String type, String id) {
    for (final r in resources) {
      if (r.name != resource) continue;
      final types = r.types ?? this.types;
      final prefixes = r.idPrefixes ?? idPrefixes;
      if (types.isNotEmpty && !types.contains(type)) return false;
      if (prefixes == null || prefixes.isEmpty) return true;
      return prefixes.any(id.startsWith);
    }
    return false;
  }
}

class MetaPreview {
  final String id;
  final String type;
  final String name;
  final String? poster;
  final String? releaseInfo;
  final List<String> genres;
  final String? certification;
  MetaPreview(this.id, this.type, this.name, this.poster, this.releaseInfo,
      {this.genres = const [], this.certification});

  factory MetaPreview.fromJson(Map<String, dynamic> m) => MetaPreview(
        '${m['id']}',
        '${m['type']}',
        (m['name'] as String?) ?? '',
        m['poster'] as String?,
        m['releaseInfo']?.toString(),
        genres: _genres(m),
        certification: KidsFilter.certificationOf(m),
      );
}

List<String> _genres(Map<String, dynamic> m) {
  final g = m['genres'] ?? m['genre'];
  if (g is List) return [for (final x in g) '$x'];
  if (g is String && g.isNotEmpty) return g.split(',').map((e) => e.trim()).toList();
  return const [];
}

class Episode {
  final String id;
  final String title;
  final int? season;
  final int? episode;
  final String? released;
  final String? thumbnail;
  final String? overview;
  Episode(this.id, this.title, this.season, this.episode, this.released,
      this.thumbnail, this.overview);

  factory Episode.fromJson(Map<String, dynamic> m) => Episode(
        '${m['id']}',
        (m['title'] ?? m['name'] ?? '').toString(),
        _int(m['season']),
        _int(m['episode'] ?? m['number']),
        m['released']?.toString(),
        m['thumbnail'] as String?,
        (m['overview'] ?? m['description'])?.toString(),
      );

  DateTime? get releaseDate => released == null ? null : DateTime.tryParse(released!);

  /// For an episode with no (readable) air date: the earliest air date of
  /// the episodes after it, and whether the show gives any dates at all.
  /// Set by [MetaDetail] from the whole episode list.
  DateTime? _laterAirDate;
  bool _showHasDates = false;

  /// Whether the episode is out. A dated episode is out once its date has
  /// passed. An undated one is out when a later episode has already aired
  /// (a gap in the data) or the show gives no dates at all; undated
  /// episodes after the newest aired one, or after one that hasn't aired
  /// yet, are still to come.
  bool get isReleased => releasedAt(DateTime.now());

  bool releasedAt(DateTime now) {
    final d = releaseDate;
    if (d != null) return d.isBefore(now);
    if (!_showHasDates) return true;
    final later = _laterAirDate;
    return later != null && later.isBefore(now);
  }

  /// Fills in what [isReleased] needs to judge undated episodes.
  static void settleAirDates(List<Episode> videos) {
    final ordered = [...videos]..sort((a, b) {
        final s = (a.season ?? 0).compareTo(b.season ?? 0);
        return s != 0 ? s : (a.episode ?? 0).compareTo(b.episode ?? 0);
      });
    final hasDates = ordered.any((v) => v.releaseDate != null);
    DateTime? earliestLater;
    for (final v in ordered.reversed) {
      v._showHasDates = hasDates;
      v._laterAirDate = earliestLater;
      final d = v.releaseDate;
      if (d != null && (earliestLater == null || d.isBefore(earliestLater))) earliestLater = d;
    }
  }
}

class CastMember {
  final String name;
  final String? character;
  final String? photo;
  /// e.g. "tmdb:17419", for opening their page. Null when unknown.
  final String? personId;
  CastMember(this.name, this.character, this.photo, this.personId);
}

class MetaDetail {
  final String id;
  final String type;
  final String name;
  final String? poster;
  final String? background;
  final String? logo;
  final String? description;
  final String? releaseInfo;
  final String? imdbRating;
  final String? runtime;
  final List<String> genres;
  final List<Episode> videos;
  /// YouTube video ids of trailers.
  final List<String> trailers;
  final List<CastMember> cast;
  /// Other ids for this title, e.g. {'imdb': 'tt0133093', 'tmdb': '603'}.
  final Map<String, String> ids;

  MetaDetail({
    required this.id,
    required this.type,
    required this.name,
    this.poster,
    this.background,
    this.logo,
    this.description,
    this.releaseInfo,
    this.imdbRating,
    this.runtime,
    this.genres = const [],
    this.videos = const [],
    this.trailers = const [],
    this.cast = const [],
    this.ids = const {},
    this.certification,
  }) {
    Episode.settleAirDates(videos);
  }

  /// Age rating, when the addon gives one.
  final String? certification;

  factory MetaDetail.fromJson(Map<String, dynamic> m) {
    final videos = (m['videos'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(Episode.fromJson)
        .toList()
      ..sort((a, b) {
        final s = (a.season ?? 0).compareTo(b.season ?? 0);
        return s != 0 ? s : (a.episode ?? 0).compareTo(b.episode ?? 0);
      });
    // Trailers: Stremio's `trailerStreams` / `trailers`.
    final trailers = <String>[];
    for (final t in (m['trailerStreams'] as List? ?? const [])) {
      final yt = t is Map ? t['ytId'] : null;
      if (yt is String && yt.isNotEmpty && !trailers.contains(yt)) trailers.add(yt);
    }
    for (final t in (m['trailers'] as List? ?? const [])) {
      if (t is! Map || (t['type'] != null && t['type'] != 'Trailer')) continue;
      final yt = t['source'];
      if (yt is String && yt.isNotEmpty && !trailers.contains(yt)) trailers.add(yt);
    }

    // Cast: AIOMetadata's app_extras.cast, or the newer `people` list.
    final cast = <CastMember>[];
    final extras = m['app_extras'];
    if (extras is Map && extras['cast'] is List) {
      for (final c in extras['cast'] as List) {
        if (c is! Map || c['name'] == null) continue;
        final pid = c['tmdbId'] != null
            ? 'tmdb:${c['tmdbId']}'
            : c['tvdbId'] != null
                ? 'tvdb:${c['tvdbId']}'
                : c['id']?.toString();
        cast.add(CastMember('${c['name']}', c['character']?.toString(), c['photo'] as String?, pid));
      }
    }
    if (cast.isEmpty && m['people'] is List) {
      for (final c in m['people'] as List) {
        if (c is! Map || c['name'] == null || (c['role'] != null && c['role'] != 'actor')) continue;
        cast.add(CastMember('${c['name']}', c['character']?.toString(), c['photo'] as String?,
            c['id']?.toString()));
      }
    }

    final ids = <String, String>{};
    if (m['ids'] is Map) {
      (m['ids'] as Map).forEach((k, v) {
        if (v != null) ids['$k'] = '$v';
      });
    }
    final id = '${m['id']}';
    if (id.startsWith('tt')) ids.putIfAbsent('imdb', () => id.split(':').first);
    if (m['imdb_id'] is String) ids.putIfAbsent('imdb', () => m['imdb_id'] as String);
    final prefixed = RegExp(r'^(tmdb|tvdb|mal|anilist|kitsu):(\d+)').firstMatch(id);
    if (prefixed != null) ids.putIfAbsent(prefixed.group(1)!, () => prefixed.group(2)!);
    if (m['moviedb_id'] != null) ids.putIfAbsent('tmdb', () => '${m['moviedb_id']}');

    return MetaDetail(
      certification: KidsFilter.certificationOf(m),
      trailers: trailers,
      cast: cast,
      ids: ids,
      id: '${m['id']}',
      type: '${m['type']}',
      name: (m['name'] as String?) ?? '',
      poster: m['poster'] as String?,
      background: m['background'] as String?,
      logo: m['logo'] as String?,
      description: m['description']?.toString(),
      releaseInfo: m['releaseInfo']?.toString(),
      imdbRating: m['imdbRating']?.toString(),
      runtime: m['runtime']?.toString(),
      genres: _strings(m['genres'] ?? m['genre']),
      videos: videos,
    );
  }

  List<int> get seasons {
    final s = videos.map((v) => v.season ?? 0).toSet().toList()..sort();
    // Put specials (season 0) last
    if (s.length > 1 && s.first == 0) s.add(s.removeAt(0));
    return s;
  }

  /// The episode after (season, episode), skipping specials. Null when
  /// there's none, or when that next episode hasn't aired yet: never jump
  /// over an unaired episode to a later one.
  Episode? nextAfter(int season, int episode, {DateTime? now}) {
    for (final v in videos) {
      final s = v.season ?? 0, e = v.episode ?? 0;
      if (s <= 0) continue;
      if (s > season || (s == season && e > episode)) {
        return v.releasedAt(now ?? DateTime.now()) ? v : null;
      }
    }
    return null;
  }
}

class StreamItem {
  final String addonName;
  final String? name;
  final String? title;
  final String? description;
  final String? url;
  final String? infoHash;
  final String? externalUrl;
  final String? bingeGroup;
  final String? filename;
  final Map<String, String> requestHeaders;

  StreamItem({
    required this.addonName,
    this.name,
    this.title,
    this.description,
    this.url,
    this.infoHash,
    this.externalUrl,
    this.bingeGroup,
    this.filename,
    this.requestHeaders = const {},
  });

  bool get playable => url != null && url!.isNotEmpty;

  String get label => (name ?? addonName).trim();
  String get details => (description ?? title ?? '').trim();

  /// Back to a Stremio stream object (to share it, e.g. watch together).
  Map<String, dynamic> toJson() => {
        if (name != null) 'name': name,
        if (title != null) 'title': title,
        if (description != null) 'description': description,
        if (url != null) 'url': url,
        if (infoHash != null) 'infoHash': infoHash,
        if (externalUrl != null) 'externalUrl': externalUrl,
        'behaviorHints': {
          if (bingeGroup != null) 'bingeGroup': bingeGroup,
          if (filename != null) 'filename': filename,
          if (requestHeaders.isNotEmpty) 'proxyHeaders': {'request': requestHeaders},
        },
      };

  factory StreamItem.fromJson(String addonName, Map<String, dynamic> m) {
    final hints = (m['behaviorHints'] as Map?) ?? const {};
    final headers = <String, String>{};
    final proxy = hints['proxyHeaders'];
    if (proxy is Map && proxy['request'] is Map) {
      (proxy['request'] as Map).forEach((k, v) => headers['$k'] = '$v');
    }
    return StreamItem(
      addonName: addonName,
      name: m['name']?.toString(),
      title: m['title']?.toString(),
      description: m['description']?.toString(),
      url: m['url'] as String?,
      infoHash: m['infoHash'] as String?,
      externalUrl: m['externalUrl'] as String?,
      bingeGroup: hints['bingeGroup'] as String?,
      filename: hints['filename'] as String?,
      requestHeaders: headers,
    );
  }
}

class SubtitleItem {
  final String id;
  final String url;
  final String lang;
  SubtitleItem(this.id, this.url, this.lang);
}

/// Splits a Stremio video id into (metaId, season, episode).
/// "tt123:1:2" -> (tt123, 1, 2); "kitsu:44:5" -> (kitsu:44, null, 5);
/// "tt123" -> (tt123, null, null).
({String metaId, int? season, int? episode}) parseVideoId(String videoId, String type) {
  final parts = videoId.split(':');
  if (type != 'movie' && parts.length >= 3) {
    final s = int.tryParse(parts[parts.length - 2]);
    final e = int.tryParse(parts.last);
    if (s != null && e != null) {
      // "kitsu:44:5" has only one number after a non-imdb prefix
      if (parts.length == 3 && !parts[0].startsWith('tt')) {
        return (metaId: '${parts[0]}:${parts[1]}', season: null, episode: e);
      }
      return (metaId: parts.sublist(0, parts.length - 2).join(':'), season: s, episode: e);
    }
  }
  return (metaId: videoId, season: null, episode: null);
}
