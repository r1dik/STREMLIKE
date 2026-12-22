import 'lists.dart';
import 'models.dart';
import 'settings.dart';

/// One row that can appear on Home.
class HomeRowDef {
  final String key;
  final String label;
  final Manifest? addon;
  final CatalogDecl? catalog;
  /// One of your own lists, pinned to Home.
  final UserList? list;
  const HomeRowDef(this.key, this.label, {this.addon, this.catalog, this.list});
  bool get isCatalog => catalog != null;
}

const kRowContinue = 'continue';
const kRowNextUp = 'nextup';
const kRowNewEpisodes = 'new';
const kRowBecause = 'because';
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
      if (app.trackerFeatures.contains('because')) const HomeRowDef(kRowBecause, 'Because You Watched'),
    ],
    if (app.anilistToken.isNotEmpty) ...[
      const HomeRowDef(kRowAniWatching, 'AniList · Watching'),
      const HomeRowDef(kRowAniPlanning, 'AniList · Plan to Watch'),
    ],
    if (app.hasLists)
      for (final l in app.lists)
        if (l.pinned) HomeRowDef(l.homeKey, l.name, list: l),
    for (final m in app.manifests)
      for (final c in m.catalogs.where((c) => !c.hasRequiredExtra))
        HomeRowDef('${m.transportUrl}|${c.type}|${c.id}', '${c.name} · ${typeLabel(c.type)}',
            addon: m, catalog: c),
  ];
  // Two rows with the same key would crash the lists that show them.
  final seen = <String>{};
  all.retainWhere((r) => seen.add(r.key));
  // Work out every row's position first: looking positions up in the list
  // while sorting it made the order inconsistent and crashed Home.
  final saved = {for (var i = 0; i < app.homeOrder.length; i++) app.homeOrder[i]: i};
  final pos = <String, int>{
    for (var i = 0; i < all.length; i++) all[i].key: saved[all[i].key] ?? 100000 + i,
  };
  all.sort((a, b) => pos[a.key]!.compareTo(pos[b.key]!));
  return includeHidden ? all : all.where((r) => !app.homeHidden.contains(r.key)).toList();
}

/// Whether a list is a row on Home right now (it can also be switched off in
/// Customize Home).
bool isOnHome(AppState app, UserList l) => l.pinned && !app.homeHidden.contains(l.homeKey);

/// Pin a list to Home (right under what you're in the middle of), or take it off.
Future<void> setListOnHome(AppState app, UserList l, bool on) async {
  final t = app.tracker;
  if (t == null) return;
  if (on != l.pinned) {
    await t.updateList(l.id, pinned: on);
    await app.refreshLists();
  }
  if (!on) return;
  final known = app.homeOrder.contains(l.homeKey);
  final order = known ? app.homeOrder : orderWithPinned([for (final r in homeRows(app)) r.key], l.homeKey);
  if (!known || app.homeHidden.contains(l.homeKey)) {
    await app.setHomeLayout([...order], {...app.homeHidden}..remove(l.homeKey));
  }
}
