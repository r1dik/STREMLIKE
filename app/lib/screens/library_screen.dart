import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../nav.dart';
import '../settings.dart';
import '../widgets/media_menu.dart';
import '../widgets/poster.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  Future<List<Map<String, dynamic>>>? _items;
  int _version = -1;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final tracker = app.tracker;
    if (tracker == null) {
      return const Center(child: Text('Connect your tracker in Settings to use the library.'));
    }
    if (_version != app.historyVersion || _items == null) {
      _version = app.historyVersion;
      _items = tracker.library();
    }
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _items,
      builder: (context, snap) {
        if (snap.hasError) {
          return Center(child: Text('Tracker unreachable: ${snap.error}'));
        }
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final items = snap.data!;
        if (items.isEmpty) {
          return const Center(child: Text('Nothing saved yet. Use "Add to library" on a title.'));
        }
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
    );
  }
}
