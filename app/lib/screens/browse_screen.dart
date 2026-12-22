import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../anilist.dart';
import '../kids.dart';
import '../nav.dart';
import '../settings.dart';
import '../widgets/media_menu.dart';
import '../widgets/poster.dart';
import '../widgets/random_pick.dart';

/// A title on the Browse page (from your server's own catalogs).
class BrowseItem {
  final String id;
  final String type;
  final String name;
  final String? poster;
  final String year;
  final String description;
  final List<String> genres;
  final int? malId;
  final int? anilistId;
  /// The same anime's other ids (Kitsu, IMDb...), to match your library.
  final List<String> aliases;
  /// On your own lists: added from a kids profile of this level.
  final String? kidsOk;
  /// Category search: "movies", "shows" or "anime".
  final String? kind;
  final Map? _anime;

  BrowseItem.fromJson(Map<String, dynamic> m)
      : id = '${m['id']}',
        type = '${m['type'] ?? 'movie'}',
        name = '${m['name'] ?? ''}',
        poster = m['poster'] as String?,
        year = '${m['year'] ?? ''}',
        description = '${m['description'] ?? ''}',
        genres = [for (final g in (m['genres'] as List? ?? const [])) '$g'],
        malId = ((m['anime'] as Map?)?['mal'] as num?)?.toInt(),
        anilistId = ((m['anime'] as Map?)?['anilist'] as num?)?.toInt(),
        aliases = [for (final a in (m['aliases'] as List? ?? const [])) '$a'],
        kidsOk = m['kids_ok'] as String?,
        kind = m['kind'] as String?,
        _anime = m['anime'] as Map?;

  /// For saving on one of your lists.
  Map<String, dynamic> toListItem() => {
        'id': id,
        'type': type,
        'name': name,
        if (poster != null) 'poster': poster,
        'year': year,
        'genres': genres,
        'aliases': aliases,
        if (_anime != null) 'anime': _anime,
        if (kind != null) 'kind': kind,
      };

  /// Fine for a kids profile: by genre, or because a kids profile of the
  /// same (or a younger) level put it on a list.
  bool fitsKids(String level) =>
      KidsFilter.allows(genres, null, level: level) ||
      (kidsOk != null && kidsOk!.isNotEmpty && (kidsOk == level || level == 'older'));

  bool get isAnime => malId != null || anilistId != null;

  /// The id this title has in your library, if it's there (under any id).
  String? libraryId(AppState app) =>
      app.libraryIds.contains(id) ? id : aliases.where(app.libraryIds.contains).firstOrNull;

  /// The id to use for this title: your library's, else the Kitsu id your
  /// metadata addon understands, else the one Browse gave.
  String bestId(AppState app) =>
      libraryId(app) ?? (isAnime ? aliases.where((a) => a.startsWith('kitsu:')).firstOrNull : null) ?? id;
}

void openBrowseItem(BuildContext context, BrowseItem item) => _open(context, item);

void _open(BuildContext context, BrowseItem item) {
  final app = context.read<AppState>();
  final lib = item.libraryId(app);
  if (item.isAnime) {
    // Finds it in your metadata addon (episodes, details) like the Calendar
    // does: your library's id first, then Kitsu, MAL, AniList.
    openAnime(context, app, malId: item.malId, anilistId: item.anilistId, title: item.name, otherIds: [
      if (lib != null) lib,
      ...item.aliases.where((a) => a.startsWith('kitsu:')),
      ...item.aliases,
    ]);
  } else if (lib != null) {
    openDetails(context, item.type, lib);
  } else {
    openDetails(context, item.type, item.id);
  }
}

List<BrowseItem> visibleBrowseItems(AppState app, List<BrowseItem> items) => _visible(app, items);

List<BrowseItem> _visible(AppState app, List<BrowseItem> items) {
  var out = items.where((i) => !app.hiddenTitles.containsKey(i.id)).toList();
  if (app.kidsMode) {
    final level = app.activeProfile?.kidsLevel ?? 'young';
    out = out.where((i) => i.fitsKids(level)).toList();
  }
  return out;
}

/// A poster for a Browse (or server search) item: opens it, menu, badges.
/// [onRemoveFromList]: it's on one of your lists, and the menu can take it off.
Widget browsePoster(BuildContext context, BrowseItem item, {double width = 150, VoidCallback? onRemoveFromList}) =>
    _poster(context, item, width: width, onRemoveFromList: onRemoveFromList);

Widget _poster(BuildContext context, BrowseItem item, {double width = 150, VoidCallback? onRemoveFromList}) {
  final app = context.read<AppState>();
  final id = item.bestId(app);
  // Anime only get a menu once we know an id your addons understand.
  final menuOk = !item.isAnime || id.startsWith('kitsu:') || id != item.id;
  return PosterCard(
    metaId: id,
    width: width,
    title: item.name,
    subtitle: item.year.isEmpty ? null : item.year,
    imageUrl: item.poster,
    onTap: () => _open(context, item),
    onMenu: !menuOk
        ? null
        : (pos) => showMediaMenu(
            context,
            pos,
            MediaRef(
                type: item.type,
                metaId: id,
                name: item.name,
                poster: item.poster,
                genres: item.genres,
                onRemoveFromList: onRemoveFromList)),
  );
}

/// Browse: Anime and every big streaming service, from your server.
class BrowseScreen extends StatefulWidget {
  const BrowseScreen({super.key});

  @override
  State<BrowseScreen> createState() => _BrowseScreenState();
}

