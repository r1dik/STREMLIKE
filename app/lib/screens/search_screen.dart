import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models.dart';
import '../nav.dart';
import '../settings.dart';
import '../widgets/media_menu.dart';
import '../widgets/poster.dart';

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _query = TextEditingController();
  List<(Manifest, CatalogDecl, Future<List<MetaPreview>>)> _results = [];

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _search(AppState app) {
    final q = _query.text.trim();
    if (q.isEmpty) return;
    setState(() {
      _results = [
        for (final m in app.manifests)
          for (final c in m.catalogs.where((c) => c.supportsExtra('search')))
            (m, c, app.addons.catalog(m, c, search: q)),
      ];
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    return ListView(
      padding: const EdgeInsets.only(bottom: 32),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
          child: TextField(
            controller: _query,
            autofocus: true,
            decoration: InputDecoration(
              hintText: 'Search movies, shows and anime',
              prefixIcon: const Icon(Icons.search),
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: const Icon(Icons.arrow_forward),
                onPressed: () => _search(app),
              ),
            ),
            onSubmitted: (_) => _search(app),
          ),
        ),
        for (final (m, c, future) in _results)
          FutureBuilder<List<MetaPreview>>(
            future: future,
            builder: (context, snap) {
              if (snap.hasError || (snap.hasData && snap.data!.isEmpty)) {
                return const SizedBox();
              }
              return PosterRow(
                title: '${c.name} · ${m.name}',
                loading: !snap.hasData,
                children: [
                  for (final item in snap.data ?? const <MetaPreview>[])
                    PosterCard(
                      title: item.name,
                      subtitle: item.releaseInfo,
                      imageUrl: item.poster,
                      onTap: () => openDetails(context, item.type, item.id),
                    onMenu: (pos) => showMediaMenu(context, pos,
                        MediaRef(type: item.type, metaId: item.id, name: item.name, poster: item.poster)),
                    ),
                ],
              );
            },
          ),
      ],
    );
  }
}
