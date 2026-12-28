import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../device.dart';
import '../kids.dart';
import '../models.dart';
import '../nav.dart';
import '../settings.dart';
import '../theme.dart';
import '../watch_order.dart';

/// Every season, movie and OVA of an anime's series in order, with where you
/// are in it. The server works the order out (tracker/app/watch_order.py).
class WatchOrderScreen extends StatefulWidget {
  final String type;
  final String id;
  final String? imdb;
  final String name;

  /// Stands in for the server in tests.
  final Future<Map<String, dynamic>?> Function()? load;
  const WatchOrderScreen({super.key, required this.type, required this.id, this.imdb, required this.name, this.load});

  @override
  State<WatchOrderScreen> createState() => _WatchOrderScreenState();
}

class _WatchOrderScreenState extends State<WatchOrderScreen> {
  WatchOrder? _order;
  String? _problem;
  bool _loading = false, _again = false;
  bool _byStory = false;
  int _version = -1;

  /// The entry being looked up in your addons.
  int? _opening;

  Future<void> _load() async {
    if (_loading) {
      _again = true; // something was watched meanwhile: look once more after
      return;
    }
    _loading = true;
    _again = false;
    final app = context.read<AppState>();
    try {
      final t = app.tracker;
      if (t == null && widget.load == null) throw Exception('Connect your tracker in Settings first');
      final m = await (widget.load?.call() ?? t!.watchOrder(widget.id, widget.type, imdb: widget.imdb));
      if (!mounted) return;
      setState(() {
        _problem = m == null ? "AniList doesn't list this one, so there's no order to show." : null;
        _order = m == null
            ? null
            : WatchOrder.fromJson(m,
                show: (e) => !app.kidsMode || KidsFilter.allows(e.genres, null, level: app.activeProfile?.kidsLevel ?? 'young'));
      });
    } catch (e) {
      if (mounted) {
        setState(() => _problem = e is TimeoutException
            ? 'AniList is taking too long to answer. Try again in a minute.'
            : '$e'.replaceFirst('Exception: ', ''));
      }
    } finally {
      _loading = false;
      if (_again && mounted) unawaited(_load());
    }
  }

  void _snack(String msg) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  /// Finds it in your addons. Never by name: a wrong match would mark the
  /// wrong thing watched.
  Future<MetaDetail?> _find(OrderEntry e) async {
    final app = context.read<AppState>();
    for (final id in e.ids) {
      for (final type in e.isMovie ? const ['movie', 'series', 'anime'] : const ['series', 'anime', 'movie']) {
        final meta = await app.addons.meta(app.manifests, type, id);
        if (meta != null) return meta;
      }
    }
    return null;
  }

  Future<void> _open(OrderEntry e, {bool play = false}) async {
    if (_opening != null) return;
    final app = context.read<AppState>();
    setState(() => _opening = e.key);
    MetaDetail? meta;
    Episode? next;
    try {
      meta = await _find(e);
      if (meta != null && meta.videos.isNotEmpty && meta.type != 'movie') {
        final t = app.tracker;
        next = e.nextEpisode(meta, await t?.watched(meta.id) ?? const {}, await t?.progressFor(meta.id) ?? const []);
      }
    } catch (_) {
      // Your watched episodes didn't load: its page still opens.
    } finally {
      if (mounted) setState(() => _opening = null);
    }
    if (!mounted) return;
    if (meta == null) return _snack('Couldn\'t find "${e.name}" in your addons');
    final isShow = meta.videos.isNotEmpty && meta.type != 'movie';
    if (play && (!isShow || next != null)) {
      await openStreams(context, type: meta.type, metaId: meta.id, videoId: next?.id ?? meta.id);
    } else {
      await openDetails(context, meta.type, meta.id, season: next?.season);
    }
  }

