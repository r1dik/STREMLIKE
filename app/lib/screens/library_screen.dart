import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../nav.dart';
import '../settings.dart';
import '../wake.dart';
import 'stats_screen.dart';
import '../widgets/media_menu.dart';
import '../widgets/poster.dart';

enum _Type { all, movies, shows }

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  Future<List<Map<String, dynamic>>>? _items;
  int _version = -1;
  _Type _type = _Type.all;
  bool _notStarted = false;

  static const _sorts = {
    'added': 'Recently added',
    'watched': 'Recently watched',
    'az': 'A–Z',
  };

  List<Map<String, dynamic>> _arrange(AppState app, List<Map<String, dynamic>> items) {
    var list = items.where((it) {
      final isMovie = it['type'] == 'movie';
      if (_type == _Type.movies && !isMovie) return false;
      if (_type == _Type.shows && isMovie) return false;
      if (_notStarted && app.lastWatched.containsKey('${it['meta_id']}')) return false;
      return true;
    }).toList();
    switch (app.librarySort) {
      case 'watched':
        final epoch = DateTime.fromMillisecondsSinceEpoch(0);
        // Stable sort: never-watched titles keep their "recently added" order.
        final indexed = list.asMap().entries.toList()
          ..sort((a, b) {
            final ta = app.lastWatched['${a.value['meta_id']}'] ?? epoch;
            final tb = app.lastWatched['${b.value['meta_id']}'] ?? epoch;
            final c = tb.compareTo(ta);
            return c != 0 ? c : a.key.compareTo(b.key);
          });
        list = indexed.map((e) => e.value).toList();
      case 'az':
        String name(Map<String, dynamic> it) =>
            '${it['title'] ?? it['meta_id']}'.toLowerCase().replaceFirst(RegExp(r'^(the|a|an) '), '');
        list.sort((a, b) => name(a).compareTo(name(b)));
    }
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);
    final tracker = app.tracker;
    if (tracker == null) {
      return const Center(child: Text('Connect your tracker in Settings to use the library.'));
    }
    if (_version != app.historyVersion || _items == null) {
      _version = app.historyVersion;
      _items = tracker.library();
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 4),
        child: Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('Library', style: theme.textTheme.headlineMedium),
            const SizedBox(width: 12),
            OutlinedButton.icon(
              icon: const Icon(Icons.insights_outlined, size: 18),
              label: const Text('Stats'),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const StatsScreen())),
            ),
            SegmentedButton<_Type>(
              segments: const [
                ButtonSegment(value: _Type.all, label: Text('All')),
                ButtonSegment(value: _Type.movies, label: Text('Movies')),
                ButtonSegment(value: _Type.shows, label: Text('Shows')),
              ],
              selected: {_type},
              onSelectionChanged: (s) => setState(() => _type = s.first),
            ),
            FilterChip(
              label: const Text('Not started'),
              selected: _notStarted,
              onSelected: (v) => setState(() => _notStarted = v),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.sort, size: 20),
            DropdownButton<String>(
              value: _sorts.containsKey(app.librarySort) ? app.librarySort : 'added',
              underline: const SizedBox(),
              onChanged: (v) => app.setLibrarySort(v ?? 'added'),
              items: [
                for (final e in _sorts.entries) DropdownMenuItem(value: e.key, child: Text(e.value)),
              ],
            ),
          ],
        ),
      ),
      Expanded(
        child: FutureBuilder<List<Map<String, dynamic>>>(
          future: _items,
          builder: (context, snap) {
            if (snap.hasError) {
              return ServerDownCard(error: '${snap.error}'.replaceFirst('Exception: ', ''), onRetry: () => context.read<AppState>().bumpHistory());
            }
            if (!snap.hasData) return const Center(child: CircularProgressIndicator());
            if (snap.data!.isEmpty) {
              return const Center(child: Text('Nothing saved yet. Use "Add to library" on a title.'));
            }
            final items = _arrange(app, snap.data!);
            if (items.isEmpty) return const Center(child: Text('Nothing matches these filters.'));
            return GridView.builder(
              padding: const EdgeInsets.all(20),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 170,
                childAspectRatio: 0.52,
              ),
              itemCount: items.length,
              itemBuilder: (context, i) {
                final it = items[i];
                return PosterCard(
                  metaId: '${it['meta_id']}',
                  title: '${it['title'] ?? it['meta_id']}',
                  imageUrl: it['poster'] as String?,
                  onTap: () => openDetails(context, '${it['type']}', '${it['meta_id']}'),
                  onMenu: (pos) => showMediaMenu(
                      context,
                      pos,
                      MediaRef(
                        type: '${it['type']}',
                        metaId: '${it['meta_id']}',
                        name: '${it['title'] ?? it['meta_id']}',
                        poster: it['poster'] as String?,
                      )),
                );
              },
            );
          },
        ),
      ),
    ]);
  }
}
