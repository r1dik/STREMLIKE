import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models.dart';
import '../nav.dart';
import '../settings.dart';
import '../tracker_client.dart';
import '../watch_sync.dart';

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

  const MediaRef({
    required this.type,
    required this.metaId,
    required this.name,
    this.poster,
    this.videoId,
    this.season,
    this.episode,
    this.inContinueWatching = false,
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

  // Look up the current state so the menu says the right thing.
  bool? inLibrary;
  bool completed = false;
  bool? watched;
  if (tracker != null) {
    try {
      final results = await Future.wait([
        tracker.library(),
        tracker.watched(ref.metaId),
      ]).timeout(const Duration(seconds: 3));
      final mine = (results[0] as List<Map<String, dynamic>>).where((e) => e['meta_id'] == ref.metaId);
      inLibrary = mine.isNotEmpty;
      completed = mine.any((e) => e['status'] == 'completed');
      final target = ref.targetVideo;
      if (target != null) watched = (results[1] as Set<String>).contains(target);
    } catch (_) {}
  }
  if (!context.mounted) return;

  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
  PopupMenuItem<String> item(String value, IconData icon, String label) => PopupMenuItem(
        value: value,
        child: Row(children: [Icon(icon, size: 20), const SizedBox(width: 12), Text(label)]),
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
        item('library', inLibrary == true ? Icons.bookmark_remove : Icons.bookmark_add_outlined,
            inLibrary == true ? 'Remove from library' : 'Add to library'),
        if (inLibrary == true && ref.type != 'movie')
          item('completed', completed ? Icons.replay : Icons.task_alt,
              completed ? 'Move back to watching' : 'Mark as completed'),
        if (ref.targetVideo != null)
          item('watched', watched == true ? Icons.remove_done : Icons.check_circle_outline,
              watched == true ? 'Mark as unwatched' : 'Mark as watched')
        else
          item('watchedAll', Icons.done_all, 'Mark all episodes watched'),
        if (ref.inContinueWatching)
          item('removeCW', Icons.close, 'Remove from Continue Watching'),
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
          toast('Removed ${ref.name} from your library');
        } else {
          await tracker!.addToLibrary(ref.metaId, ref.type, ref.name, ref.poster);
          toast('Added ${ref.name} to your library');
        }
        app.bumpHistory();
      case 'completed':
        await tracker!.setLibraryStatus(ref.metaId, completed ? 'watching' : 'completed');
        toast(completed
            ? '${ref.name} is back in your library'
            : '${ref.name} moved to Completed. It comes back by itself when a new season airs.');
        app.bumpHistory();
      case 'watched':
        final v = ref.targetVideo!;
        if (watched == true) {
          await tracker!.markUnwatched(v);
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
