import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import 'device.dart';
import 'home_rows.dart';
import 'models.dart';
import 'nav.dart';
import 'settings.dart';
import 'widgets/poster.dart';

/// Talks to AniList with your personal token.
class AniList {
  final String token;
  AniList(this.token);

  static const _pinRedirect = 'https://anilist.co/api/v2/oauth/pin';
  static String authorizeUrl(String clientId) =>
      'https://anilist.co/api/v2/oauth/authorize?client_id=${Uri.encodeComponent(clientId.trim())}&response_type=token';
  static String get pinRedirect => _pinRedirect;

  /// Accepts the token itself or the whole address bar after approving.
  static String extractToken(String pasted) {
    final t = pasted.trim();
    final m = RegExp(r'access_token=([^&\s]+)').firstMatch(t);
    return m != null ? Uri.decodeComponent(m.group(1)!) : t;
  }

  static Future<void> openInBrowser(String url) => Device.openUrl(url);

  Future<Map<String, dynamic>> _gql(String query, [Map<String, dynamic>? vars]) async {
    final res = await http
        .post(
          Uri.parse('https://graphql.anilist.co'),
          headers: {
            'Content-Type': 'application/json',
            'Accept': 'application/json',
            if (token.isNotEmpty) 'Authorization': 'Bearer $token',
          },
          body: jsonEncode({'query': query, 'variables': vars ?? {}}),
        )
        .timeout(const Duration(seconds: 20));
    final body = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    if (res.statusCode == 401 || res.statusCode == 400 && '${body['errors']}'.contains('token')) {
      throw Exception('AniList rejected the login. Connect again in Settings.');
    }
    if (res.statusCode == 429) throw Exception('AniList is busy; try again in a minute.');
    if (body['errors'] != null && body['data'] == null) {
      throw Exception('AniList: ${(body['errors'] as List).first['message']}');
    }
    return (body['data'] as Map).cast<String, dynamic>();
  }

  static final Map<String, Map<String, dynamic>> _viewerCache = {};

  Future<Map<String, dynamic>> viewer() async {
    final cached = _viewerCache[token];
    if (cached != null) return cached;
    final d = await _gql('query { Viewer { id name avatar { medium } } }');
    return _viewerCache[token] = (d['Viewer'] as Map).cast<String, dynamic>();
  }

  /// Your list entries with a status like CURRENT or PLANNING.
  Future<List<AniEntry>> list(String status) async {
    final me = await viewer();
    final d = await _gql(r'''
query ($user: Int, $status: MediaListStatus) {
  MediaListCollection(userId: $user, type: ANIME, status: $status, sort: UPDATED_TIME_DESC) {
    lists { entries { progress media {
      id idMal episodes
      title { english romaji }
      coverImage { large }
      nextAiringEpisode { episode }
    } } }
  }
}''', {'user': me['id'], 'status': status});
    final out = <AniEntry>[];
    for (final l in (d['MediaListCollection']?['lists'] as List? ?? const [])) {
      for (final e in (l['entries'] as List? ?? const [])) {
        final m = e['media'] as Map;
        final t = m['title'] as Map? ?? const {};
        out.add(AniEntry(
          anilistId: (m['id'] as num).toInt(),
          malId: (m['idMal'] as num?)?.toInt(),
          title: '${t['english'] ?? t['romaji'] ?? 'Unknown'}',
          cover: (m['coverImage'] as Map?)?['large'] as String?,
          progress: (e['progress'] as num?)?.toInt() ?? 0,
          episodes: (m['episodes'] as num?)?.toInt(),
          nextAiring: (m['nextAiringEpisode'] as Map?)?['episode'] as int?,
        ));
      }
    }
    return out;
  }

  Future<({int progress, int? episodes, String title})?> _entry(int mediaId) async {
    final d = await _gql(r'''
query ($id: Int) { Media(id: $id) { episodes title { english romaji }
  mediaListEntry { progress } } }''', {'id': mediaId});
    final m = d['Media'] as Map?;
    if (m == null) return null;
    final t = m['title'] as Map? ?? const {};
    return (
      progress: ((m['mediaListEntry'] as Map?)?['progress'] as num?)?.toInt() ?? 0,
      episodes: (m['episodes'] as num?)?.toInt(),
      title: '${t['english'] ?? t['romaji']}',
    );
  }

