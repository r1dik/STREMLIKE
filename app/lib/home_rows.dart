import 'models.dart';
import 'settings.dart';

/// One row that can appear on Home.
class HomeRowDef {
  final String key;
  final String label;
  final Manifest? addon;
  final CatalogDecl? catalog;
  const HomeRowDef(this.key, this.label, {this.addon, this.catalog});
  bool get isCatalog => catalog != null;
}

const kRowContinue = 'continue';
const kRowNextUp = 'nextup';
const kRowNewEpisodes = 'new';
const kRowAniWatching = 'anilist:watching';
const kRowAniPlanning = 'anilist:planning';

String typeLabel(String type) => switch (type) {
      'movie' => 'Movies',
      'series' => 'Series',
      'anime' => 'Anime',
      _ => type,
    };

/// Every row Home could show, in your saved order (new rows go last).
List<HomeRowDef> homeRows(AppState app, {bool includeHidden = true}) {
  final all = <HomeRowDef>[
    if (app.tracker != null) ...[
      const HomeRowDef(kRowContinue, 'Continue Watching'),
      const HomeRowDef(kRowNewEpisodes, 'New Episodes'),
      const HomeRowDef(kRowNextUp, 'Next Up'),
    ],
    if (app.anilistToken.isNotEmpty) ...[
      const HomeRowDef(kRowAniWatching, 'AniList · Watching'),
      const HomeRowDef(kRowAniPlanning, 'AniList · Plan to Watch'),
    ],
    for (final m in app.manifests)
      for (final c in m.catalogs.where((c) => !c.hasRequiredExtra))
        HomeRowDef('${m.transportUrl}|${c.type}|${c.id}', '${c.name} · ${typeLabel(c.type)}',
            addon: m, catalog: c),
  ];
  int pos(HomeRowDef r) {
    final i = app.homeOrder.indexOf(r.key);
    return i < 0 ? 100000 + all.indexOf(r) : i;
  }

  all.sort((a, b) => pos(a).compareTo(pos(b)));
  return includeHidden ? all : all.where((r) => !app.homeHidden.contains(r.key)).toList();
}
