import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../home_rows.dart';
import '../models.dart';
import '../new_episodes.dart';
import '../anilist.dart' show extraHomeRow;
import '../nav.dart';
import '../filler.dart';
import '../widgets/debrid_settings.dart';
import '../settings.dart';
import '../theme.dart';
import '../trailer.dart' show showTrailer;
import '../wake.dart';
import '../widgets/media_menu.dart';
import '../widgets/poster.dart';
import 'browse_screen.dart' show BrowseItem, browsePoster, visibleBrowseItems;
import 'catalog_screen.dart';
import 'channels_screen.dart' show openChannels;
import 'customize_home_screen.dart';
import 'lists_screen.dart' show UserListRow;

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

/// A Next Up entry: the episode to watch next, or (for shows you've marked
/// Completed) just the show, tagged.
class _NextUpItem {
  final String metaId;
  final String type;
  final String name;
  final String? poster;
  final Episode? video;
  final String? tag; // 'New season' / 'Completed'
  _NextUpItem({required this.metaId, required this.type, required this.name, this.poster, this.video, this.tag});

  factory _NextUpItem.of(MetaDetail meta, Episode video, {String? tag}) => _NextUpItem(
      metaId: meta.id, type: meta.type, name: meta.name, poster: meta.poster, video: video, tag: tag);
}

class _HomeScreenState extends State<HomeScreen> {
  final Map<String, Future<List<MetaPreview>>> _catalogs = {};
  // Finished results, so a row scrolled back into view is drawn at its final
  // size right away instead of flashing a loading placeholder.
  final Map<String, List<MetaPreview>> _loaded = {};
  List<Map<String, dynamic>>? _continueData;
  List<_NextUpItem>? _nextUpData;
  List<Manifest>? _catalogsFor;
  Future<List<Map<String, dynamic>>>? _continue;
  Future<List<_NextUpItem>>? _nextUp;
  Future<List<NewEpisode>>? _newEps;
  List<NewEpisode>? _newData;
  Future<List<Map<String, dynamic>>>? _because;
  List<Map<String, dynamic>>? _becauseData;
  int _historyVersion = -1;
  String? _trackerKey;
  // Details (backdrop, summary) for the show in the big hero.
  String? _heroId;
  Future<MetaDetail?>? _heroMeta;

  /// Answers to an older question (another profile) are ignored.
  int _asked = 0;

  void _refreshHistory(AppState app) {
    final t = app.tracker;
    final ask = ++_asked;
    bool current() => mounted && ask == _asked;
    if (t == null) {
      _continue = null;
      _nextUp = null;
      _newEps = null;
      _because = null;
      return;
    }
    if (app.trackerFeatures.contains('because')) {
      _because = t.because().catchError((_) => <Map<String, dynamic>>[]).then((r) {
        if (current()) setState(() => _becauseData = r);
        return r;
      });
    }
    _newEps = findNewEpisodes(app).then((r) {
      if (current()) setState(() => _newData = r);
      return r;
    });
    final cw = t.continueWatching().then((r) {
      if (current()) setState(() => _continueData = r);
      return r;
    });
    _continue = cw;
    _nextUp = () async {
      final inProgress = (await cw.catchError((_) => <Map<String, dynamic>>[]))
          .map((e) => '${e['meta_id']}')
          .toSet();
      final got = await Future.wait([
        t.nextUp(limit: 40),
        t.library().catchError((_) => <Map<String, dynamic>>[]),
      ]);
      final items = got[0];
      final lib = {for (final e in got[1]) '${e['meta_id']}': e};
      final withHistory = items.map((i) => '${i['meta_id']}').toSet();
      String status(String id) => '${lib[id]?['status'] ?? ''}';
      String note(String id) => '${lib[id]?['note'] ?? ''}';

      // 1. Shows you're working through: the episode after your furthest one.
      //    It starts a new season? Tag it.
      final fromHistory = Future.wait(items
          .where((i) => !inProgress.contains('${i['meta_id']}') && status('${i['meta_id']}') != 'completed')
          .take(20)
          .map((i) async {
        try {
          final meta = await app.addons
              .meta(app.manifests, '${i['type'] ?? 'series'}', '${i['meta_id']}');
          final lastSeason = (i['last_season'] as num?)?.toInt() ?? 0;
          final next = meta == null
              ? null
              : await Fillers.nextAfter(app, meta, lastSeason, (i['last_episode'] as num?)?.toInt() ?? 0);
          if (meta == null || next == null) return null;
          return _NextUpItem.of(meta, next, tag: (next.season ?? 0) > lastSeason ? 'New season' : null);
        } catch (_) {
          return null;
        }
      }));
      // 2. Anime listed season by season: the next season your server added
      //    to your library ("New season of ...") starts at episode 1.
      final sequels = Future.wait(lib.entries
          .where((e) =>
              status(e.key) != 'completed' &&
              note(e.key).startsWith('New season') &&
              !withHistory.contains(e.key) &&
              !inProgress.contains(e.key))
          .map((e) async {
        try {
          final meta = await app.addons.meta(app.manifests, '${e.value['type'] ?? 'series'}', e.key);
          final first = meta?.nextAfter(0, 0);
          return meta == null || first == null ? null : _NextUpItem.of(meta, first, tag: 'New season');
        } catch (_) {
          return null;
        }
      }));
      final hist = (await fromHistory).whereType<_NextUpItem>().toList();
      final seq = (await sequels).whereType<_NextUpItem>().toList();
      final results = [
        ...seq,
        ...hist.where((i) => i.tag == 'New season'),
        ...hist.where((i) => i.tag != 'New season'),
      ];
      final list = results.whereType<_NextUpItem>().toList();
      if (current()) setState(() => _nextUpData = list);
      return list;
    }();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);

