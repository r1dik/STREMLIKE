import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../anilist.dart';
import '../downloads.dart';
import '../watch_sync.dart';
import '../models.dart';
import '../widgets/poster.dart';
import '../nav.dart';
import '../settings.dart';

class DetailsScreen extends StatefulWidget {
  final String type;
  final String id;
  const DetailsScreen({super.key, required this.type, required this.id});

  @override
  State<DetailsScreen> createState() => _DetailsScreenState();
}

class _DetailsScreenState extends State<DetailsScreen> {
  late final AppState app;
  late Future<MetaDetail?> _meta;
  Set<String> _watched = {};
  Map<String, Map<String, dynamic>> _progress = {};
  bool _inLibrary = false;
  int? _season;
  int _version = -1;

  @override
  void initState() {
    super.initState();
    app = context.read<AppState>();
    _meta = app.addons.meta(app.manifests, widget.type, widget.id);
    _loadLibrary();
  }

  Future<void> _loadWatched() async {
    final t = app.tracker;
    if (t == null) return;
    try {
      final results = await Future.wait([t.watched(widget.id), t.progressFor(widget.id)]);
      final progress = {
        for (final p in results[1] as List<Map<String, dynamic>>) '${p['video_id']}': p,
      };
      if (mounted) {
        setState(() {
          _watched = results[0] as Set<String>;
          _progress = progress;
        });
      }
    } catch (_) {}
  }

  /// The episode the big Play button should start: one you're partway
  /// through, else the first released episode you haven't watched.
  (Episode, String)? _continueTarget(MetaDetail meta) {
    final regular = meta.videos.where((v) => (v.season ?? 0) > 0 && v.isReleased).toList();
    if (regular.isEmpty) return null;
    // Most recently touched in-progress episode.
    final started = regular.where((v) => _fraction(v.id) != null).toList()
      ..sort((a, b) => '${_progress[b.id]?['updated_at']}'.compareTo('${_progress[a.id]?['updated_at']}'));
    if (started.isNotEmpty) {
      final v = started.first;
      return (v, 'Resume ${episodeLabel(v.season, v.episode)}  ·  ${_left(v.id)}');
    }
    final next = regular.where((v) => !_watched.contains(v.id)).firstOrNull;
    if (next == null) return null; // all watched
    final anyWatched = regular.any((v) => _watched.contains(v.id));
    return (next, '${anyWatched ? 'Continue' : 'Start watching'}  ${episodeLabel(next.season, next.episode)}');
  }

  /// 0..1 for a started-but-unfinished video, else null.
  double? _fraction(String videoId) {
    final p = _progress[videoId];
    if (p == null || _watched.contains(videoId)) return null;
    final pos = (p['position'] as num?)?.toDouble() ?? 0;
    final dur = (p['duration'] as num?)?.toDouble() ?? 0;
    return dur > 0 && pos > 0 ? (pos / dur).clamp(0.0, 1.0) : null;
  }

  String _left(String videoId) {
    final p = _progress[videoId]!;
    final left = ((p['duration'] as num) - (p['position'] as num)) / 60;
    return '${left.ceil()} min left';
  }

  Widget _bar(double f) => LinearProgressIndicator(
        value: f,
        minHeight: 5,
        backgroundColor: Colors.black54,
      );

  Future<void> _loadLibrary() async {
    final t = app.tracker;
    if (t == null) return;
    try {
      final lib = await t.library();
      if (mounted) {
        setState(() => _inLibrary = lib.any((e) => e['meta_id'] == widget.id));
      }
    } catch (_) {}
  }

  Future<void> _toggleLibrary(MetaDetail meta) async {
    final t = app.tracker;
    if (t == null) return _needTracker();
    try {
      if (_inLibrary) {
        await t.removeFromLibrary(meta.id);
      } else {
        await t.addToLibrary(meta.id, meta.type, meta.name, meta.poster);
      }
      setState(() => _inLibrary = !_inLibrary);
      app.bumpHistory();
    } catch (e) {
      _snack('Couldn\'t update library: $e');
    }
  }

