import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models.dart';
import '../nav.dart';
import '../settings.dart';
import '../widgets/media_menu.dart';
import '../widgets/poster.dart';
import '../widgets/random_pick.dart';
import 'catalog_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _NextUpItem {
  final MetaDetail meta;
  final Episode video;
  _NextUpItem(this.meta, this.video);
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
  int _historyVersion = -1;
  String? _trackerKey;

  void _refreshHistory(AppState app) {
    final t = app.tracker;
    if (t == null) {
      _continue = null;
      _nextUp = null;
      return;
    }
    final cw = t.continueWatching().then((r) {
      if (mounted) setState(() => _continueData = r);
      return r;
    });
    _continue = cw;
    _nextUp = () async {
      final inProgress = (await cw.catchError((_) => <Map<String, dynamic>>[]))
          .map((e) => e['meta_id'])
          .toSet();
      final items = await t.nextUp();
      final results = await Future.wait(items
          .where((i) => !inProgress.contains(i['meta_id']))
          .take(12)
          .map((i) async {
        try {
          final meta = await app.addons
              .meta(app.manifests, '${i['type'] ?? 'series'}', '${i['meta_id']}');
          final next = meta?.nextAfter(
              (i['last_season'] as num?)?.toInt() ?? 0, (i['last_episode'] as num?)?.toInt() ?? 0);
          return meta == null || next == null ? null : _NextUpItem(meta, next);
        } catch (_) {
          return null;
        }
      }));
      final list = results.whereType<_NextUpItem>().toList();
      if (mounted) setState(() => _nextUpData = list);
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

    final trackerKey = '${app.trackerUrl}|${app.trackerToken}';
    if (_historyVersion != app.historyVersion || _trackerKey != trackerKey) {
      _historyVersion = app.historyVersion;
      _trackerKey = trackerKey;
      _refreshHistory(app);
    }
    if (!identical(_catalogsFor, app.manifests)) {
      _catalogsFor = app.manifests;
      _catalogs.clear();
      _loaded.clear();
    }

    final rows = <Widget>[
      if (_continue != null && !(_continueData?.isEmpty ?? false)) _continueRow(),
      if (_nextUp != null && !(_nextUpData?.isEmpty ?? false)) _nextUpRow(),
    ];

    for (final m in app.manifests) {
      for (final c in m.catalogs.where((c) => !c.hasRequiredExtra)) {
        final key = '${m.transportUrl}|${c.type}|${c.id}';
        final done = _loaded[key];
        if (done != null && done.isEmpty) continue; // nothing to show
        final future = _catalogs.putIfAbsent(
            key,
            () => app.addons.catalog(m, c).then((r) {
                  if (mounted) setState(() => _loaded[key] = r);
                  return r;
                }));
        rows.add(FutureBuilder<List<MetaPreview>>(
          key: ValueKey(key),
          future: future,
          initialData: done,
          builder: (context, snap) {
            if (snap.hasData && snap.data!.isEmpty) return const SizedBox();
            final rowTitle = '${c.name} · ${_typeLabel(c.type)}';
            return PosterRow(
              title: rowTitle,
              onSeeAll: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => CatalogScreen(addon: m, catalog: c, title: rowTitle))),
              loading: !snap.hasData && !snap.hasError,
              error: snap.hasError ? 'Couldn\'t load (${m.name})' : null,
              children: [
                for (final item in snap.data ?? const <MetaPreview>[])
                  PosterCard(
                    title: item.name,
                    subtitle: item.releaseInfo,
                    imageUrl: item.poster,
                    onTap: () => openDetails(context, item.type, item.id),
                    onMenu: (pos) => showMediaMenu(context, pos,
                        MediaRef(type: item.type, metaId: item.id, name: item.name, poster: item.poster)),
                  ),
              ],
            );
          },
        ));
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
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 16, 20, 0),
            child: Align(alignment: Alignment.centerRight, child: SurpriseButton()),
          ),
          ...rows,
        ],
      ),
    );
  }

  Widget _continueRow() => FutureBuilder<List<Map<String, dynamic>>>(
        key: const ValueKey('continue'),
        future: _continue,
        initialData: _continueData,
        builder: (context, snap) {
          if (snap.hasError) {
            return const PosterRow(
                title: 'Continue Watching', error: 'Tracker unreachable', children: []);
          }
          if (snap.hasData && snap.data!.isEmpty) return const SizedBox();
          return PosterRow(
            title: 'Continue Watching',
            loading: !snap.hasData,
            children: [
              for (final p in snap.data ?? const <Map<String, dynamic>>[])
                PosterCard(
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
        key: const ValueKey('nextup'),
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
                  title: n.meta.name,
                  subtitle: '${episodeLabel(n.video.season, n.video.episode)}  ${n.video.title}',
                  imageUrl: n.meta.poster,
                  onTap: () => openStreams(context,
                      type: n.meta.type, metaId: n.meta.id, videoId: n.video.id),
                  onMenu: (pos) => showMediaMenu(
                      context,
                      pos,
                      MediaRef(
                        type: n.meta.type,
                        metaId: n.meta.id,
                        name: n.meta.name,
                        poster: n.meta.poster,
                        videoId: n.video.id,
                        season: n.video.season,
                        episode: n.video.episode,
                      )),
                ),
            ],
          );
        },
      );
}

String _typeLabel(String type) => switch (type) {
      'movie' => 'Movies',
      'series' => 'Series',
      'anime' => 'Anime',
      _ => type,
    };