class _BrowseScreenState extends State<BrowseScreen> {
  Future<List<Map<String, dynamic>>>? _tabs;
  String? _forUrl;

  void _load(AppState app) {
    final t = app.tracker;
    _forUrl = '${app.trackerUrl}|${app.profileId}';
    _tabs = t == null ? Future.value(const []) : t.browseTabs();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);
    if (!app.trackerFeatures.contains('browse')) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(app.tracker == null ? 'Connect your server in Settings to browse.' : 'Update your server to use Browse.',
              textAlign: TextAlign.center),
        ),
      );
    }
    if (_tabs == null || _forUrl != '${app.trackerUrl}|${app.profileId}') _load(app);
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _tabs,
      builder: (context, snap) {
        if (snap.hasError) {
          return Center(
            child: TextButton(
              onPressed: () => setState(() => _load(app)),
              child: Text('Couldn\'t load Browse: ${snap.error}  (tap to retry)'),
            ),
          );
        }
        final tabs = snap.data;
        if (tabs == null) return const Center(child: CircularProgressIndicator());
        return DefaultTabController(
          length: tabs.length,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
              child: Row(children: [
                Expanded(child: Text('Browse', style: theme.textTheme.headlineMedium)),
                const SurpriseButton(),
              ]),
            ),
            TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: [for (final t in tabs) Tab(text: '${t['name']}')],
            ),
            Expanded(
              child: TabBarView(children: [for (final t in tabs) _BrowseTab(tab: t)]),
            ),
          ]),
        );
      },
    );
  }
}

class _BrowseTab extends StatefulWidget {
  final Map<String, dynamic> tab;
  const _BrowseTab({required this.tab});

  @override
  State<_BrowseTab> createState() => _BrowseTabState();
}

class _BrowseTabState extends State<_BrowseTab> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final rows = (widget.tab['rows'] as List? ?? const []).cast<Map>();
    if (widget.tab['needs_tmdb'] == true) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Streaming service tabs use TMDB to know what\'s on each service.\n'
            'Add your free TMDB key in Settings → Connected services.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 32),
      itemCount: rows.length,
      itemBuilder: (_, i) => _BrowseRow(
        tab: '${widget.tab['key']}',
        tabName: '${widget.tab['name']}',
        row: '${rows[i]['key']}',
        title: '${rows[i]['title']}',
      ),
    );
  }
}

class _BrowseRow extends StatefulWidget {
  final String tab, tabName, row, title;
  const _BrowseRow({required this.tab, required this.tabName, required this.row, required this.title});

  @override
  State<_BrowseRow> createState() => _BrowseRowState();
}

class _BrowseRowState extends State<_BrowseRow> {
  List<BrowseItem>? _items;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final t = context.read<AppState>().tracker;
    if (t == null) return;
    try {
      final (items, _) = await t.browseRow(widget.tab, widget.row);
      if (mounted) setState(() => _items = items.map(BrowseItem.fromJson).toList());
    } catch (e) {
      if (mounted) setState(() => _error = '$e'.replaceFirst('Exception: ', ''));
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final items = _items == null ? const <BrowseItem>[] : _visible(app, _items!);
    if (_items != null && items.isEmpty && _error == null) return const SizedBox();
    return PosterRow(
      title: widget.title,
      loading: _items == null && _error == null,
      error: _error,
      onSeeAll: _items == null
          ? null
          : () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => BrowseGridScreen(
                  tab: widget.tab, row: widget.row, title: '${widget.tabName} · ${widget.title}'))),
      children: [
        for (final item in items)
          Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: _poster(context, item)),
      ],
    );
  }
}

/// "See all": the whole row as a grid that keeps loading as you scroll.
class BrowseGridScreen extends StatefulWidget {
  final String tab, row, title;
  const BrowseGridScreen({super.key, required this.tab, required this.row, required this.title});

  @override
  State<BrowseGridScreen> createState() => _BrowseGridScreenState();
}

class _BrowseGridScreenState extends State<BrowseGridScreen> {
  final _scroll = ScrollController();
  final List<BrowseItem> _items = [];
  final Set<String> _seen = {};
  int _page = 0;
  bool _loading = false, _done = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 800) _more();
    });
    _more();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _more() async {
    if (_loading || _done) return;
    final t = context.read<AppState>().tracker;
    if (t == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final (items, more) = await t.browseRow(widget.tab, widget.row, page: _page + 1);
      _page++;
      _items.addAll(items.map(BrowseItem.fromJson).where((i) => _seen.add(i.id)));
      if (!more || items.isEmpty) _done = true;
    } catch (e) {
      _error = '$e'.replaceFirst('Exception: ', '');
    }
    if (!mounted) return;
    setState(() => _loading = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients && _scroll.position.maxScrollExtent == 0) _more();
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final visible = _visible(app, _items);
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: CustomScrollView(controller: _scroll, slivers: [
        SliverPadding(
          padding: const EdgeInsets.all(20),
          sliver: SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 170, childAspectRatio: 0.52),
            itemCount: visible.length,
            itemBuilder: (context, i) => _poster(context, visible[i]),
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 32),
            child: Center(
              child: _loading
                  ? const CircularProgressIndicator()
                  : _error != null
                      ? TextButton(onPressed: _more, child: Text('$_error  (tap to retry)'))
                      : visible.isEmpty && _done
                          ? const Text('Nothing here.')
                          : const SizedBox(),
            ),
          ),
        ),
      ]),
    );
  }
}