  /// Download button that shows progress once started.
  Widget _downloadButton(MetaDetail meta, Episode? ep, {bool labelled = false}) {
    final dl = app.downloads;
    return ListenableBuilder(
      listenable: dl,
      builder: (context, _) {
        final item = dl.find(ep?.id ?? meta.id);
        final status = item?.status;
        if (status == DlStatus.downloading || status == DlStatus.queued || status == DlStatus.paused) {
          final p = item!.progress;
          return Tooltip(
            message: status == DlStatus.paused
                ? 'Download paused'
                : 'Downloading${p == null ? '' : ' ${(p * 100).round()}%'}',
            child: SizedBox(
              width: 40,
              height: 40,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: CircularProgressIndicator(strokeWidth: 3, value: p),
              ),
            ),
          );
        }
        final done = status == DlStatus.done;
        Future<void> start() async {
          final msg = await app.download(meta, episode: ep);
          _snack(msg);
        }

        if (labelled) {
          return OutlinedButton.icon(
            icon: Icon(done ? Icons.download_done : Icons.download),
            label: Text(done ? 'Downloaded' : 'Download'),
            onPressed: done ? null : start,
          );
        }
        return IconButton(
          tooltip: done ? 'Downloaded' : 'Download',
          icon: Icon(done ? Icons.download_done : Icons.download_outlined),
          onPressed: done ? null : start,
        );
      },
    );
  }

  /// Right-click on a season chip: mark the whole season (un)watched.
  Future<void> _seasonMenu(MetaDetail meta, int season, Offset pos) async {
    final t = app.tracker;
    if (t == null) return _needTracker();
    final eps = meta.videos.where((v) => (v.season ?? 0) == season && v.isReleased).toList();
    final unwatched = eps.where((v) => !_watched.contains(v.id)).toList();
    final watched = eps.where((v) => _watched.contains(v.id)).toList();
    final label = season == 0 ? 'specials' : 'season $season';
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(Rect.fromPoints(pos, pos), Offset.zero & overlay.size),
      items: [
        PopupMenuItem(
          value: 'watched',
          enabled: unwatched.isNotEmpty,
          child: Row(children: [
            const Icon(Icons.done_all, size: 20),
            const SizedBox(width: 12),
            Text('Mark $label watched'),
          ]),
        ),
        PopupMenuItem(
          value: 'unwatched',
          enabled: watched.isNotEmpty,
          child: Row(children: [
            const Icon(Icons.remove_done, size: 20),
            const SizedBox(width: 12),
            Text('Mark $label unwatched'),
          ]),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'download',
          enabled: eps.isNotEmpty,
          child: Row(children: [
            const Icon(Icons.download, size: 20),
            const SizedBox(width: 12),
            Text('Download $label'),
          ]),
        ),
      ],
    );
    if (choice == null) return;
    if (choice == 'download') {
      _snack('Adding ${eps.length} episodes to your downloads...');
      var added = 0;
      for (final v in eps) {
        if (app.downloads.find(v.id) != null) continue;
        final msg = await app.download(meta, episode: v);
        if (msg.startsWith('Downloading')) added++;
      }
      _snack(added == 0 ? 'Nothing new to download' : 'Downloading $added episodes (see Downloads)');
      return;
    }
    final todo = choice == 'watched' ? unwatched : watched;
    // Update the checkmarks right away, then save a few at a time.
    setState(() {
      for (final v in todo) {
        choice == 'watched' ? _watched.add(v.id) : _watched.remove(v.id);
      }
    });
    try {
      for (var i = 0; i < todo.length; i += 8) {
        await Future.wait(todo.skip(i).take(8).map((v) => choice == 'watched'
            ? t.markWatched(
                videoId: v.id,
                type: meta.type,
                metaId: meta.id,
                season: v.season,
                episode: v.episode,
                title: meta.name,
                poster: meta.poster,
              )
            : t.markUnwatched(v.id)));
      }
      _snack('${choice == 'watched' ? 'Marked' : 'Unmarked'} ${todo.length} episodes');
    } catch (e) {
      _snack('Couldn\'t update: $e');
    }
    app.bumpHistory();
  }

  Future<void> _toggleWatched(MetaDetail meta, String videoId, {int? season, int? episode}) async {
    final t = app.tracker;
    if (t == null) return _needTracker();
    final was = _watched.contains(videoId);
    setState(() => was ? _watched.remove(videoId) : _watched.add(videoId));
    try {
      if (was) {
        await t.markUnwatched(videoId);
      } else {
        await t.markWatched(
          videoId: videoId,
          type: meta.type,
          metaId: meta.id,
          season: season,
          episode: episode,
          title: meta.name,
          poster: meta.poster,
        );
        reportWatched(app, metaId: meta.id, type: meta.type, season: season, episode: episode)
            .then((m) {
          if (m.isNotEmpty) _snack(m.join('  ·  '));
        });
      }
      app.bumpHistory();
    } catch (e) {
      _snack('Couldn\'t update: $e');
      _loadWatched();
    }
  }

  void _needTracker() => _snack('Connect your tracker in Settings first.');

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final version = context.watch<AppState>().historyVersion;
    if (version != _version) {
      _version = version;
      _loadWatched();
    }
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(backgroundColor: Colors.transparent),
      body: FutureBuilder<MetaDetail?>(
        future: _meta,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          final meta = snap.data;
          if (meta == null) {
            return const Center(child: Text('None of your addons have details for this title.'));
          }
          return _content(meta);
        },
      ),
    );
  }

  Widget _content(MetaDetail meta) {
    final theme = Theme.of(context);
    final isSeries = meta.videos.isNotEmpty && meta.type != 'movie';
    final seasons = meta.seasons;
    if (isSeries && (_season == null || !seasons.contains(_season))) {
      _season = seasons.firstWhere(
        (s) => s > 0 && meta.videos.any((v) => (v.season ?? 0) == s && !_watched.contains(v.id)),
        orElse: () => seasons.firstWhere((s) => s > 0, orElse: () => seasons.first),
      );
    }
    final episodes = isSeries
        ? meta.videos.where((v) => (v.season ?? 0) == _season).toList()
        : <Episode>[];

    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Stack(
            children: [
              if (meta.background != null)
                SizedBox(
                  height: 420,
                  width: double.infinity,
                  child: Image.network(meta.background!,
                      fit: BoxFit.cover,
                      errorBuilder: (context, error, stack) => const SizedBox()),
                ),
              Container(
                height: 420,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      theme.scaffoldBackgroundColor.withValues(alpha: 0.2),
                      theme.scaffoldBackgroundColor,
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(32, 120, 32, 0),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (meta.poster != null)
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Image.network(meta.poster!,
                            width: 180,
                            errorBuilder: (context, error, stack) => const SizedBox()),
                      ),
                    const SizedBox(width: 28),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(meta.name, style: theme.textTheme.displaySmall),
                          const SizedBox(height: 8),
                          Text(
                            [
                              meta.releaseInfo,
                              meta.runtime,
                              if (meta.imdbRating != null) '★ ${meta.imdbRating}',
                              if (meta.genres.isNotEmpty) meta.genres.take(3).join(', '),
                            ].whereType<String>().where((s) => s.isNotEmpty).join('   ·   '),
                            style: theme.textTheme.bodyLarge,
                          ),
                          const SizedBox(height: 16),
                          Wrap(spacing: 12, runSpacing: 8, children: [
                            if (isSeries)
                              if (_continueTarget(meta) case (final v, final label)?)
                                FilledButton.icon(
                                  icon: const Icon(Icons.play_arrow),
                                  label: Text(label),
                                  onPressed: () => openStreams(context,
                                      type: meta.type, metaId: meta.id, videoId: v.id),
                                ),
                            if (!isSeries)
                              FilledButton.icon(
                                icon: const Icon(Icons.play_arrow),
                                label: Text(_fraction(meta.id) != null
                                    ? 'Resume  ·  ${_left(meta.id)}'
                                    : 'Watch'),
                                onPressed: () => openStreams(context,
                                    type: meta.type, metaId: meta.id, videoId: meta.id),
                              ),
                            OutlinedButton.icon(
                              icon: Icon(_inLibrary ? Icons.bookmark : Icons.bookmark_add_outlined),
                              label: Text(_inLibrary ? 'In library' : 'Add to library'),
                              onPressed: () => _toggleLibrary(meta),
                            ),
                            if (!isSeries)
                              OutlinedButton.icon(
                                icon: Icon(_watched.contains(meta.id)
                                    ? Icons.check_circle
                                    : Icons.check_circle_outline),
                                label: Text(_watched.contains(meta.id) ? 'Watched' : 'Mark watched'),
                                onPressed: () => _toggleWatched(meta, meta.id),
                              ),
                            if (!isSeries) _downloadButton(meta, null, labelled: true),
                          ]),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (meta.description != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(32, 20, 32, 8),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 900),
                child: Text(meta.description!, style: theme.textTheme.bodyLarge),
              ),
            ),
          ),
        if (isSeries)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(28, 16, 28, 8),
              child: Wrap(spacing: 8, runSpacing: 8, children: [
                for (final s in seasons)
                  GestureDetector(
                    onSecondaryTapUp: (d) => _seasonMenu(meta, s, d.globalPosition),
                    onLongPressStart: (d) => _seasonMenu(meta, s, d.globalPosition),
                    child: ChoiceChip(
                      label: Text(s == 0 ? 'Specials' : 'Season $s'),
                      selected: s == _season,
                      onSelected: (_) => setState(() => _season = s),
                    ),
                  ),
              ]),
            ),
          ),
        if (isSeries)
          SliverList.builder(
            itemCount: episodes.length,
            itemBuilder: (context, i) => _episodeTile(meta, episodes[i]),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 40)),
      ],
    );
  }

  Widget _episodeTile(MetaDetail meta, Episode v) {
    final theme = Theme.of(context);
    final watched = _watched.contains(v.id);
    final released = v.isReleased;
    return InkWell(
      onTap: released
          ? () => openStreams(context, type: meta.type, metaId: meta.id, videoId: v.id)
          : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                width: 200,
                height: 112,
                child: Stack(fit: StackFit.expand, children: [
                  Container(color: theme.colorScheme.surfaceContainerHighest),
                  if (v.thumbnail != null)
                    Image.network(v.thumbnail!,
                        fit: BoxFit.cover,
                        errorBuilder: (context, error, stack) => const SizedBox()),
                  if (watched)
                    Container(
                      color: Colors.black54,
                      child: const Icon(Icons.check, size: 40),
                    ),
                  if (_fraction(v.id) != null)
                    Positioned(left: 0, right: 0, bottom: 0, child: _bar(_fraction(v.id)!)),
                ]),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${v.episode ?? ''}. ${v.title}',
                      style: theme.textTheme.titleMedium?.copyWith(
                          color: released ? null : theme.disabledColor)),
                  if (_fraction(v.id) != null)
                    Text(_left(v.id),
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: theme.colorScheme.primary)),
                  if (!released && v.released != null)
                    Text('Airs ${v.released!.split('T').first}',
                        style: theme.textTheme.bodySmall),
                  if (v.overview != null)
                    Text(v.overview!,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                ],
              ),
            ),
            if (released) _downloadButton(meta, v),
            IconButton(
              tooltip: watched ? 'Mark unwatched' : 'Mark watched',
              icon: Icon(watched ? Icons.check_circle : Icons.check_circle_outline),
              onPressed: released
                  ? () => _toggleWatched(meta, v.id, season: v.season, episode: v.episode)
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}
