import 'dart:math';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models.dart';
import '../nav.dart';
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
      tooltip: 'Pick something random from popular titles',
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

class _RandomPickDialog extends StatefulWidget {
  final PickKind kind;
  const _RandomPickDialog({required this.kind});

  @override
  State<_RandomPickDialog> createState() => _RandomPickDialogState();
}

class _RandomPickDialogState extends State<_RandomPickDialog> {
  final _rand = Random();
  late final AppState app;
  final List<MetaPreview> _pool = [];
  final Set<String> _shown = {};
  MetaPreview? _pick;
  Future<MetaDetail?>? _meta;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    app = context.read<AppState>();
    _start();
  }

  bool _isAnime(CatalogDecl c) =>
      c.type == 'anime' || '${c.name} ${c.id}'.toLowerCase().contains('anime');

  bool _fits(CatalogDecl c) => switch (widget.kind) {
        PickKind.any => c.type == 'movie' || c.type == 'series' || c.type == 'anime',
        PickKind.movie => c.type == 'movie' && !_isAnime(c),
        PickKind.series => c.type == 'series' && !_isAnime(c),
        PickKind.anime => _isAnime(c),
      };

  /// Popular/trending catalogs that match the chosen kind (any matching
  /// catalog if none is labelled that way).
  List<(Manifest, CatalogDecl)> _catalogs() {
    final all = [
      for (final m in app.manifests)
        for (final c in m.catalogs.where((c) => !c.hasRequiredExtra && _fits(c))) (m, c),
    ];
    final popular = all.where((e) {
      final n = '${e.$2.name} ${e.$2.id}'.toLowerCase();
      return n.contains('popular') || n.contains('trending') || n.contains('top');
    }).toList();
    return popular.isNotEmpty ? popular : all;
  }

  Future<void> _start() async {
    final cats = _catalogs()..shuffle(_rand);
    if (cats.isEmpty) {
      setState(() {
        _loading = false;
        _error = 'None of your addons have a ${widget.kind.label.toLowerCase()} catalog.';
      });
      return;
    }
    final seen = <String>{};
    // A few catalogs, sometimes a deeper page, so picks aren't always the top 10.
    await Future.wait(cats.take(3).map((e) async {
      final (m, c) = e;
      try {
        final first = await app.addons.catalog(m, c);
        var items = first;
        if (c.supportsExtra('skip') && first.isNotEmpty && _rand.nextBool()) {
          final deeper = await app.addons.catalog(m, c, skip: first.length);
          if (deeper.isNotEmpty) items = [...first, ...deeper];
        }
        for (final i in items) {
          if (app.hiddenTitles.containsKey(i.id)) continue;
          if (seen.add('${i.type}:${i.id}')) _pool.add(i);
        }
      } catch (_) {}
    }));
    if (!mounted) return;
    setState(() => _loading = false);
    _next();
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
      _meta = app.addons.meta(app.manifests, p.type, p.id);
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
                ? Center(child: Text(_error!))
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
                                : Image.network(p.poster!,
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
                                m?.releaseInfo ?? p.releaseInfo,
                                m?.runtime,
                                if (m?.imdbRating != null) '★ ${m!.imdbRating}',
                              ].whereType<String>().where((s) => s.isNotEmpty).join('  ·  ');
                              return SingleChildScrollView(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Text(p.name, style: theme.textTheme.headlineSmall),
                                  if (info.isNotEmpty) ...[
                                    const SizedBox(height: 6),
                                    Text(info, style: theme.textTheme.bodyMedium),
                                  ],
                                  if (m != null && m.genres.isNotEmpty) ...[
                                    const SizedBox(height: 4),
                                    Text(m.genres.take(4).join(', '),
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                                  ],
                                  const SizedBox(height: 12),
                                  if (snap.connectionState != ConnectionState.done)
                                    const LinearProgressIndicator()
                                  else if (m?.description != null)
                                    Text(m!.description!, style: theme.textTheme.bodyMedium),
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
                  openDetails(outer, p.type, p.id);
                },
          icon: const Icon(Icons.open_in_new),
          label: const Text('Open'),
        ),
      ],
    );
  }
}