  /// Sets your progress to [episode] if that's further than where you are.
  /// Returns a message to show, or null when nothing changed.
  Future<String?> markEpisode(int mediaId, int episode) async {
    final e = await _entry(mediaId);
    if (e == null) return null;
    if (e.episodes != null && episode > e.episodes!) return null; // numbering doesn't fit
    if (episode <= e.progress) return null;
    final done = e.episodes != null && episode >= e.episodes!;
    await _gql(r'''
mutation ($id: Int, $p: Int, $s: MediaListStatus) {
  SaveMediaListEntry(mediaId: $id, progress: $p, status: $s) { id }
}''', {'id': mediaId, 'p': episode, 's': done ? 'COMPLETED' : 'CURRENT'});
    return done ? 'AniList: ${e.title} completed' : 'AniList: ${e.title} → episode $episode';
  }

  /// AniList's "recommended" shows for an anime, as posters that open via
  /// your addons (mal:/anilist: ids).
  Future<List<MetaPreview>> recommendations(int mediaId) async {
    final d = await _gql(r'''
query ($id: Int) { Media(id: $id) { recommendations(sort: RATING_DESC, perPage: 20) { nodes {
  mediaRecommendation { id idMal format title { english romaji } coverImage { large } seasonYear }
} } } }''', {'id': mediaId});
    final nodes = (d['Media']?['recommendations']?['nodes'] as List?) ?? const [];
    final out = <MetaPreview>[];
    for (final n in nodes) {
      final m = (n as Map)['mediaRecommendation'] as Map?;
      if (m == null) continue;
      final t = m['title'] as Map? ?? const {};
      final id = m['idMal'] != null ? 'mal:${m['idMal']}' : 'anilist:${m['id']}';
      out.add(MetaPreview(id, m['format'] == 'MOVIE' ? 'movie' : 'series',
          '${t['english'] ?? t['romaji']}', (m['coverImage'] as Map?)?['large'] as String?,
          m['seasonYear']?.toString()));
    }
    return out;
  }

  // ---------------- matching your addon's ids to AniList ----------------

  static final Map<String, int?> _idCache = {};

  /// AniList id for a show/season, or null if it can't be matched safely.
  static Future<int?> mediaIdFor(String metaId, int? season) async {
    final key = '$metaId|$season';
    if (_idCache.containsKey(key)) return _idCache[key];
    int? id;
    try {
      final m = RegExp(r'^(mal|kitsu|anilist|anidb)[:_](\d+)').firstMatch(metaId);
      if (m != null) {
        final source = m.group(1)!, rawId = m.group(2)!;
        if (source == 'anilist') {
          id = int.parse(rawId);
        } else {
          final j = await _armGet('/api/v2/ids', {
            'source': source == 'mal' ? 'myanimelist' : source,
            'id': rawId,
            'include': 'anilist',
          });
          id = (j is Map ? j['anilist'] as num? : null)?.toInt();
        }
      } else if (metaId.startsWith('tt')) {
        // IMDb lists a whole show; AniList splits seasons. Only match when
        // exactly one AniList entry lines up with this season.
        final j = await _armGet('/api/v2/imdb', {
          'id': metaId,
          'include': 'anilist,themoviedb-season,thetvdb-season',
        });
        if (j is List) {
          final entries = j.whereType<Map>().where((e) => e['anilist'] != null).toList();
          List<Map> pick = entries.length == 1
              ? entries
              : entries.where((e) => e['themoviedb-season'] == season).toList();
          if (pick.length != 1) {
            pick = entries.where((e) => e['thetvdb-season'] == season).toList();
          }
          if (pick.length == 1) id = (pick.first['anilist'] as num).toInt();
        }
      }
    } catch (_) {
      return null; // don't cache network failures
    }
    return _idCache[key] = id;
  }

  static Future<dynamic> _armGet(String path, Map<String, String> q) async {
    final r = await http
        .get(Uri.https('arm.haglund.dev', path, q))
        .timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) return null;
    return jsonDecode(r.body);
  }
}

class AniEntry {
  final int anilistId;
  final int? malId;
  final String title;
  final String? cover;
  final int progress;
  final int? episodes;
  final int? nextAiring;
  AniEntry({
    required this.anilistId,
    this.malId,
    required this.title,
    this.cover,
    required this.progress,
    this.episodes,
    this.nextAiring,
  });
}

