import 'dart:math';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models.dart';
import '../screens/browse_screen.dart';
import '../settings.dart';

enum PickKind { any, movie, series, anime }

extension PickKindLabel on PickKind {
  String get label => switch (this) {
        PickKind.any => 'Anything',
        PickKind.movie => 'Movie',
        PickKind.series => 'Show',
        PickKind.anime => 'Anime',
      };
  IconData get icon => switch (this) {
        PickKind.any => Icons.casino_outlined,
        PickKind.movie => Icons.movie_outlined,
        PickKind.series => Icons.tv,
        PickKind.anime => Icons.auto_awesome,
      };
}

/// "Surprise me" button with a menu to choose what kind of title.
class SurpriseButton extends StatelessWidget {
  const SurpriseButton({super.key});

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<PickKind>(
      tooltip: 'Pick something random from Browse',
      onSelected: (k) => showRandomPick(context, k),
      itemBuilder: (_) => [
        for (final k in PickKind.values)
          PopupMenuItem(
            value: k,
            child: Row(children: [Icon(k.icon, size: 20), const SizedBox(width: 12), Text(k.label)]),
          ),
      ],
      child: IgnorePointer(
        child: FilledButton.tonalIcon(
          onPressed: () {},
          icon: const Icon(Icons.casino),
          label: const Text('Surprise me'),
        ),
      ),
    );
  }
}

Future<void> showRandomPick(BuildContext context, PickKind kind) {
  return showDialog<void>(context: context, builder: (_) => _RandomPickDialog(kind: kind));
}

// Browse rows to draw from, per kind. Services: (row, how many pages deep).
const _movieRows = ['popular_movies', 'top_movies', 'new_movies'];
const _showRows = ['popular_tv', 'top_tv', 'new_tv'];
const _animeRows = [
  'trending', 'airing', 'season', 'popular', 'top', 'movies', 'isekai', 'action', 'romance', 'comedy',
  'fantasy', 'slice', 'scifi', 'sports', 'mystery', 'horror',
];

class _RandomPickDialog extends StatefulWidget {
  final PickKind kind;
  const _RandomPickDialog({required this.kind});

  @override
  State<_RandomPickDialog> createState() => _RandomPickDialogState();
}

