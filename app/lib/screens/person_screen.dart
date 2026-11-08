import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../extras.dart';
import '../models.dart';
import '../nav.dart';
import '../settings.dart';
import '../widgets/media_menu.dart';
import '../widgets/poster.dart';

/// An actor's page: photo, short bio, and what else they're in.
class PersonScreen extends StatefulWidget {
  final String personId;
  final CastMember? preview; // shown while loading
  const PersonScreen({super.key, required this.personId, this.preview});

  @override
  State<PersonScreen> createState() => _PersonScreenState();
}

class _PersonScreenState extends State<PersonScreen> {
  late final Future<Person?> _person;
  bool _bioOpen = false;

  @override
  void initState() {
    super.initState();
    _person = personFor(context.read<AppState>(), widget.personId);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(widget.preview?.name ?? '')),
      body: FutureBuilder<Person?>(
        future: _person,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          final p = snap.data;
          if (p == null) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text('No details for this person from your addons.\n'
                    'Adding a TMDB key in Settings fills these in.',
                    textAlign: TextAlign.center),
              ),
            );
          }
          final photo = p.photo ?? widget.preview?.photo;
          // Movies and shows separately, newest first.
          List<MetaPreview> ofType(bool movies) {
            final idx = [
              for (var i = 0; i < p.credits.length; i++)
                if ((p.credits[i].type == 'movie') == movies) i
            ]..sort((a, b) => p.creditDates[b].compareTo(p.creditDates[a]));
            return [for (final i in idx) p.credits[i]];
          }

          final sections = [('Movies', ofType(true)), ('Shows', ofType(false))];
          return CustomScrollView(slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(32, 16, 32, 8),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: SizedBox(
                      width: 160,
                      height: 220,
                      child: photo == null
                          ? Container(
                              color: theme.colorScheme.surfaceContainerHighest,
                              child: const Icon(Icons.person, size: 64))
                          : Image.network(photo,
                              fit: BoxFit.cover,
                              errorBuilder: (context, error, stack) =>
                                  Container(color: theme.colorScheme.surfaceContainerHighest)),
                    ),
                  ),
                  const SizedBox(width: 24),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(p.name, style: theme.textTheme.headlineMedium),
                      if (p.born != null)
                        Text(
                          ['Born ${p.born}', p.birthPlace].whereType<String>().join(' · '),
                          style: theme.textTheme.bodyMedium
                              ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                      if ((p.bio ?? '').isNotEmpty) ...[
                        const SizedBox(height: 12),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 900),
                          child: Text(p.bio!,
                              maxLines: _bioOpen ? null : 5,
                              overflow: _bioOpen ? null : TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium),
                        ),
                        TextButton(
                          onPressed: () => setState(() => _bioOpen = !_bioOpen),
                          child: Text(_bioOpen ? 'Less' : 'More'),
                        ),
                      ],
                    ]),
                  ),
                ]),
              ),
            ),
            for (final (label, list) in sections)
              if (list.isNotEmpty) ...[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(32, 16, 32, 4),
                    child: Text('$label (${list.length})', style: theme.textTheme.titleLarge),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  sliver: SliverGrid.builder(
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 160, childAspectRatio: 0.52),
                    itemCount: list.length,
                    itemBuilder: (context, i) => _poster(context, list[i]),
                  ),
                ),
              ],
            const SliverToBoxAdapter(child: SizedBox(height: 40)),
          ]);
        },
      ),
    );
  }
}

Widget _poster(BuildContext context, MetaPreview item) => PosterCard(
      metaId: item.id,
      title: item.name,
      subtitle: item.releaseInfo,
      imageUrl: item.poster,
      onTap: () => openDetails(context, item.type, item.id),
      onMenu: (pos) => showMediaMenu(
          context, pos, MediaRef(type: item.type, metaId: item.id, name: item.name, poster: item.poster)),
    );