/// After you finish an episode: move AniList forward if it's anime.
Future<String?> syncWatchedToAniList(AppState app,
    {required String metaId, int? season, int? episode}) async {
  if (app.anilistToken.isEmpty || !app.anilistSync || episode == null) return null;
  try {
    final id = await AniList.mediaIdFor(metaId, season);
    if (id == null) return null;
    return await AniList(app.anilistToken).markEpisode(id, episode);
  } catch (_) {
    return null;
  }
}

/// Finds an anime from AniList in your addons and opens its page.
Future<void> openAnime(BuildContext context, AppState app,
    {int? malId, int? anilistId, required String title, List<String> otherIds = const []}) async {
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const Center(child: CircularProgressIndicator()),
  );
  String? type, id;
  // Ids to try, in order (e.g. the one in your library first), each once.
  final ids = {
    ...otherIds,
    if (malId != null) 'mal:$malId',
    if (anilistId != null) 'anilist:$anilistId',
  }.toList();
  outer:
  for (final i in ids) {
    for (final t in ['series', 'anime', 'movie']) {
      final meta = await app.addons.meta(app.manifests, t, i);
      if (meta != null) {
        type = meta.type;
        id = meta.id;
        break outer;
      }
    }
  }
  if (id == null) {
    // Fall back to searching your catalogs by name.
    search:
    for (final m in app.manifests) {
      for (final c in m.catalogs.where((c) => c.supportsExtra('search') && c.type != 'movie')) {
        try {
          final r = await app.addons.catalog(m, c, search: title);
          if (r.isNotEmpty) {
            type = r.first.type;
            id = r.first.id;
            break search;
          }
        } catch (_) {}
      }
    }
  }
  if (!context.mounted) return;
  Navigator.of(context).pop(); // loading
  if (id == null) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('Couldn\'t find "$title" in your addons')));
    return;
  }
  await openDetails(context, type!, id);
}

/// Home rows for your AniList "Watching" and "Plan to Watch" lists.
Widget? extraHomeRow(BuildContext context, String key) {
  if (key == kRowAniWatching) return const _AniListRow(status: 'CURRENT', title: 'AniList · Watching');
  if (key == kRowAniPlanning) {
    return const _AniListRow(status: 'PLANNING', title: 'AniList · Plan to Watch');
  }
  return null;
}

class _AniListRow extends StatefulWidget {
  final String status;
  final String title;
  const _AniListRow({required this.status, required this.title});

  @override
  State<_AniListRow> createState() => _AniListRowState();
}

class _AniListRowState extends State<_AniListRow> {
  static final Map<String, List<AniEntry>> _cache = {};
  Future<List<AniEntry>>? _future;
  String? _forKey;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final key = '${app.anilistToken}|${widget.status}|${app.historyVersion}';
    if (_forKey != key) {
      _forKey = key;
      _future = AniList(app.anilistToken).list(widget.status).then((r) {
        _cache[widget.status] = r;
        return r;
      });
    }
    return FutureBuilder<List<AniEntry>>(
      future: _future,
      initialData: _cache[widget.status],
      builder: (context, snap) {
        if (snap.hasData && snap.data!.isEmpty) return const SizedBox();
        return PosterRow(
          title: widget.title,
          loading: !snap.hasData && !snap.hasError,
          error: snap.hasError && !snap.hasData ? '${snap.error}'.replaceFirst('Exception: ', '') : null,
          children: [
            for (final e in snap.data ?? const <AniEntry>[])
              PosterCard(
                title: e.title,
                subtitle: widget.status == 'CURRENT'
                    ? 'Ep ${e.progress}${e.episodes != null ? ' / ${e.episodes}' : ''}'
                    : (e.episodes != null ? '${e.episodes} episodes' : null),
                imageUrl: e.cover,
                progress: widget.status == 'CURRENT' && (e.episodes ?? 0) > 0
                    ? e.progress / e.episodes!
                    : null,
                onTap: () =>
                    openAnime(context, app, malId: e.malId, anilistId: e.anilistId, title: e.title),
              ),
          ],
        );
      },
    );
  }
}
