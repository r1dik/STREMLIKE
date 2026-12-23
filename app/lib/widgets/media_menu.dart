import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models.dart';
import '../nav.dart';
import '../settings.dart';
import '../tracker_client.dart';
import '../watch_sync.dart';
import 'list_dialogs.dart';

/// What a poster represents, for its right-click menu.
class MediaRef {
  final String type;
  final String metaId;
  final String name;
  final String? poster;
  /// Set for a specific episode (or a movie in Continue Watching).
  final String? videoId;
  final int? season;
  final int? episode;
  final bool inContinueWatching;
  /// Set on New Episodes cards: clears this show from that row.
  final VoidCallback? onClearNew;
  /// Set on a list's page: takes the title off that list.
  final VoidCallback? onRemoveFromList;
  /// When known, so a list can tell whether it suits a kids profile.
  final List<String> genres;

  const MediaRef({
    required this.type,
    required this.metaId,
    required this.name,
    this.poster,
    this.videoId,
    this.season,
    this.episode,
    this.inContinueWatching = false,
    this.onClearNew,
    this.onRemoveFromList,
    this.genres = const [],
  });

  bool get isMovie => type == 'movie';
  /// The single video "Mark watched" applies to, if there is one.
  String? get targetVideo => videoId ?? (isMovie ? metaId : null);
}

/// Shows the right-click menu for a poster at [position].
Future<void> showMediaMenu(BuildContext context, Offset position, MediaRef ref) async {
  final app = context.read<AppState>();
  final tracker = app.tracker;
  final messenger = ScaffoldMessenger.of(context);

  // What the menu says (in library? watched?) comes from what we already
  // know, so it opens straight away; your server is asked in the background
  // and the labels update when it answers.
  // Each profile (and server) has its own library.
  final who = '${app.trackerUrl}|${app.profileId}';
  if (_cacheFor != who) {
    _cacheFor = who;
    _library = null;
    _watchedOf.clear();
  }
  final st = ValueNotifier<_MenuState>(_MenuState.cached(ref));
  final fresh = tracker == null ? Future<void>.value() : _refresh(tracker, ref, st);
  // Nothing known about this title yet: give the server a moment.
  if (st.value.unknown && tracker != null) {
    await Future.any([fresh, Future<void>.delayed(const Duration(milliseconds: 150))]);
  }
  if (!context.mounted) return;
  final inLibraryAtOpen = st.value.inLibrary == true;
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
  PopupMenuItem<String> item(String value, IconData icon, String label) => PopupMenuItem(
        value: value,
        child: Row(children: [Icon(icon, size: 20), const SizedBox(width: 12), Text(label)]),
      );

  PopupMenuItem<String> live(String value, ValueNotifier<_MenuState> n, IconData Function(_MenuState) icon,
          String Function(_MenuState) label) =>
      PopupMenuItem(
        value: value,
        child: ValueListenableBuilder<_MenuState>(
          valueListenable: n,
          builder: (_, m, __) =>
              Row(children: [Icon(icon(m), size: 20), const SizedBox(width: 12), Text(label(m))]),
        ),
      );

  final choice = await showMenu<String>(
    context: context,
    position: RelativeRect.fromRect(
        Rect.fromPoints(position, position), Offset.zero & overlay.size),
    items: [
      item('details', Icons.info_outline, 'View details'),
      if (ref.videoId != null)
        item('play', Icons.play_arrow, ref.inContinueWatching ? 'Resume' : 'Play'),
      if (tracker != null) ...[
        const PopupMenuDivider(),
        live('library', st, (m) => m.inLibrary == true ? Icons.bookmark_remove : Icons.bookmark_add_outlined,
            (m) => m.inLibrary == true ? 'Remove from library' : 'Add to library'),
        if (app.hasLists) item('lists', Icons.playlist_add, 'Add to list…'),
        if (ref.onRemoveFromList != null) item('unlist', Icons.playlist_remove, 'Remove from this list'),
        if (inLibraryAtOpen && ref.type != 'movie')
          live('completed', st, (m) => m.completed ? Icons.replay : Icons.task_alt,
              (m) => m.completed ? 'Move back to watching' : 'Mark as completed'),
        if (ref.targetVideo != null)
          live('watched', st, (m) => m.watched == true ? Icons.remove_done : Icons.check_circle_outline,
              (m) => m.watched == true ? 'Mark as unwatched' : 'Mark as watched')
        else
          item('watchedAll', Icons.done_all, 'Mark all episodes watched'),
        if (ref.inContinueWatching)
          item('removeCW', Icons.close, 'Remove from Continue Watching'),
        if (ref.onClearNew != null)
          item('clearNew', Icons.clear_all, 'Clear from New Episodes'),
      ],
      if (!ref.inContinueWatching) ...[
        const PopupMenuDivider(),
        item('hide', Icons.visibility_off_outlined, 'Not interested'),
      ],
      if (ref.targetVideo != null) ...[
        const PopupMenuDivider(),
        item('download', Icons.download_outlined, 'Download'),
      ],
    ],
  );
  if (choice == null || !context.mounted) return;
  if (choice == 'clearNew') {
    ref.onClearNew?.call();
    return;
  }
  if (choice == 'unlist') {
    ref.onRemoveFromList?.call();
    return;
  }
  if (choice == 'lists') {
    await showAddToList(context,
        id: ref.metaId, type: ref.type, name: ref.name, poster: ref.poster, genres: ref.genres);
    return;
  }

  // Act on the real state (the server has usually answered by now).
  if (choice == 'library' || choice == 'completed' || choice == 'watched') {
    try {
      await fresh.timeout(const Duration(seconds: 3));
    } catch (_) {}
  }
  final inLibrary = st.value.inLibrary;
  final completed = st.value.completed;
  final watched = st.value.watched;
  if (!context.mounted) return;

  void toast(String msg) => messenger.showSnackBar(SnackBar(content: Text(msg)));

  try {
    switch (choice) {
      case 'details':
        await openDetails(context, ref.type, ref.metaId);
      case 'play':
        await openStreams(context, type: ref.type, metaId: ref.metaId, videoId: ref.videoId!);
      case 'library':
        if (inLibrary == true) {
          await tracker!.removeFromLibrary(ref.metaId);
          _library?.remove(ref.metaId);
          toast('Removed ${ref.name} from your library');
        } else {
          await tracker!.addToLibrary(ref.metaId, ref.type, ref.name, ref.poster);
          _library?[ref.metaId] = 'watching';
          toast('Added ${ref.name} to your library');
        }
        app.bumpHistory();
      case 'completed':
        await tracker!.setLibraryStatus(ref.metaId, completed ? 'watching' : 'completed');
        _library?[ref.metaId] = completed ? 'watching' : 'completed';
        toast(completed
            ? '${ref.name} is back in your library'
            : '${ref.name} moved to Completed. It comes back by itself when a new season airs.');
        app.bumpHistory();
      case 'watched':
        final v = ref.targetVideo!;
        if (watched == true) {
          await tracker!.markUnwatched(v);
          _watchedOf[ref.metaId]?.remove(v);
          toast('Marked as unwatched');
        } else {
          await tracker!.markWatched(
            videoId: v,
            type: ref.type,
            metaId: ref.metaId,
            season: ref.season,
            episode: ref.episode,
            title: ref.name,
            poster: ref.poster,
          );
          _watchedOf[ref.metaId]?.add(v);
          toast('Marked as watched');
          reportWatched(app,
                  metaId: ref.metaId, type: ref.type, season: ref.season, episode: ref.episode)
              .then((m) {
            if (m.isNotEmpty) toast(m.join('  ·  '));
          });
        }
        app.bumpHistory();
      case 'watchedAll':
        final n = await _markAllWatched(app, tracker!, ref);
        _watchedOf.remove(ref.metaId);
        toast(n == 0 ? 'Everything was already marked watched' : 'Marked $n episodes as watched');
        app.bumpHistory();
      case 'download':
        final meta = await app.addons.meta(app.manifests, ref.type, ref.metaId);
        if (meta == null) {
          toast('Couldn\'t load details for ${ref.name}');
          break;
        }
        final ep = ref.isMovie
            ? null
            : meta.videos.where((v) => v.id == ref.targetVideo).firstOrNull;
        toast(await app.download(meta, episode: ep));
      case 'hide':
        await app.setHidden(ref.metaId, ref.name, true);
        messenger.clearSnackBars(); // Undo shows now, not after other messages
        messenger.showSnackBar(SnackBar(
          content: Text('${ref.name} won\'t show in your rows anymore'),
          action: SnackBarAction(
              label: 'Undo', onPressed: () => app.setHidden(ref.metaId, ref.name, false)),
        ));
      case 'removeCW':
        await tracker!.clearProgress(ref.videoId!);
        toast('Removed from Continue Watching');
        app.bumpHistory();
    }
  } catch (e) {
    toast('Couldn\'t do that: $e');
  }
}