  @override
  Widget build(BuildContext context) {
    final version = context.select<AppState, int>((a) => a.historyVersion);
    if (version != _version) {
      _version = version;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    }
    final order = _order;
    return Scaffold(
      appBar: AppBar(title: Text(order == null || order.name.isEmpty ? 'Watch order' : 'Watch order: ${order.name}')),
      body: order != null
          ? _list(order)
          : Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  if (_problem == null) ...[
                    const CircularProgressIndicator(),
                    const SizedBox(height: 20),
                    Text('Putting ${widget.name} in order. The first time can take half a minute.',
                        textAlign: TextAlign.center),
                  ] else ...[
                    Text(_problem!, textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    FilledButton(
                      autofocus: Device.isTv,
                      onPressed: () {
                        setState(() => _problem = null);
                        _load();
                      },
                      child: const Text('Try again'),
                    ),
                  ],
                ]),
              ),
            ),
    );
  }

  Widget _list(WatchOrder order) {
    final theme = Theme.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final side = narrow ? 16.0 : 32.0;
    final byStory = _byStory && order.story != null;
    final list = byStory ? order.story! : order.release;
    final out = list.where((e) => e.isOut).toList();
    final done = out.where((e) => e.done).length;
    final next = WatchOrder.nextIn(list);
    return ListView(
      padding: const EdgeInsets.only(bottom: 40),
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(side, 8, side, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 16, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
              // First, so Down on a TV remote goes from here to the order buttons.
              if (next != null)
                FilledButton.icon(
                  autofocus: Device.isTv,
                  icon: const Icon(Icons.play_arrow),
                  label: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: narrow ? 200 : 460),
                    child: Text('${next.seen > 0 ? 'Continue' : done > 0 ? 'Next' : 'Start with'}: ${next.name}',
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                  onPressed: () => _open(next, play: true),
                ),
              Row(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(
                  width: narrow ? 120 : 220,
                  child: LinearProgressIndicator(
                    value: out.isEmpty ? 0 : done / out.length,
                    minHeight: 6,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
                const SizedBox(width: 12),
                Flexible(child: Text('$done of ${out.length} watched', style: theme.textTheme.titleSmall)),
              ]),
            ]),
            if (order.story != null) ...[
              const SizedBox(height: 14),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final story in const [false, true])
                  ChoiceChip(
                    label: Text(story ? 'Story order' : 'Release order'),
                    selected: story == byStory,
                    onSelected: (_) => setState(() => _byStory = story),
                  ),
              ]),
            ],
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: Text(
                [
                  order.about(byStory: byStory),
                  if (order.cut) 'This series is too big to show all of, so some titles are missing.',
                ].join(' '),
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
          ]),
        ),
        for (final (i, e) in list.indexed)
          _tile(e,
              number: i + 1,
              next: e.key == next?.key,
              here: e.key == order.start,
              byStory: byStory,
              // The remote needs somewhere to start.
              focus: Device.isTv && next == null && i == 0),
        for (final MapEntry(key: kind, value: entries) in order.sections.entries) ...[
          Padding(
            padding: EdgeInsets.fromLTRB(side, 24, side, 6),
            child: Text(WatchOrder.sectionTitles[kind] ?? 'More', style: theme.textTheme.titleLarge),
          ),
          for (final e in entries) _tile(e, here: e.key == order.start),
        ],
      ],
    );
  }

  Widget _tile(OrderEntry e, {int? number, bool next = false, bool here = false, bool byStory = false, bool focus = false}) {
    final theme = Theme.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final soft = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final progress = e.progress;
    final notes = [
      ...e.notes,
      if (byStory && e.storyNote != null) e.storyNote!,
      if (e.ownOrder) 'Has a watch order of its own',
    ];
    return Padding(
      key: ValueKey(e.key), // switching orders moves it, amber edge and all
      padding: EdgeInsets.symmetric(horizontal: narrow ? 6 : 20, vertical: 2),
      child: Material(
        // The one you're up to sits on a raised strip with an amber edge,
        // like the next episode on a title page.
        color: next ? Sp.inkMid : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: next ? const BorderSide(color: Sp.amber, width: 2) : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          autofocus: focus,
          onTap: () => _open(e),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: narrow ? 6 : 12, vertical: 8),
            child: Row(children: [
              if (number != null)
                SizedBox(
                  width: narrow ? 34 : 60,
                  child: Text('$number',
                      style: Sp.title(narrow ? 28 : 44, color: next ? Sp.amber : e.done || !e.isOut ? Sp.line : Sp.muted)),
                ),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  width: narrow ? 56 : 74,
                  height: narrow ? 84 : 111,
                  child: Stack(fit: StackFit.expand, children: [
                    Container(color: theme.colorScheme.surfaceContainerHighest),
                    if (e.poster != null)
                      Image.network(e.poster!,
                          fit: BoxFit.cover, cacheWidth: 220, errorBuilder: (context, error, stack) => const SizedBox()),
                    if (e.done) Container(color: Colors.black54, child: const Icon(Icons.check, size: 32)),
                    if (!e.done && e.seen > 0 && (e.total ?? 0) > 0)
                      Align(
                        alignment: Alignment.bottomCenter,
                        child: LinearProgressIndicator(value: e.seen / e.total!, minHeight: 4, backgroundColor: Colors.black54),
                      ),
                  ]),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(e.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(color: e.isOut ? null : theme.disabledColor)),
                  const SizedBox(height: 2),
                  Text([e.facts, if (here) "You're here"].join('  ·  '), style: soft),
                  for (final n in notes) Text(n, style: soft),
                  if (progress != null)
                    Text(progress,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: e.known ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant)),
                ]),
              ),
              if (_opening == e.key)
                const Padding(
                  padding: EdgeInsets.all(10),
                  child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 3)),
                )
              else if (e.isOut)
                IconButton(
                  tooltip: e.isMovie || e.seen == 0 ? 'Play' : e.done ? 'Play again' : 'Play the next episode',
                  icon: const Icon(Icons.play_circle_outline),
                  onPressed: () => _open(e, play: true),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}