    if (!app.isConfigured) {
      return Center(
        child: Text('Add your addons in Settings to get started.',
            style: theme.textTheme.titleMedium),
      );
    }

    final trackerKey = '${app.trackerUrl}|${app.trackerToken}|${app.profileId}';
    if (_historyVersion != app.historyVersion || _trackerKey != trackerKey) {
      if (_trackerKey != trackerKey) {
        // Another profile: don't show the last one's rows while loading.
        _continueData = null;
        _nextUpData = null;
        _newData = null;
        _becauseData = null;
        _heroId = null;
      }
      _historyVersion = app.historyVersion;
      _trackerKey = trackerKey;
      _refreshHistory(app);
    }
    if (!identical(_catalogsFor, app.manifests)) {
      _catalogsFor = app.manifests;
      _catalogs.clear();
      _loaded.clear();
    }

    final rows = <Widget>[];
    for (final def in homeRows(app, includeHidden: false)) {
      switch (def.key) {
        case kRowContinue:
          if (_continue != null && !(_continueData?.isEmpty ?? false)) rows.add(_continueRow());
        case kRowNextUp:
          if (_nextUp != null && !(_nextUpData?.isEmpty ?? false)) rows.add(_nextUpRow());
        case kRowNewEpisodes:
          if (_newEps != null && !(_newData?.isEmpty ?? false)) rows.add(_newRow(app));
        case kRowBecause:
          if (_because != null) rows.addAll(_becauseRows(app));
        default:
          final extra = extraHomeRow(context, def.key);
          if (def.list != null) {
            rows.add(UserListRow(key: ValueKey(def.key), list: def.list!));
          } else if (extra != null) {
            rows.add(extra);
          } else if (def.isCatalog) {
            final w = _catalogRow(app, def);
            if (w != null) rows.add(w);
          }
      }
    }