Future<int> _markAllWatched(AppState app, TrackerClient tracker, MediaRef ref) async {
  final meta = await app.addons.meta(app.manifests, ref.type, ref.metaId);
  if (meta == null) throw Exception('no episode list from your addons');
  final already = await tracker.watched(ref.metaId);
  final todo = meta.videos
      .where((v) => (v.season ?? 1) > 0 && v.isReleased && !already.contains(v.id))
      .toList();
  // A few at a time so long shows don't flood the server.
  for (var i = 0; i < todo.length; i += 8) {
    await Future.wait(todo.skip(i).take(8).map((Episode v) => tracker.markWatched(
          videoId: v.id,
          type: meta.type,
          metaId: meta.id,
          season: v.season,
          episode: v.episode,
          title: meta.name,
          poster: meta.poster,
        )));
  }
  return todo.length;
}


// ---------------------------------------------------------------- menu state

/// Your library (meta id -> status) and watched episodes per title, as last
/// seen. Kept so the menu can open instantly; refreshed each time it opens.
Map<String, String>? _library;
String? _cacheFor;
final Map<String, Set<String>> _watchedOf = {};

class _MenuState {
  final bool? inLibrary;
  final bool completed;
  final bool? watched;
  const _MenuState(this.inLibrary, this.completed, this.watched);

  bool get unknown => inLibrary == null;

  factory _MenuState.cached(MediaRef ref) {
    final lib = _library;
    final status = lib?[ref.metaId];
    final w = _watchedOf[ref.metaId];
    final target = ref.targetVideo;
    return _MenuState(
      lib == null ? null : status != null,
      status == 'completed',
      target == null || w == null ? null : w.contains(target),
    );
  }
}

Future<void> _refresh(TrackerClient tracker, MediaRef ref, ValueNotifier<_MenuState> st) async {
  try {
    final results = await Future.wait([
      tracker.library(),
      tracker.watched(ref.metaId),
    ]).timeout(const Duration(seconds: 6));
    _library = {
      for (final e in results[0] as List<Map<String, dynamic>>) '${e['meta_id']}': '${e['status'] ?? 'watching'}',
    };
    _watchedOf[ref.metaId] = Set<String>.from(results[1] as Set<String>);
    st.value = _MenuState.cached(ref);
  } catch (_) {}
}
