import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../extras.dart';
import '../models.dart';
import '../nav.dart';
import '../settings.dart';
import '../widgets/media_menu.dart';
import '../widgets/poster.dart';

/// An actor's page: photo, short bio, and what else they're in.
///
/// Opens instantly with the photo and name from the cast list; the bio and
/// filmography fill in from whichever source answers first (TMDB is quick,
/// your addons are slower but match your library better and win when ready).
class PersonScreen extends StatefulWidget {
  final String personId;
  final CastMember? preview;
  const PersonScreen({super.key, required this.personId, this.preview});

  @override
  State<PersonScreen> createState() => _PersonScreenState();
}

class _PersonScreenState extends State<PersonScreen> {
  Person? _person;
  bool _fromAddon = false;
  int _pending = 2;
  bool _bioOpen = false;

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    addonPerson(app, widget.personId).then((p) {
      if (!mounted) return;
      setState(() {
        _pending--;
        if (p != null && p.credits.isNotEmpty) {
          _person = p;
          _fromAddon = true;
        } else {
          _person ??= p;
        }
      });
    });
    tmdbPerson(app, widget.personId).then((p) {
      if (!mounted) return;
      setState(() {
        _pending--;
        if (!_fromAddon && p != null) _person = p;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final theme = Theme.of(context);
    final p = _person;
    final name = p?.name.isNotEmpty == true ? p!.name : (widget.preview?.name ?? '');
    final photo = p?.photo ?? widget.preview?.photo;
    final loading = _pending > 0 && (p == null || !_fromAddon && (p.credits.isEmpty));

    // Movies and shows separately, newest first.
    List<MetaPreview> ofType(bool movies) {
      if (p == null) return const [];
      final idx = [
        for (var i = 0; i < p.credits.length; i++)
          if ((p.credits[i].type == 'movie') == movies) i
      ]..sort((a, b) => p.creditDates[b].compareTo(p.creditDates[a]));
      return [for (final i in idx) p.credits[i]];
    }

    final sections = [('Movies', ofType(true)), ('Shows', ofType(false))];

    return Scaffold(
      appBar: AppBar(title: Text(name)),
      body: CustomScrollView(slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(narrow ? 16 : 32, 16, narrow ? 16 : 32, 8),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: narrow ? 100 : 160,
                  height: narrow ? 140 : 220,
                  child: photo == null
                      ? Container(
                          color: theme.colorScheme.surfaceContainerHighest,
                          child: const Icon(Icons.person, size: 64))
                      : Image.network(photo,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                          errorBuilder: (context, error, stack) =>
                              Container(color: theme.colorScheme.surfaceContainerHighest)),
                ),
              ),
              const SizedBox(width: 24),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(name, style: theme.textTheme.headlineMedium),
                  if (widget.preview?.character?.isNotEmpty == true)
                    Text('as ${widget.preview!.character}',
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                  if (p?.born != null)
                    Text(
                      ['Born ${p!.born}', p.birthPlace].whereType<String>().join(' · '),
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  if ((p?.bio ?? '').isNotEmpty) ...[
                    const SizedBox(height: 12),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 900),
                      child: Text(p!.bio!,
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
        if (loading)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.all(40),
              child: Column(children: [
                CircularProgressIndicator(),
                SizedBox(height: 12),
                Text('Loading their movies and shows...'),
              ]),
            ),
          )
        else if (p == null || p.credits.isEmpty)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.all(32),
              child: Text('No filmography from your addons. Adding a TMDB key in Settings fills this in.'),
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
      ]),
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
