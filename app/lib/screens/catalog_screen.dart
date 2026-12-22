import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models.dart';
import '../nav.dart';
import '../settings.dart';
import '../widgets/media_menu.dart';
import '../widgets/poster.dart';

/// Every item in one addon catalog, loading more pages as you scroll.
class CatalogScreen extends StatefulWidget {
  final Manifest addon;
  final CatalogDecl catalog;
  final String title;
  const CatalogScreen(
      {super.key, required this.addon, required this.catalog, required this.title});

  @override
  State<CatalogScreen> createState() => _CatalogScreenState();
}

class _CatalogScreenState extends State<CatalogScreen> {
  late final AppState app;
  final _scroll = ScrollController();
  final List<MetaPreview> _items = [];
  final Set<String> _seen = {};
  bool _loading = false;
  bool _done = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    app = context.read<AppState>();
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 800) _loadMore();
    });
    _loadMore();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadMore() async {
    if (_loading || _done) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await app.addons.catalog(widget.addon, widget.catalog, skip: _items.length);
      final fresh = page.where((m) => _seen.add('${m.type}:${m.id}')).toList();
      _items.addAll(fresh);
      // Stop when the addon has nothing new or can't page at all.
      if (fresh.isEmpty || !widget.catalog.supportsExtra('skip')) _done = true;
    } catch (e) {
      _error = 'Couldn\'t load more: $e';
    }
    if (!mounted) return;
    setState(() => _loading = false);
    // A short first page may not fill the screen; keep going if so.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients && _scroll.position.maxScrollExtent == 0) _loadMore();
    });
  }

  @override
  Widget build(BuildContext context) {
    final hidden = context.select<AppState, int>((a) => a.hiddenTitles.length);
    final visible = hidden == 0
        ? _items
        : _items.where((i) => !app.hiddenTitles.containsKey(i.id)).toList();
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: CustomScrollView(
        controller: _scroll,
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.all(20),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 170,
                childAspectRatio: 0.52,
              ),
              itemCount: visible.length,
              itemBuilder: (context, i) {
                final item = visible[i];
                return PosterCard(
                  metaId: item.id,
                  title: item.name,
                  subtitle: item.releaseInfo,
                  imageUrl: item.poster,
                  onTap: () => openDetails(context, item.type, item.id),
                    onMenu: (pos) => showMediaMenu(context, pos,
                        MediaRef(type: item.type, metaId: item.id, name: item.name, poster: item.poster, genres: item.genres)),
                );
              },
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 32),
              child: Center(
                child: _loading
                    ? const CircularProgressIndicator()
                    : _error != null
                        ? TextButton(onPressed: _loadMore, child: Text('$_error  (tap to retry)'))
                        : _items.isEmpty && _done
                            ? const Text('Nothing here.')
                            : const SizedBox(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
