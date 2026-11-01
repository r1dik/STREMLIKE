import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models.dart';
import '../nav.dart';
import '../settings.dart';
import '../widgets/poster.dart';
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
    final cw = t.continueWatching();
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
      return results.whereType<_NextUpItem>().toList();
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
    }

    final rows = <Widget>[
      if (_continue != null) _continueRow(),
      if (_nextUp != null) _nextUpRow(),
    ];

    for (final m in app.manifests) {
      for (final c in m.catalogs.where((c) => !c.hasRequiredExtra)) {
        final key = '${m.transportUrl}|${c.type}|${c.id}';
        final future = _catalogs.putIfAbsent(key, () => app.addons.catalog(m, c));
        rows.add(FutureBuilder<List<MetaPreview>>(
          future: future,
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
          _refreshHistory(app);
        });
      },
      child: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          if (app.loading) const LinearProgressIndicator(),
          ...rows,
        ],
      ),
    );
  }

  Widget _continueRow() => FutureBuilder<List<Map<String, dynamic>>>(
        future: _continue,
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
                ),
            ],
          );
        },
      );

  Widget _nextUpRow() => FutureBuilder<List<_NextUpItem>>(
        future: _nextUp,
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
