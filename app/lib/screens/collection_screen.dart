import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../extras.dart';
import '../nav.dart';
import '../settings.dart';
import '../widgets/media_menu.dart';
import '../widgets/poster.dart';

/// A movie franchise in release order, with your progress through it.
class CollectionScreen extends StatelessWidget {
  final MovieCollection collection;
  const CollectionScreen({super.key, required this.collection});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = collection;
    final watched = context.select<AppState, Set<String>>((a) => a.watchedTitles);
    final done = c.parts.where((p) => watched.contains(p.id)).length;
    final next = c.parts.where((p) => !watched.contains(p.id)).firstOrNull;

    return Scaffold(
      appBar: AppBar(title: Text(c.name)),
      body: CustomScrollView(slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(32, 8, 32, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                SizedBox(
                  width: MediaQuery.sizeOf(context).width < 600 ? 140 : 260,
                  child: LinearProgressIndicator(
                    value: c.parts.isEmpty ? 0 : done / c.parts.length,
                    minHeight: 6,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
                const SizedBox(width: 12),
                Text('$done of ${c.parts.length} watched', style: theme.textTheme.titleSmall),
                const SizedBox(width: 20),
                if (next != null)
                  FilledButton.icon(
                    icon: const Icon(Icons.play_arrow),
                    label: Text(done == 0 ? 'Start with ${next.name}' : 'Next: ${next.name}'),
                    onPressed: () => openDetails(context, next.type, next.id),
                  ),
              ]),
              if ((c.overview ?? '').isNotEmpty) ...[
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 900),
                  child: Text(c.overview!, style: theme.textTheme.bodyMedium),
                ),
              ],
            ]),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
          sliver: SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 170, childAspectRatio: 0.52),
            itemCount: c.parts.length,
            itemBuilder: (context, i) {
              final p = c.parts[i];
              return PosterCard(
                metaId: p.id,
                title: '${i + 1}. ${p.name}',
                subtitle: p.releaseInfo,
                imageUrl: p.poster,
                onTap: () => openDetails(context, p.type, p.id),
                onMenu: (pos) => showMediaMenu(
                    context, pos, MediaRef(type: p.type, metaId: p.id, name: p.name, poster: p.poster)),
              );
            },
          ),
        ),
      ]),
    );
  }
}
