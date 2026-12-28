import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../downloads.dart';
import '../widgets/list_dialogs.dart';
import '../widgets/media_menu.dart';
import '../extras.dart';
import '../watch_sync.dart';
import '../models.dart';
import '../widgets/poster.dart';
import '../widgets/slow_zoom.dart';
import 'person_screen.dart';
import 'collection_screen.dart';
import 'watch_order_screen.dart';
import '../nav.dart';
import '../trailer.dart';
import '../device.dart';
import '../kids.dart';
import '../remote.dart';
import '../settings.dart';
import '../filler.dart';
import '../theme.dart';

class DetailsScreen extends StatefulWidget {
  final String type;
  final String id;

  /// The season to open on (otherwise the first with something to watch).
  final int? season;
  const DetailsScreen({super.key, required this.type, required this.id, this.season});

  @override
  State<DetailsScreen> createState() => _DetailsScreenState();
}

class _DetailsScreenState extends State<DetailsScreen> with RouteAware {
  final _bgTrailer = GlobalKey<BackgroundTrailerState>();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null) routeObserver.subscribe(this, route);
  }

  @override
  void dispose() {
    routeObserver.unsubscribe(this);
    super.dispose();
  }

  // Pause the background trailer while another page or popup covers this one.
  @override
  void didPushNext() => _bgTrailer.currentState?.pause();

  @override
  void didPopNext() => _bgTrailer.currentState?.resume();

  late final AppState app;
  late Future<MetaDetail?> _meta;
  String _tab = 'Episodes';
  Future<List<MetaPreview>>? _similar; // loaded the first time you open the tab
  Future<MovieCollection?>? _collection;
  Set<String> _watched = {};
  Map<String, Map<String, dynamic>> _progress = {};
  bool _inLibrary = false;
  /// The id it's in the library under (a title can be opened by another of
  /// its ids).
  String? _libraryId;
  late int? _season = widget.season;
  int _version = -1;

  /// An anime with other seasons, movies or OVAs to put in order.
  bool _hasOrder = false;

  @override
  void initState() {
    super.initState();
    app = context.read<AppState>();
    _meta = app.addons.meta(app.manifests, widget.type, widget.id);
    _loadLibrary();
    _checkOrder();
  }

  Future<void> _checkOrder() async {
    final t = app.tracker;
    if (t == null || !app.trackerFeatures.contains('watch-order')) return;
    try {
      final meta = await _meta;
      if (meta == null) return;
      final yes = await t.hasWatchOrder(meta.id, meta.type, imdb: meta.ids['imdb']);
      if (yes && mounted) setState(() => _hasOrder = true);
    } catch (_) {} // no button this time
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

  // ---------------- collection, similar, cast ----------------

  /// One quiet line for movies in a franchise; nothing otherwise.
  Widget _collectionLine(MetaDetail meta) {
    _collection ??= movieCollectionFor(app, meta).catchError((_) => null);
    return FutureBuilder<MovieCollection?>(
      future: _collection,
      builder: (context, snap) {
        final c = snap.data;
        if (c == null || c.parts.length < 2) return const SizedBox();
        final theme = Theme.of(context);
        final watched = context.select<AppState, Set<String>>((a) => a.watchedTitles);
        final done = c.parts.where((p) => watched.contains(p.id)).length;
        final index = c.parts.indexWhere((p) => p.id == meta.id || p.id == 'tmdb:${meta.ids['tmdb']}');
        return Padding(
          padding: const EdgeInsets.fromLTRB(24, 4, 24, 0),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.collections_bookmark_outlined, size: 18),
              label: Text(
                '${index >= 0 ? 'Part ${index + 1} of ${c.parts.length} · ' : ''}${c.name}'
                '  ·  $done of ${c.parts.length} watched  ›',
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.primary),
              ),
              onPressed: () => Navigator.of(context)
                  .push(MaterialPageRoute(builder: (_) => CollectionScreen(collection: c))),
            ),
          ),
        );
      },
    );
  }

  Widget _similarSliver(MetaDetail meta) {
    return FutureBuilder<List<MetaPreview>>(
      future: _similar,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const SliverToBoxAdapter(
              child: Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())));
        }
        final list = (snap.data ?? const <MetaPreview>[])
            .where((m) => !app.hiddenTitles.containsKey(m.id))
            .toList();
        if (list.isEmpty) {
          return SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Text(app.tmdbKey.isEmpty
                  ? 'No suggestions from your addons. Adding a TMDB key in Settings can fill these in.'
                  : 'No suggestions for this one.'),
            ),
          );
        }
        return SliverPadding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
          sliver: SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 160, childAspectRatio: 0.52),
            itemCount: list.length,
            itemBuilder: (context, i) {
              final item = list[i];
              return PosterCard(
                metaId: item.id,
                title: item.name,
                subtitle: item.releaseInfo,
                imageUrl: item.poster,
                onTap: () => openDetails(context, item.type, item.id),
                onMenu: (pos) => showMediaMenu(context, pos,
                    MediaRef(type: item.type, metaId: item.id, name: item.name, poster: item.poster)),
              );
            },
          ),
        );
      },
    );
  }

  Widget _castSliver(MetaDetail meta) {
    final theme = Theme.of(context);
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
      sliver: SliverGrid.builder(
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 130, childAspectRatio: 0.62),
        itemCount: meta.cast.length,
        itemBuilder: (context, i) {
          final c = meta.cast[i];
          return MouseRegion(
            // Start loading the actor as soon as you point at them.
            onEnter: c.personId == null ? null : (_) => prefetchPerson(app, c.personId!),
            child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: c.personId == null
                ? null
                : () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => PersonScreen(personId: c.personId!, preview: c))),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Column(children: [
                CircleAvatar(
                  radius: 46,
                  backgroundColor: theme.colorScheme.surfaceContainerHighest,
                  foregroundImage: c.photo == null ? null : NetworkImage(c.photo!),
                  child: Text(c.name.isEmpty ? '?' : c.name[0], style: theme.textTheme.headlineSmall),
                ),
                const SizedBox(height: 8),
                Text(c.name,
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                if (c.character != null && c.character!.isNotEmpty)
                  Text(c.character!,
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ]),
            ),
          ),
          );
        },
      ),
    );
  }

  /// The episode the big Play button should start: one you're partway
  /// through, else the first released episode you haven't watched.
  /// "Show S1E5" for the TV's now-playing screen.
  String _castTitle(MetaDetail meta, String videoId) {
    final v = meta.videos.where((e) => e.id == videoId).firstOrNull;
    return v == null ? meta.name : '${meta.name} ${episodeLabel(v.season, v.episode)}';
  }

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
      final lib = {for (final e in await t.library()) '${e['meta_id']}'};
      final id = lib.contains(widget.id) ? widget.id : (await _meta)?.id;
      if (mounted) {
        setState(() {
          _inLibrary = lib.contains(id);
          _libraryId = _inLibrary ? id : null;
        });
      }
    } catch (_) {}
  }

  Future<void> _toggleLibrary(MetaDetail meta) async {
    final t = app.tracker;
    if (t == null) return _needTracker();
    try {
      if (_inLibrary) {
        await t.removeFromLibrary(_libraryId ?? meta.id);
      } else {
        await t.addToLibrary(meta.id, meta.type, meta.name, meta.poster);
        _libraryId = meta.id;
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
          if (app.kidsMode &&
              !KidsFilter.allows(meta.genres, meta.certification, level: app.activeProfile?.kidsLevel ?? 'young')) {
            return const Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.child_care, size: 48),
                SizedBox(height: 12),
                Text('This isn\'t available on a kids profile.'),
              ]),
            );
          }
          return _content(meta);
        },
      ),
    );
  }

  Widget _content(MetaDetail meta) {
    final theme = Theme.of(context);
    final isSeries = meta.videos.isNotEmpty && meta.type != 'movie';
    // Fire TV sticks are too slow for YouTube's player behind the page: they
    // get the slowly zooming artwork, like titles without a trailer.
    final bgTrailer = app.bgTrailers && meta.trailers.isNotEmpty && !Device.isTv;
    // A taller header for the banner, so there's more to see.
    final banner = bgTrailer || (app.bgTrailers && meta.background != null);
    // Phones: smaller artwork and padding so everything fits.
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final headerH = banner ? (narrow ? 420.0 : 600.0) : (narrow ? 300.0 : 420.0);
    final tabs = [
      if (isSeries) 'Episodes',
      'More like this',
      if (meta.cast.isNotEmpty) 'Cast',
    ];
    final tab = tabs.contains(_tab) ? _tab : tabs.first;
    if (tab == 'More like this') _similar ??= similarTitles(app, meta);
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
    final upNext = isSeries ? _continueTarget(meta)?.$1.id : null;

    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Stack(
            children: [
              if (meta.background != null)
                SizedBox(
                  height: headerH,
                  width: double.infinity,
                  child: SlowZoom(
                    // Still while the trailer covers it.
                    moving: banner && _bgTrailer.currentState?.active != true,
                    child: Image.network(meta.background!,
                        width: double.infinity,
                        height: headerH,
                        fit: BoxFit.cover,
                        errorBuilder: (context, error, stack) => const SizedBox()),
                  ),
                ),
              if (bgTrailer)
                SizedBox(
                  height: headerH,
                  width: double.infinity,
                  child: BackgroundTrailer(
                      key: _bgTrailer,
                      ytId: meta.trailers.first,
                      onChanged: () {
                        if (mounted) setState(() {});
                      }),
                ),
              Container(
                height: headerH,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    // Lighter at the top so the banner shows through.
                    stops: banner ? const [0.0, 0.55, 1.0] : const [0.0, 0.0, 1.0],
                    colors: [
                      theme.scaffoldBackgroundColor.withValues(alpha: banner ? 0.0 : 0.2),
                      theme.scaffoldBackgroundColor.withValues(alpha: banner ? 0.35 : 0.2),
                      theme.scaffoldBackgroundColor,
                    ],
                  ),
                ),
              ),
              // Only while there's a trailer to hear.
              if (bgTrailer && _bgTrailer.currentState?.active == true)
                Positioned(
                  top: 72,
                  right: 24,
                  child: StatefulBuilder(
                    builder: (context, setLocal) => IconButton(
                      tooltip: 'Sound on/off',
                      style: IconButton.styleFrom(backgroundColor: Colors.black45),
                      icon: Icon(_bgTrailer.currentState?.muted == false
                          ? Icons.volume_up
                          : Icons.volume_off),
                      onPressed: () {
                        _bgTrailer.currentState?.toggleMute();
                        setLocal(() {});
                      },
                    ),
                  ),
                ),
              Padding(
                padding: EdgeInsets.fromLTRB(narrow ? 16 : 32,
                    banner ? (narrow ? 200 : 300) : (narrow ? 90 : 120), narrow ? 16 : 32, 0),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (meta.poster != null)
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Image.network(meta.poster!,
                            width: narrow ? 110 : 180,
                            errorBuilder: (context, error, stack) => const SizedBox()),
                      ),
                    SizedBox(width: narrow ? 16 : 28),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(meta.name.toUpperCase(),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: Sp.title(narrow ? 44 : 96)),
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
                            if (meta.trailers.isNotEmpty)
                              OutlinedButton.icon(
                                icon: const Icon(Icons.smart_display_outlined),
                                label: const Text('Trailer'),
                                onPressed: () => showTrailer(context, meta.trailers.first, meta.name),
                              ),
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
                            // Send it to the TV (or another PC) with the app open.
                            // Send it to a TV: one with the app open, or cast to a
                            // Chromecast / smart TV.
                            if (!Device.isTv)
                              if ((isSeries ? _continueTarget(meta)?.$1.id : meta.id) case final vid?)
                                OutlinedButton.icon(
                                  icon: const Icon(Icons.cast),
                                  label: const Text('Play on TV'),
                                  onPressed: () => playOnAnotherDevice(context,
                                      type: meta.type,
                                      metaId: meta.id,
                                      videoId: vid,
                                      title: isSeries ? _castTitle(meta, vid) : meta.name,
                                      poster: meta.poster),
                                ),
                            OutlinedButton.icon(
                              icon: Icon(_inLibrary ? Icons.bookmark : Icons.bookmark_add_outlined),
                              label: Text(_inLibrary ? 'In library' : 'Add to library'),
                              onPressed: () => _toggleLibrary(meta),
                            ),
                            if (app.hasLists)
                              OutlinedButton.icon(
                                icon: const Icon(Icons.playlist_add),
                                label: const Text('Add to list'),
                                onPressed: () => showAddToList(context,
                                    id: meta.id,
                                    type: meta.type,
                                    name: meta.name,
                                    poster: meta.poster,
                                    genres: meta.genres),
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
                            if (_hasOrder)
                              OutlinedButton.icon(
                                icon: const Icon(Icons.format_list_numbered),
                                label: const Text('Watch order'),
                                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                                    builder: (_) => WatchOrderScreen(
                                        type: meta.type, id: meta.id, imdb: meta.ids['imdb'], name: meta.name))),
                              ),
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
        if (meta.type == 'movie') SliverToBoxAdapter(child: _collectionLine(meta)),
        if (tabs.length > 1)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
              child: Row(children: [
                for (final t in tabs)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: TextButton(
                      onPressed: () => setState(() => _tab = t),
                      style: TextButton.styleFrom(
                        foregroundColor: t == tab ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant,
                        textStyle: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: t == tab ? FontWeight.w700 : FontWeight.w400),
                        shape: const RoundedRectangleBorder(),
                        side: BorderSide.none,
                      ).copyWith(
                        // An underline under the open tab.
                        overlayColor: WidgetStateProperty.all(Colors.white10),
                      ),
                      child: Container(
                        padding: const EdgeInsets.only(bottom: 4),
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                              color: t == tab ? theme.colorScheme.primary : Colors.transparent,
                              width: 2,
                            ),
                          ),
                        ),
                        child: Text(t),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
        if (tab == 'Episodes')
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
        if (tab == 'Episodes')
          SliverList.builder(
            itemCount: episodes.length,
            itemBuilder: (context, i) => _episodeTile(meta, episodes[i], upNext: episodes[i].id == upNext),
          ),
        if (tab == 'More like this') _similarSliver(meta),
        if (tab == 'Cast') _castSliver(meta),
        const SliverToBoxAdapter(child: SizedBox(height: 40)),
      ],
    );
  }

  Widget _episodeTile(MetaDetail meta, Episode v, {bool upNext = false}) {
    final theme = Theme.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final watched = _watched.contains(v.id);
    final released = v.isReleased;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: narrow ? 6 : 20, vertical: 2),
      child: Material(
      // The episode you're up to sits on a raised strip with an amber edge.
      color: upNext ? Sp.inkMid : Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: upNext ? const BorderSide(color: Sp.amber, width: 2) : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
      onTap: released
          ? () => openStreams(context, type: meta.type, metaId: meta.id, videoId: v.id)
          : null,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: narrow ? 6 : 8, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (v.episode != null)
              SizedBox(
                width: narrow ? 36 : 60,
                child: Text('${v.episode}',
                    style: Sp.title(narrow ? 30 : 44,
                        color: upNext ? Sp.amber : (watched || !released) ? Sp.line : Sp.muted)),
              ),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                width: narrow ? 128 : 200,
                height: narrow ? 72 : 112,
                child: Stack(fit: StackFit.expand, children: [
                  Container(color: theme.colorScheme.surfaceContainerHighest),
                  if (v.thumbnail != null)
                    Image.network(v.thumbnail!,
                        fit: BoxFit.cover,
                        cacheWidth: 400,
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
                  Text(v.title,
                      style: theme.textTheme.titleMedium?.copyWith(
                          color: released ? null : theme.disabledColor)),
                  FutureBuilder<FillerInfo?>(
                    future: Fillers.of(app, meta),
                    builder: (context, snap) {
                      final kind = snap.data?.kindOf(meta, v);
                      if (kind == null) return const SizedBox.shrink();
                      final filler = kind == 'filler';
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Tooltip(
                          message: filler
                              ? 'Filler: not from the manga, safe to skip (Anime Filler List)'
                              : 'Partly filler (Anime Filler List)',
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: filler ? Colors.deepOrange.shade700 : Colors.amber.shade800,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(filler ? 'FILLER' : 'MIXED FILLER',
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 10, fontWeight: FontWeight.w800, letterSpacing: 0.4)),
                          ),
                        ),
                      );
                    },
                  ),
                  if (_fraction(v.id) != null)
                    Text(_left(v.id),
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: theme.colorScheme.primary)),
                  if (!released)
                    Text(v.releaseDate != null ? 'Airs ${v.released!.split('T').first}' : 'Not aired yet',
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
      ),
      ),
    );
  }
}