class _RandomPickDialogState extends State<_RandomPickDialog> {
  final _rand = Random();
  late final AppState app;
  final List<BrowseItem> _pool = [];
  final Set<String> _shown = {};
  BrowseItem? _pick;
  Future<MetaDetail?>? _meta;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    app = context.read<AppState>();
    _start();
  }

  /// A few random (tab, row, page) spots in Browse for this kind.
  Future<List<(String, String, int)>> _spots() async {
    final t = app.tracker!;
    final tabs = await t.browseTabs();
    final services = [
      for (final tab in tabs)
        if (tab['key'] != 'anime' && tab['needs_tmdb'] != true) '${tab['key']}',
    ];
    (String, String, int) service(List<String> rows) =>
        (services[_rand.nextInt(services.length)], rows[_rand.nextInt(rows.length)], 1 + _rand.nextInt(5));
    (String, String, int) anime() => ('anime', _animeRows[_rand.nextInt(_animeRows.length)], 1 + _rand.nextInt(3));
    final out = <(String, String, int)>[];
    for (var i = 0; i < 4; i++) {
      switch (widget.kind) {
        case PickKind.anime:
          out.add(anime());
        case PickKind.movie:
          if (services.isNotEmpty) out.add(service(_movieRows));
        case PickKind.series:
          if (services.isNotEmpty) out.add(service(_showRows));
        case PickKind.any:
          final r = _rand.nextInt(3);
          if (r == 0 || services.isEmpty) {
            out.add(anime());
          } else {
            out.add(service(r == 1 ? _movieRows : _showRows));
          }
      }
    }
    return out;
  }

  bool _fits(BrowseItem i) => switch (widget.kind) {
        PickKind.movie => i.type == 'movie' && !i.isAnime,
        PickKind.series => i.type == 'series' && !i.isAnime,
        PickKind.anime => i.isAnime,
        PickKind.any => true,
      };

  Future<void> _start() async {
    final t = app.tracker;
    if (t == null || !app.trackerFeatures.contains('browse')) {
      setState(() {
        _loading = false;
        _error = 'Surprise me picks from Browse. Connect and update your server to use it.';
      });
      return;
    }
    try {
      final spots = await _spots();
      if (spots.isEmpty) {
        setState(() {
          _loading = false;
          _error = 'Add your free TMDB key in Settings → Connected services for movies and shows.';
        });
        return;
      }
      final seen = <String>{};
      await Future.wait(spots.map((s) async {
        try {
          var (items, _) = await t.browseRow(s.$1, s.$2, page: s.$3);
          // Asked too deep for a short row: use its first page.
          if (items.isEmpty && s.$3 > 1) (items, _) = await t.browseRow(s.$1, s.$2);
          for (final i in visibleBrowseItems(app, items.map(BrowseItem.fromJson).toList())) {
            if (_fits(i) && seen.add(i.id)) _pool.add(i);
          }
        } catch (_) {}
      }));
    } catch (e) {
      _error = 'Couldn\'t load Browse: $e';
    }
    if (!mounted) return;
    setState(() => _loading = false);
    if (_error == null) _next();
  }

  void _next() {
    final left = _pool.where((p) => !_shown.contains(p.id)).toList();
    if (left.isEmpty) {
      if (_pool.isEmpty) {
        setState(() => _error = 'Couldn\'t load any titles. Try again in a moment.');
        return;
      }
      _shown.clear(); // went through them all; start over
      return _next();
    }
    final p = left[_rand.nextInt(left.length)];
    _shown.add(p.id);
    setState(() {
      _pick = p;
      // Runtime and rating from your metadata addon (regular titles only;
      // anime details load when you open it).
      _meta = p.isAnime ? Future.value(null) : app.addons.meta(app.manifests, p.type, p.id);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = _pick;
    return AlertDialog(
      title: Row(children: [
        Icon(widget.kind.icon),
        const SizedBox(width: 10),
        Text('Random ${widget.kind == PickKind.any ? 'pick' : widget.kind.label.toLowerCase()}'),
      ]),
      content: SizedBox(
        width: 620,
        height: 340,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? Center(child: Text(_error!, textAlign: TextAlign.center))
                : p == null
                    ? const SizedBox()
                    : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: SizedBox(
                            width: 200,
                            height: 300,
                            child: p.poster == null
                                ? Container(color: theme.colorScheme.surfaceContainerHighest)
                                : Image.network(p.poster!, cacheWidth: 480,
                                    key: ValueKey(p.poster),
                                    fit: BoxFit.cover,
                                    errorBuilder: (context, error, stack) =>
                                        Container(color: theme.colorScheme.surfaceContainerHighest)),
                          ),
                        ),
                        const SizedBox(width: 20),
                        Expanded(
                          child: FutureBuilder<MetaDetail?>(
                            future: _meta,
                            builder: (context, snap) {
                              final m = snap.data;
                              final info = [
                                m?.releaseInfo ?? (p.year.isEmpty ? null : p.year),
                                m?.runtime,
                                if (m?.imdbRating != null) '★ ${m!.imdbRating}',
                              ].whereType<String>().where((s) => s.isNotEmpty).join('  ·  ');
                              final genres = (m != null && m.genres.isNotEmpty ? m.genres : p.genres)
                                  .where((g) => g != 'Anime')
                                  .take(4);
                              final about = m?.description ?? (p.description.isEmpty ? null : p.description);
                              return SingleChildScrollView(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Text(p.name, style: theme.textTheme.headlineSmall),
                                  if (info.isNotEmpty) ...[
                                    const SizedBox(height: 6),
                                    Text(info, style: theme.textTheme.bodyMedium),
                                  ],
                                  if (genres.isNotEmpty) ...[
                                    const SizedBox(height: 4),
                                    Text(genres.join(', '),
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                                  ],
                                  const SizedBox(height: 12),
                                  if (snap.connectionState != ConnectionState.done)
                                    const LinearProgressIndicator()
                                  else if (about != null)
                                    Text(about, style: theme.textTheme.bodyMedium),
                                ]),
                              );
                            },
                          ),
                        ),
                      ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
        OutlinedButton.icon(
          onPressed: _loading || _pool.isEmpty ? null : _next,
          icon: const Icon(Icons.casino_outlined),
          label: const Text('Another one'),
        ),
        FilledButton.icon(
          onPressed: p == null
              ? null
              : () {
                  final nav = Navigator.of(context);
                  final outer = nav.context;
                  nav.pop();
                  openBrowseItem(outer, p);
                },
          icon: const Icon(Icons.open_in_new),
          label: const Text('Open'),
        ),
      ],
    );
  }
}