    return RefreshIndicator(
      onRefresh: () async {
        setState(() {
          _catalogs.clear();
          _loaded.clear();
          _refreshHistory(app);
        });
      },
      child: ListView(
        cacheExtent: 1500,
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          if (app.loading) const LinearProgressIndicator(),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
            child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              if (app.hasChannels)
                TextButton.icon(
                  onPressed: () => openChannels(context),
                  icon: const Icon(Icons.live_tv),
                  label: const Text('TV channels'),
                ),
              TextButton.icon(
                onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const CustomizeHomeScreen())),
                icon: const Icon(Icons.dashboard_customize_outlined),
                label: const Text('Customize'),
              ),
            ]),
          ),
          const DebridWarning(),
          if (homeRows(app, includeHidden: false).any((r) => r.key == kRowContinue)) _hero(app),
          ...rows,
        ],
      ),
    );
  }

  Widget? _catalogRow(AppState app, HomeRowDef def) {
    final m = def.addon!, c = def.catalog!, key = def.key;
    final done = _loaded[key];
    if (done != null && done.isEmpty) return null; // nothing to show
    final future = _catalogs.putIfAbsent(
        key,
        () => app.addons.catalog(m, c).then((r) {
              if (mounted) setState(() => _loaded[key] = r);
              return r;
            }));
    return FutureBuilder<List<MetaPreview>>(
      key: ValueKey(key),
      future: future,
      initialData: done,
      builder: (context, snap) {
        if (snap.hasData && snap.data!.isEmpty) return const SizedBox();
        return PosterRow(
          title: def.label,
          onSeeAll: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => CatalogScreen(addon: m, catalog: c, title: def.label))),
          loading: !snap.hasData && !snap.hasError,
          error: snap.hasError ? 'Couldn\'t load (${m.name})' : null,
          children: [
            for (final item in (snap.data ?? const <MetaPreview>[])
                .where((i) => !app.hiddenTitles.containsKey(i.id)))
              PosterCard(
                metaId: item.id,
                title: item.name,
                subtitle: item.releaseInfo,
                imageUrl: item.poster,
                onTap: () => openDetails(context, item.type, item.id),
                onMenu: (pos) => showMediaMenu(context, pos,
                    MediaRef(type: item.type, metaId: item.id, name: item.name, poster: item.poster, genres: item.genres)),
              ),
          ],
        );
      },
    );
  }

  Widget _newRow(AppState app) => FutureBuilder<List<NewEpisode>>(
        key: ValueKey('new|${context.read<AppState>().profileId}'),
        future: _newEps,
        initialData: _newData,
        builder: (context, snap) {
          if (snap.hasError || (snap.hasData && snap.data!.isEmpty)) return const SizedBox();
          // Episodes already in Next Up aren't repeated here, nor ones you cleared.
          final inNextUp = {for (final n in _nextUpData ?? const <_NextUpItem>[]) if (n.video != null) n.video!.id};
          final left = (snap.data ?? const <NewEpisode>[])
              .where((n) => !inNextUp.contains(n.episode.id) && !app.newEpisodeCleared(n.meta.id, n.released));
          // One card per show: the earliest new episode you haven't seen
          // (where to carry on), with how many more are waiting.
          final byShow = <String, List<NewEpisode>>{};
          for (final n in left) {
            byShow.putIfAbsent(n.meta.id, () => []).add(n);
          }
          final shows = byShow.values.toList()
            ..sort((a, b) => b.first.released.compareTo(a.first.released)); // newest release first
          if (snap.hasData && shows.isEmpty) return const SizedBox();
          return PosterRow(
            title: 'New Episodes',
            loading: !snap.hasData,
            trailing: snap.hasData
                ? TextButton.icon(
                    onPressed: () => app.clearNewEpisodes(),
                    icon: const Icon(Icons.clear_all),
                    label: const Text('Clear all'),
                  )
                : null,
            children: [
              for (final eps in shows)
                () {
                  final n = eps.last; // the list is newest first
                  final more = eps.length - 1;
                  final when = _ago(eps.first.released);
                  return PosterCard(
                    metaId: n.meta.id,
                    title: n.meta.name,
                    subtitle: more > 0
                        ? '${episodeLabel(n.episode.season, n.episode.episode)} · +$more more · $when'
                        : '${episodeLabel(n.episode.season, n.episode.episode)} · $when',
                    imageUrl: n.meta.poster,
                    onTap: () => openStreams(context,
                        type: n.meta.type, metaId: n.meta.id, videoId: n.episode.id),
                    onMenu: (pos) => showMediaMenu(
                        context,
                        pos,
                        MediaRef(
                          type: n.meta.type,
                          metaId: n.meta.id,
                          name: n.meta.name,
                          poster: n.meta.poster,
                          videoId: n.episode.id,
                          season: n.episode.season,
                          episode: n.episode.episode,
                          onClearNew: () => app.clearNewEpisodes(n.meta.id),
                        )),
                  );
                }(),
            ],
          );
        },
      );

  /// "Because you watched X" rows, one per title you watched recently.
  List<Widget> _becauseRows(AppState app) {
    final data = _becauseData;
    if (data == null) {
      return [const PosterRow(key: ValueKey('because'), title: 'Because you watched...', loading: true, children: [])];
    }
    return [
      for (final r in data)
        if (visibleBrowseItems(app, [
          for (final m in (r['items'] as List? ?? const [])) BrowseItem.fromJson(Map<String, dynamic>.from(m as Map))
        ]) case final items when items.isNotEmpty)
          PosterRow(
            key: ValueKey('because|${(r['source'] as Map?)?['id']}'),
            title: 'Because you watched ${(r['source'] as Map?)?['name'] ?? ''}',
            children: [for (final i in items) browsePoster(context, i)],
          ),
    ];
  }

  /// The show you were last watching, big, with Resume right there.
  Widget _hero(AppState app) {
    final d = _continueData;
    if (d == null || d.isEmpty) return const SizedBox();
    final p = d.first;
    final type = '${p['type']}', id = '${p['meta_id']}', vid = '${p['video_id']}';
    if (_heroId != id) {
      _heroId = id;
      _heroMeta = app.addons.meta(app.manifests, type, id).catchError((_) => null);
    }
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final season = (p['season'] as num?)?.toInt(), episode = (p['episode'] as num?)?.toInt();
    final left = (((p['duration'] as num?) ?? 0) - ((p['position'] as num?) ?? 0)) / 60;
    final line = [
      if (season != null) 'Season $season',
      if (episode != null) 'Episode $episode',
      if (left >= 1) '${left.round()} min left',
    ].join(', ');
    final name = '${p['title'] ?? id}';
    return FutureBuilder<MetaDetail?>(
      future: _heroMeta,
      builder: (context, snap) {
        final meta = snap.data;
        final h = narrow ? 340.0 : 460.0;
        return SizedBox(
          height: h,
          child: Stack(children: [
            // A soft violet glow in the corner, the room's lamp.
            Positioned(
              left: narrow ? -120 : 40,
              top: -200,
              child: Container(
                width: narrow ? 480 : 820,
                height: 560,
                decoration: BoxDecoration(
                  gradient: RadialGradient(colors: [
                    Sp.violet.withValues(alpha: 0.45),
                    Sp.violet.withValues(alpha: 0.0),
                  ]),
                ),
              ),
            ),
            if (meta?.background != null && !narrow)
              Positioned(
                right: 0,
                top: 0,
                bottom: 0,
                width: MediaQuery.sizeOf(context).width * 0.62,
                child: ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (r) => const LinearGradient(
                    colors: [Colors.transparent, Colors.black],
                    stops: [0.0, 0.55],
                  ).createShader(r),
                  child: ShaderMask(
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (r) => const LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.topCenter,
                      colors: [Colors.transparent, Colors.black],
                      stops: [0.0, 0.4],
                    ).createShader(r),
                    child: Image.network(meta!.background!,
                        fit: BoxFit.cover,
                        cacheWidth: 1280,
                        opacity: const AlwaysStoppedAnimation(0.7),
                        errorBuilder: (context, error, stack) => const SizedBox()),
                  ),
                ),
              ),
            Padding(
              padding: EdgeInsets.fromLTRB(narrow ? 20 : 40, narrow ? 24 : 40, narrow ? 20 : 40, 8),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1000),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (line.isNotEmpty)
                      Text(line, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Sp.muted)),
                    const SizedBox(height: 10),
                    Text(name.toUpperCase(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Sp.title(narrow ? 60 : 112)),
                    if (meta?.description != null && meta!.description!.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 600),
                        child: Text(meta.description!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyLarge),
                      ),
                    ],
                    const SizedBox(height: 20),
                    Wrap(spacing: 12, runSpacing: 10, children: [
                      FilledButton.icon(
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: const Text('Resume'),
                        onPressed: () => openStreams(context, type: type, metaId: id, videoId: vid),
                      ),
                      OutlinedButton(
                        onPressed: () => openDetails(context, type, id),
                        child: Text(type == 'movie' ? 'Details' : 'Episodes'),
                      ),
                      if (!narrow && meta != null && meta.trailers.isNotEmpty)
                        OutlinedButton(
                          onPressed: () => showTrailer(context, meta.trailers.first, meta.name),
                          child: const Text('Trailer'),
                        ),
                    ]),
                  ],
                ),
              ),
            ),
          ]),
        );
      },
    );
  }

  String _ago(DateTime d) {
    final days = DateTime.now().difference(d).inDays;
    return days <= 0 ? 'today' : days == 1 ? 'yesterday' : '$days days ago';
  }

  Widget _continueRow() => FutureBuilder<List<Map<String, dynamic>>>(
        key: ValueKey('continue|${context.read<AppState>().profileId}'),
        future: _continue,
        initialData: _continueData,
        builder: (context, snap) {
          if (snap.hasError) {
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: ServerDownCard(compact: true, onRetry: () => context.read<AppState>().bumpHistory()),
            );
          }
          if (snap.hasData && snap.data!.isEmpty) return const SizedBox();
          return PosterRow(
            title: 'Continue Watching',
            loading: !snap.hasData,
            children: [
              for (final p in snap.data ?? const <Map<String, dynamic>>[])
                PosterCard(
                  metaId: '${p['meta_id']}',
                  title: '${p['title'] ?? p['meta_id']}',
                  subtitle: episodeLabel(
                      (p['season'] as num?)?.toInt(), (p['episode'] as num?)?.toInt()),
                  imageUrl: p['poster'] as String?,
                  progress: ((p['percent'] as num?) ?? 0) / 100,
                  onTap: () => openStreams(context,
                      type: '${p['type']}',
                      metaId: '${p['meta_id']}',
                      videoId: '${p['video_id']}'),
                  onMenu: (pos) => showMediaMenu(
                      context,
                      pos,
                      MediaRef(
                        type: '${p['type']}',
                        metaId: '${p['meta_id']}',
                        name: '${p['title'] ?? p['meta_id']}',
                        poster: p['poster'] as String?,
                        videoId: '${p['video_id']}',
                        season: (p['season'] as num?)?.toInt(),
                        episode: (p['episode'] as num?)?.toInt(),
                        inContinueWatching: true,
                      )),
                ),
            ],
          );
        },
      );

  Widget _nextUpRow() => FutureBuilder<List<_NextUpItem>>(
        key: ValueKey('nextup|${context.read<AppState>().profileId}'),
        future: _nextUp,
        initialData: _nextUpData,
        builder: (context, snap) {
          if (snap.hasError || (snap.hasData && snap.data!.isEmpty)) {
            return const SizedBox();
          }
          return PosterRow(
            title: 'Next Up',
            loading: !snap.hasData,
            children: [
              for (final n in snap.data ?? const <_NextUpItem>[])
                PosterCard(
                  metaId: n.metaId,
                  title: n.name,
                  subtitle: n.video == null
                      ? 'Waiting for a new season'
                      : '${episodeLabel(n.video!.season, n.video!.episode)}  ${n.video!.title}',
                  imageUrl: n.poster,
                  tag: n.tag,
                  tagColor: n.tag == 'Completed' ? Sp.inkHighest : null,
                  onTap: () => n.video == null
                      ? openDetails(context, n.type, n.metaId)
                      : openStreams(context, type: n.type, metaId: n.metaId, videoId: n.video!.id),
                  onMenu: (pos) => showMediaMenu(
                      context,
                      pos,
                      MediaRef(
                        type: n.type,
                        metaId: n.metaId,
                        name: n.name,
                        poster: n.poster,
                        videoId: n.video?.id,
                        season: n.video?.season,
                        episode: n.video?.episode,
                      )),
                ),
            ],
          );
        },
      );
}
