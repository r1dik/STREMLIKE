import 'package:flutter/material.dart';

import '../models.dart';
import '../tracker_client.dart';

/// The episode list that slides in from the right side of the player.
Future<void> showEpisodePanel(
  BuildContext context, {
  required MetaDetail meta,
  required String currentId,
  required TrackerClient? tracker,
  required void Function(Episode) onPick,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close episodes',
    barrierColor: Colors.black38,
    transitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (ctx, _, __) {
      final w = MediaQuery.sizeOf(ctx).width;
      return Align(
        alignment: Alignment.centerRight,
        child: SizedBox(
          width: w < 600 ? w * 0.92 : 460,
          height: double.infinity,
          child: Material(
            color: const Color(0xF0141418),
            child: SafeArea(
              left: false,
              child: _EpisodePanel(
                meta: meta,
                currentId: currentId,
                tracker: tracker,
                onPick: (e) {
                  Navigator.of(ctx).pop();
                  onPick(e);
                },
              ),
            ),
          ),
        ),
      );
    },
    transitionBuilder: (ctx, anim, _, child) => SlideTransition(
      position: Tween(begin: const Offset(1, 0), end: Offset.zero)
          .animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
      child: child,
    ),
  );
}

class _EpisodePanel extends StatefulWidget {
  final MetaDetail meta;
  final String currentId;
  final TrackerClient? tracker;
  final void Function(Episode) onPick;
  const _EpisodePanel({required this.meta, required this.currentId, required this.tracker, required this.onPick});

  @override
  State<_EpisodePanel> createState() => _EpisodePanelState();
}

class _EpisodePanelState extends State<_EpisodePanel> {
  late int _season;
  Set<String> _watched = {};
  Map<String, double> _progress = {}; // video id -> 0..1
  final _currentKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    final cur = widget.meta.videos.where((v) => v.id == widget.currentId).firstOrNull;
    final seasons = widget.meta.seasons;
    _season = cur?.season ?? (seasons.isNotEmpty ? seasons.first : 0);
    _load();
    _scrollToCurrent();
  }

  void _scrollToCurrent() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = _currentKey.currentContext;
      if (c != null) Scrollable.ensureVisible(c, alignment: 0.3, duration: const Duration(milliseconds: 200));
    });
  }

  Future<void> _load() async {
    final t = widget.tracker;
    if (t == null) return;
    try {
      final results = await Future.wait([t.watched(widget.meta.id), t.progressFor(widget.meta.id)]);
      final prog = <String, double>{};
      for (final p in results[1] as List<Map<String, dynamic>>) {
        final pos = (p['position'] as num?)?.toDouble() ?? 0;
        final dur = (p['duration'] as num?)?.toDouble() ?? 0;
        if (dur > 0) prog['${p['video_id']}'] = (pos / dur).clamp(0.0, 1.0);
      }
      if (mounted) {
        setState(() {
          _watched = results[0] as Set<String>;
          _progress = prog;
        });
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final seasons = widget.meta.seasons;
    final eps = widget.meta.videos.where((v) => (v.season ?? 0) == _season).toList()
      ..sort((a, b) => (a.episode ?? 0).compareTo(b.episode ?? 0));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 4, 4),
        child: Row(children: [
          Expanded(
            child: Text(widget.meta.name,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium),
          ),
          IconButton(
            tooltip: 'Close',
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ]),
      ),
      if (seasons.length > 1)
        SizedBox(
          height: 44,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            children: [
              for (final s in seasons)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(s == 0 ? 'Specials' : 'Season $s'),
                    selected: s == _season,
                    onSelected: (_) => setState(() => _season = s),
                  ),
                ),
            ],
          ),
        ),
      const SizedBox(height: 4),
      Expanded(
        child: ListView.builder(
          padding: const EdgeInsets.only(bottom: 16),
          itemCount: eps.length,
          itemBuilder: (_, i) => _tile(eps[i], theme),
        ),
      ),
    ]);
  }

  Widget _tile(Episode e, ThemeData theme) {
    final current = e.id == widget.currentId;
    final aired = e.isReleased;
    final watched = _watched.contains(e.id);
    final prog = _progress[e.id];
    final title = e.title.isEmpty ? 'Episode ${e.episode ?? ''}' : e.title;
    return InkWell(
      key: current ? _currentKey : null,
      autofocus: current,
      onTap: !aired || current ? null : () => widget.onPick(e),
      child: Container(
        color: current ? theme.colorScheme.primary.withValues(alpha: 0.18) : null,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Opacity(
          opacity: aired ? 1 : 0.45,
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                width: 128,
                height: 72,
                child: Stack(fit: StackFit.expand, children: [
                  if (e.thumbnail != null)
                    Image.network(e.thumbnail!, fit: BoxFit.cover, cacheWidth: 320,
                        errorBuilder: (_, __, ___) => Container(color: Colors.white10))
                  else
                    Container(color: Colors.white10),
                  if (current)
                    Container(
                      color: Colors.black45,
                      child: const Icon(Icons.play_arrow, color: Colors.white, size: 32),
                    )
                  else if (watched)
                    Container(color: Colors.black38, child: const Icon(Icons.check, color: Colors.white, size: 28)),
                  if (prog != null && !watched)
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: LinearProgressIndicator(
                        value: prog,
                        minHeight: 3,
                        backgroundColor: Colors.black54,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                ]),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${e.episode ?? ''}. $title',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: current ? FontWeight.bold : FontWeight.w500,
                        color: current ? theme.colorScheme.primary : null)),
                const SizedBox(height: 2),
                Text(
                  current
                      ? 'Playing now'
                      : !aired
                          ? (e.releaseDate != null ? 'Airs ${e.released!.split('T').first}' : 'Not aired yet')
                          : (e.overview ?? ''),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: Colors.white70),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
