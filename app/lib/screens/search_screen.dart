import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models.dart';
import '../nav.dart';
import '../device.dart';
import '../settings.dart';
import '../widgets/media_menu.dart';
import '../widgets/poster.dart';
import 'browse_screen.dart';

enum _Kind { all, movies, shows, anime }

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _query = TextEditingController();
  final _focus = FocusNode();
  List<(Manifest, CatalogDecl, Future<List<MetaPreview>>)> _results = [];
  /// Results from your server (TMDB + AniList), so search works without a
  /// search addon.
  Future<Map<String, dynamic>>? _server;
  String _searched = '';
  _Kind _kind = _Kind.all;
  Timer? _debounce;

  Future<bool>? _canListen;

  @override
  void initState() {
    super.initState();
    _canListen = Device.canListen();
    searchRequest.addListener(_external);
    WidgetsBinding.instance.addPostFrameCallback((_) => _external());
  }

  /// A search sent from voice or from a phone.
  void _external() {
    final q = searchRequest.value;
    if (q == null || !mounted) return;
    searchRequest.value = null;
    _query.text = q;
    setState(() {});
    _search(context.read<AppState>(), remember: true);
  }

  Future<void> _voice() async {
    final heard = await Device.listen();
    if (heard == null || heard.trim().isEmpty || !mounted) return;
    _query.text = heard.trim();
    setState(() {});
    _search(context.read<AppState>(), remember: true);
  }

  @override
  void dispose() {
    searchRequest.removeListener(_external);
    _debounce?.cancel();
    _query.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool _isAnime(CatalogDecl c) =>
      c.type == 'anime' || '${c.name} ${c.id}'.toLowerCase().contains('anime');

  bool _fits(CatalogDecl c) => switch (_kind) {
        _Kind.all => true,
        _Kind.movies => c.type == 'movie' && !_isAnime(c),
        _Kind.shows => c.type == 'series' && !_isAnime(c),
        _Kind.anime => _isAnime(c),
      };

  void _search(AppState app, {bool remember = false}) {
    _debounce?.cancel();
    final q = _query.text.trim();
    if (q.isEmpty) {
      setState(() {
        _results = [];
        _server = null;
        _searched = '';
      });
      return;
    }
    if (remember) app.addRecentSearch(q);
    if (q == _searched && (_results.isNotEmpty || _server != null)) return;
    final t = app.tracker;
    final server = t != null && app.trackerFeatures.contains('server-search') ? t.search(q) : null;
    setState(() {
      _searched = q;
      _server = server;
      // Your addons' search is only the backup for when the server can't.
      _results = server == null ? _addonSearches(app, q) : [];
    });
    server?.then((data) {
      final empty = ['movies', 'shows', 'anime'].every((k) => (data[k] as List? ?? const []).isEmpty);
      if (data['problem'] != null && empty) _fallBack(app, q);
    }, onError: (_) => _fallBack(app, q));
  }

  List<(Manifest, CatalogDecl, Future<List<MetaPreview>>)> _addonSearches(AppState app, String q) => [
        for (final m in app.manifests)
          for (final c in m.catalogs.where((c) => c.supportsExtra('search')))
            (m, c, app.addons.catalog(m, c, search: q)),
      ];

  void _fallBack(AppState app, String q) {
    if (!mounted || q != _searched || _results.isNotEmpty) return;
    setState(() => _results = _addonSearches(app, q));
  }

  /// Results appear as you type, after a short pause.
  void _onChanged(AppState app, String text) {
    _debounce?.cancel();
    if (text.trim().isEmpty) return _search(app);
    if (text.trim().length < 3) return;
    _debounce = Timer(const Duration(milliseconds: 600), () => _search(app));
  }

  void _useRecent(AppState app, String q) {
    _query.text = q;
    _query.selection = TextSelection.collapsed(offset: q.length);
    _search(app, remember: true);
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);
    final shown = _results.where((r) => _fits(r.$2)).toList();

    return ListView(
      padding: const EdgeInsets.only(bottom: 32),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
          child: TextField(
            controller: _query,
            focusNode: _focus,
            autofocus: true,
            decoration: InputDecoration(
              hintText: 'Search movies, shows and anime',
              prefixIcon: const Icon(Icons.search),
              border: const OutlineInputBorder(),
              suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
                if (_query.text.isNotEmpty)
                  IconButton(
                    tooltip: 'Clear',
                    icon: const Icon(Icons.close),
                    onPressed: () {
                      _query.clear();
                      _search(app);
                      _focus.requestFocus();
                    },
                  ),
                FutureBuilder<bool>(
                  future: _canListen,
                  builder: (context, snap) => snap.data == true
                      ? IconButton(tooltip: 'Search by voice', icon: const Icon(Icons.mic), onPressed: _voice)
                      : const SizedBox.shrink(),
                ),
              ]),
            ),
            onChanged: (t) {
              setState(() {}); // show/hide the clear button
              _onChanged(app, t);
            },
            onSubmitted: (_) => _search(app, remember: true),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: Wrap(spacing: 8, children: [
            for (final k in _Kind.values)
              ChoiceChip(
                label: Text(switch (k) {
                  _Kind.all => 'All',
                  _Kind.movies => 'Movies',
                  _Kind.shows => 'Shows',
                  _Kind.anime => 'Anime',
                }),
                selected: _kind == k,
                onSelected: (_) => setState(() => _kind = k),
              ),
          ]),
        ),
        if (_searched.isEmpty && app.recentSearches.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
            child: Row(children: [
              Text('Recent searches', style: theme.textTheme.titleMedium),
              const Spacer(),
              TextButton(onPressed: () => app.removeRecentSearch(''), child: const Text('Clear all')),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              for (final r in app.recentSearches)
                InputChip(
                  avatar: const Icon(Icons.history, size: 18),
                  label: Text(r),
                  onPressed: () => _useRecent(app, r),
                  onDeleted: () => app.removeRecentSearch(r),
                ),
            ]),
          ),
        ],
        if (_server != null) _serverRows(app, theme),
        if (_searched.isNotEmpty && shown.isEmpty && _server == null)
          const Padding(
            padding: EdgeInsets.all(32),
            child: Center(child: Text('None of your addons can search this type.')),
          ),
        if (_server != null && shown.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
            child: Text('From your addons', style: theme.textTheme.titleMedium?.copyWith(color: theme.hintColor)),
          ),
        for (final (m, c, future) in shown)
          FutureBuilder<List<MetaPreview>>(
            key: ValueKey('$_searched|${m.transportUrl}|${c.type}|${c.id}'),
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
                      metaId: item.id,
                      title: item.name,
                      subtitle: item.releaseInfo,
                      imageUrl: item.poster,
                      onTap: () {
                        app.addRecentSearch(_searched);
                        openDetails(context, item.type, item.id);
                      },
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

  /// Movies / Shows / Anime from your server, filtered by the chips.
  Widget _serverRows(AppState app, ThemeData theme) {
    return FutureBuilder<Map<String, dynamic>>(
      key: ValueKey('server|$_searched'),
      future: _server,
      builder: (context, snap) {
        if (snap.hasError) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
            child: Text('Your server couldn\'t search: ${'${snap.error}'.replaceFirst('Exception: ', '')}',
                style: TextStyle(color: theme.colorScheme.error)),
          );
        }
        final data = snap.data;
        List<BrowseItem> items(String key) => visibleBrowseItems(
            app, [for (final m in (data?[key] as List? ?? const [])) BrowseItem.fromJson(Map<String, dynamic>.from(m as Map))]);
        final sections = <(String, String)>[
          if (_kind == _Kind.all || _kind == _Kind.movies) ('movies', 'Movies'),
          if (_kind == _Kind.all || _kind == _Kind.shows) ('shows', 'Shows'),
          if (_kind == _Kind.all || _kind == _Kind.anime) ('anime', 'Anime'),
        ];
        final problem = data?['problem'] as String?;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final (key, title) in sections)
            if (data == null || items(key).isNotEmpty)
              PosterRow(
                title: title,
                loading: data == null,
                children: [
                  for (final item in items(key))
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: GestureDetector(
                        onTapDown: (_) => app.addRecentSearch(_searched),
                        child: browsePoster(context, item),
                      ),
                    ),
                ],
              ),
          if (problem != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Text(problem, style: theme.textTheme.bodySmall?.copyWith(color: Colors.amber)),
            ),
        ]);
      },
    );
  }
}
