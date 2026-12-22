import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../device.dart';
import '../home_rows.dart';
import '../lists.dart';
import '../settings.dart';
import '../theme.dart';
import '../wake.dart';
import '../widgets/list_dialogs.dart';
import '../widgets/poster.dart';
import 'browse_screen.dart';

String _why(Object e) => '$e'.replaceFirst('Exception: ', '');

List<BrowseItem> _items(dynamic raw) =>
    [for (final m in (raw as List? ?? const [])) BrowseItem.fromJson(Map<String, dynamic>.from(m as Map))];

const _grid = SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 170, childAspectRatio: 0.52);

void _openList(BuildContext context, UserList l) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => ListScreen(id: l.id, name: l.name)));

// ---------------------------------------------------------------- all lists

/// Library > My lists.
class ListsScreen extends StatefulWidget {
  const ListsScreen({super.key});

  @override
  State<ListsScreen> createState() => _ListsScreenState();
}

class _ListsScreenState extends State<ListsScreen> {
  @override
  void initState() {
    super.initState();
    context.read<AppState>().refreshLists();
  }

  void _new() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NewListScreen()));

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final lists = app.lists;
    return Scaffold(
      appBar: AppBar(title: const Text('My lists'), actions: [
        FilledButton.icon(
          autofocus: Device.isTv,
          onPressed: _new,
          icon: const Icon(Icons.add),
          label: const Text('New list'),
        ),
        const SizedBox(width: 16),
      ]),
      body: lists.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                  'No lists yet.\n\nTap New list and type a category like "time travel anime" or "heist shows", '
                  'or add titles one by one with "Add to list" in a poster\'s menu.',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : GridView.builder(
              padding: const EdgeInsets.all(20),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 240, mainAxisExtent: 260, crossAxisSpacing: 12, mainAxisSpacing: 12),
              itemCount: lists.length,
              itemBuilder: (context, i) => _ListCard(list: lists[i], plain: app.kidsMode),
            ),
    );
  }
}

class _ListCard extends StatefulWidget {
  final UserList list;

  /// Kids profiles: no covers or count here (the list's page shows only what
  /// suits them).
  final bool plain;
  const _ListCard({required this.list, required this.plain});

  @override
  State<_ListCard> createState() => _ListCardState();
}

class _ListCardState extends State<_ListCard> {
  bool _focused = false;

  Widget _cover(String url) => Image.network(url,
      fit: BoxFit.cover, cacheWidth: 240, errorBuilder: (context, error, stack) => const SizedBox());

  @override
  Widget build(BuildContext context) {
    final l = widget.list;
    final theme = Theme.of(context);
    final covers = widget.plain ? const <String>[] : l.posters;
    final app = context.watch<AppState>();
    return InkWell(
      onTap: () => _openList(context, l),
      onFocusChange: (f) => setState(() => _focused = f),
      borderRadius: BorderRadius.circular(12),
      focusColor: Colors.transparent,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Container(
            foregroundDecoration: _focused
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Sp.amber, width: Device.isTv ? 4 : 3))
                : null,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Container(
                color: Sp.inkHigh,
                width: double.infinity,
                child: covers.isEmpty
                    ? const Icon(Icons.playlist_play, size: 56, color: Sp.muted)
                    : Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        for (final p in covers.take(3)) Expanded(child: _cover(p)),
                      ]),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(l.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
        Text(
          [
            if (!widget.plain) l.count == 1 ? '1 title' : '${l.count} titles',
            if (l.auto) 'adds new ones',
            if (isOnHome(app, l)) 'on Home',
          ].join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(color: Sp.muted),
        ),
      ]),
    );
  }
}

// ---------------------------------------------------------------- new list

/// Type a category, take out what doesn't belong, save.
class NewListScreen extends StatefulWidget {
  const NewListScreen({super.key});

  @override
  State<NewListScreen> createState() => _NewListScreenState();
}

class _NewListScreenState extends State<NewListScreen> {
  static const _ideas = [
    'Time travel anime', 'Heist shows', 'Halloween movies', 'Isekai anime', 'Superhero shows',
    '80s action movies', 'Christmas movies', 'True crime shows', 'Zombie movies', 'Cooking anime',
  ];

  final _text = TextEditingController();
  late final Future<bool> _canListen = Device.canListen();
  String _query = '';
  Map<String, List<BrowseItem>>? _found;
  List<String> _matched = const [], _missed = const [];
  String? _problem, _error;
  bool _loading = false, _saving = false;
  String _kind = 'all';
  final Set<String> _off = {};

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _find([String? text]) async {
    if (text != null) _text.text = text;
    final q = _text.text.trim();
    if (q.length < 2 || _loading) return;
    final t = context.read<AppState>().tracker;
    if (t == null) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await t.findCategory(q);
      if (!mounted) return;
      setState(() {
        _query = q;
        _found = {for (final k in const ['movies', 'shows', 'anime']) k: _items(r[k])};
        _matched = [for (final w in (r['matched'] as List? ?? const [])) '$w'];
        _missed = [for (final w in (r['missed'] as List? ?? const [])) '$w'];
        _problem = r['problem'] as String?;
        _kind = 'all';
        _off.clear();
      });
    } catch (e) {
      if (mounted) setState(() => _error = _why(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _voice() async {
    final heard = await Device.listen();
    if (heard != null && heard.trim().isNotEmpty && mounted) await _find(heard.trim());
  }

  Map<String, List<BrowseItem>> _visible(AppState app) =>
      {for (final e in (_found ?? const <String, List<BrowseItem>>{}).entries) e.key: visibleBrowseItems(app, e.value)};

  /// What's on screen: one kind, or a mix that takes turns.
  List<BrowseItem> _shown(Map<String, List<BrowseItem>> found) =>
      _kind == 'all' ? takeTurns(found.values.toList()) : (found[_kind] ?? const []);

  Future<void> _empty(AppState app) async {
    final name = await askListName(context);
    if (name == null || !mounted) return;
    await _create(app, {'name': name});
  }

  Future<void> _save(AppState app, List<BrowseItem> shown) async {
    final picked = shown.where((i) => !_off.contains(i.id)).toList();
    final opts = await showDialog<_SaveOptions>(
        context: context, builder: (_) => _SaveDialog(name: listNameFor(_query), count: picked.length));
    if (opts == null || !mounted) return;
    await _create(app, {
      'name': opts.name,
      'query': _query,
      'kind': _kind,
      'auto': opts.auto,
      'items': [for (final i in picked) i.toListItem()],
      'skip': [for (final i in shown) if (_off.contains(i.id)) i.toListItem()],
    }, onHome: opts.onHome);
  }

  Future<void> _create(AppState app, Map<String, dynamic> body, {bool onHome = false}) async {
    setState(() => _saving = true);
    final nav = Navigator.of(context);
    try {
      final made = UserList.fromJson(await app.tracker!.createList(body));
      if (onHome) await setListOnHome(app, made, true);
      await app.refreshLists();
      if (!mounted) return;
      nav.pushReplacement(MaterialPageRoute(builder: (_) => ListScreen(id: made.id, name: made.name)));
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Couldn\'t save the list: ${_why(e)}')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);
    final found = _visible(app);
    final kinds = [for (final e in found.entries) if (e.value.isNotEmpty) e.key];
    final shown = _shown(found);
    final picked = shown.where((i) => !_off.contains(i.id)).length;
    return Scaffold(
      appBar: AppBar(title: const Text('New list'), actions: [
        if (_found == null)
          TextButton(onPressed: _saving ? null : () => _empty(app), child: const Text('Start with an empty list'))
        else
          FilledButton.icon(
            onPressed: picked == 0 || _saving || _loading ? null : () => _save(app, shown),
            icon: const Icon(Icons.check),
            label: Text('Save $picked'),
          ),
        const SizedBox(width: 16),
      ]),
      body: CustomScrollView(slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(
                controller: _text,
                autofocus: true,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: 'Type a category, like "time travel anime"',
                  prefixIcon: const Icon(Icons.auto_awesome),
                  border: const OutlineInputBorder(),
                  suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
                    FutureBuilder<bool>(
                      future: _canListen,
                      builder: (context, snap) => snap.data == true
                          ? IconButton(tooltip: 'Say it', icon: const Icon(Icons.mic), onPressed: _voice)
                          : const SizedBox.shrink(),
                    ),
                    IconButton(tooltip: 'Find titles', icon: const Icon(Icons.search), onPressed: () => _find()),
                  ]),
                ),
                onSubmitted: (_) => _find(),
              ),
              const SizedBox(height: 12),
              if (_found == null && !_loading) ...[
                Text('Themes, genres, decades and languages work, and you can mix them.',
                    style: theme.textTheme.bodyMedium?.copyWith(color: Sp.muted)),
                const SizedBox(height: 12),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final idea in _ideas) ActionChip(label: Text(idea), onPressed: () => _find(idea)),
                ]),
              ],
              if (_error != null) Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              if (_found != null && !_loading) ...[
                if (kinds.length > 1)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Wrap(spacing: 8, runSpacing: 8, children: [
                      for (final k in ['all', ...kinds])
                        ChoiceChip(
                          label: Text(switch (k) {
                            'movies' => 'Movies ${found[k]!.length}',
                            'shows' => 'Shows ${found[k]!.length}',
                            'anime' => 'Anime ${found[k]!.length}',
                            _ => 'All',
                          }),
                          selected: _kind == k,
                          onSelected: (_) => setState(() => _kind = k),
                        ),
                    ]),
                  ),
                if (shown.isNotEmpty)
                  Row(children: [
                    Expanded(
                      child: Text('$picked of ${shown.length} picked. Tap a title to leave it out.',
                          style: theme.textTheme.bodyMedium),
                    ),
                    TextButton(
                      onPressed: () => setState(() =>
                          picked == 0 ? _off.removeAll(shown.map((i) => i.id)) : _off.addAll(shown.map((i) => i.id))),
                      child: Text(picked == 0 ? 'Pick all' : 'Pick none'),
                    ),
                  ])
                else if (_problem == null)
                  Text(
                      _matched.isEmpty && _missed.isNotEmpty
                          ? 'No titles are tagged "${_missed.join(' ')}". Try a simpler theme, like "heist" or "revenge".'
                          : 'Nothing matches all of that. Try fewer words.',
                      style: theme.textTheme.bodyLarge),
                if (shown.isNotEmpty && _missed.isNotEmpty)
                  Text('Not used, because no titles are tagged that way: ${_missed.join(', ')}',
                      style: theme.textTheme.bodySmall?.copyWith(color: Sp.amber)),
                if (_problem != null)
                  Text(_problem!, style: theme.textTheme.bodySmall?.copyWith(color: Sp.amber)),
              ],
            ]),
          ),
        ),
        if (_loading)
          const SliverToBoxAdapter(
              child: Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())))
        else
          SliverPadding(
            padding: const EdgeInsets.all(20),
            sliver: SliverGrid.builder(
              gridDelegate: _grid,
              itemCount: shown.length,
              itemBuilder: (context, i) => _PickPoster(
                item: shown[i],
                on: !_off.contains(shown[i].id),
                onTap: () => setState(() => _off.remove(shown[i].id) ? null : _off.add(shown[i].id)),
              ),
            ),
          ),
      ]),
    );
  }
}

/// A poster you tick or untick.
class _PickPoster extends StatelessWidget {
  final BrowseItem item;
  final bool on;
  final VoidCallback onTap;
  const _PickPoster({required this.item, required this.on, required this.onTap});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) => Stack(fit: StackFit.expand, children: [
          Opacity(
            opacity: on ? 1 : 0.35,
            child: PosterCard(
              metaId: item.bestId(context.read<AppState>()),
              title: item.name,
              subtitle: item.year.isEmpty ? null : item.year,
              imageUrl: item.poster,
              onTap: onTap,
            ),
          ),
          // Bottom right of the poster, clear of the badges in its corners.
          Positioned(
            right: 10,
            top: (box.maxWidth - 8) * 1.5 - 30,
            child: IgnorePointer(
              child: Container(
                decoration: const BoxDecoration(color: Colors.black87, shape: BoxShape.circle),
                child: Icon(on ? Icons.check_circle : Icons.circle_outlined,
                    size: 28, color: on ? Sp.amber : Sp.cream, semanticLabel: on ? 'Picked' : 'Left out'),
              ),
            ),
          ),
        ]),
      );
}

class _SaveOptions {
  final String name;
  final bool auto, onHome;
  const _SaveOptions(this.name, this.auto, this.onHome);
}

class _SaveDialog extends StatefulWidget {
  final String name;
  final int count;
  const _SaveDialog({required this.name, required this.count});

  @override
  State<_SaveDialog> createState() => _SaveDialogState();
}

class _SaveDialogState extends State<_SaveDialog> {
  late final _name = TextEditingController(text: widget.name);
  bool _auto = true, _home = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _done() {
    final n = _name.text.trim();
    if (n.isNotEmpty) Navigator.pop(context, _SaveOptions(n, _auto, _home));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Save list'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: _name,
                maxLength: 80,
                decoration: const InputDecoration(labelText: 'Name'),
                onSubmitted: (_) => _done(),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Add new matches by itself'),
                subtitle: const Text('Your server looks once a day. Titles you leave out stay out. '
                    'Off: the list stays as it is.'),
                value: _auto,
                onChanged: (v) => setState(() => _auto = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Show on Home'),
                value: _home,
                onChanged: (v) => setState(() => _home = v),
              ),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
              autofocus: true,
              onPressed: _done,
              child: Text(widget.count == 1 ? 'Save 1 title' : 'Save ${widget.count} titles')),
        ],
      );
}

// ---------------------------------------------------------------- one list

class ListScreen extends StatefulWidget {
  final int id;
  final String name;
  const ListScreen({super.key, required this.id, required this.name});

  @override
  State<ListScreen> createState() => _ListScreenState();
}

class _ListScreenState extends State<ListScreen> {
  late final AppState app = context.read<AppState>();
  UserList? _list;
  List<BrowseItem>? _titles;
  String? _error;
  bool _editing = false, _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final m = await app.tracker!.list(widget.id);
      if (!mounted) return;
      setState(() {
        _error = m == null ? 'That list was deleted' : null;
        if (m != null) {
          _list = UserList.fromJson(m);
          _titles = _items(m['items']);
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = _why(e));
    }
  }

  void _toast(String text, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), action: action));
  }

  /// Runs a change, then shows the list as the server has it now.
  Future<bool> _change(Future<void> Function() what) async {
    if (_busy) return false;
    setState(() => _busy = true);
    try {
      await what();
      await _load();
      await app.refreshLists();
      return true;
    } catch (e) {
      _toast('Couldn\'t do that: ${_why(e)}');
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(BrowseItem item) async {
    // Gone from the page right away; the server follows.
    setState(() => _titles = _titles?.where((i) => i.id != item.id).toList());
    try {
      await app.tracker!.removeFromList(widget.id, item.id);
      _toast('Took ${item.name} off the list',
          action: SnackBarAction(
              label: 'Undo', onPressed: () => _change(() => app.tracker!.addToList(widget.id, item.toListItem()))));
      await app.refreshLists();
    } catch (e) {
      _toast('Couldn\'t take it off: ${_why(e)}');
      await _load();
    }
  }

  Future<void> _menu(String choice) async {
    final l = _list;
    if (l == null) return;
    switch (choice) {
      case 'rename':
        final name = await askListName(context, title: 'Rename list', name: l.name, ok: 'Rename');
        if (name != null) await _change(() => app.tracker!.updateList(l.id, name: name));
      case 'auto':
        await _change(() => app.tracker!.updateList(l.id, auto: !l.auto));
      case 'check':
        var added = 0;
        if (await _change(() async => added = await app.tracker!.checkList(l.id))) {
          _toast(added == 0 ? 'No new matches' : added == 1 ? 'Added 1 new title' : 'Added $added new titles');
        }
      case 'delete':
        final sure = await showDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
            title: Text('Delete ${l.name}?'),
            content: const Text('Only the list goes. Your library and what you\'ve watched stay.'),
            actions: [
              TextButton(autofocus: true, onPressed: () => Navigator.pop(d, false), child: const Text('Keep it')),
              FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Delete')),
            ],
          ),
        );
        if (sure != true || !mounted) return;
        final nav = Navigator.of(context);
        try {
          await app.tracker!.deleteList(l.id);
          await app.refreshLists();
          if (mounted) nav.pop();
        } catch (e) {
          _toast('Couldn\'t delete it: ${_why(e)}');
        }
    }
  }

  PopupMenuItem<String> _item(String value, IconData icon, String label) => PopupMenuItem(
      value: value, child: Row(children: [Icon(icon, size: 20), const SizedBox(width: 12), Text(label)]));

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);
    final l = _list;
    final titles = visibleBrowseItems(app, _titles ?? const []);
    final onHome = l != null && isOnHome(app, l);
    return Scaffold(
      appBar: AppBar(title: Text(l?.name ?? widget.name), actions: [
        if (l != null) ...[
          IconButton(
            tooltip: onHome ? 'Take off Home' : 'Show on Home',
            icon: Icon(onHome ? Icons.push_pin : Icons.push_pin_outlined, color: onHome ? Sp.amber : null),
            onPressed: _busy
                ? null
                : () async {
                    if (await _change(() => setListOnHome(app, l, !onHome))) {
                      _toast(onHome ? 'Taken off Home' : 'On Home now. Move it with Customize there.');
                    }
                  },
          ),
          IconButton(
            tooltip: _editing ? 'Done' : 'Take titles off',
            icon: Icon(_editing ? Icons.check : Icons.edit_outlined, color: _editing ? Sp.amber : null),
            onPressed: () => setState(() => _editing = !_editing),
          ),
          PopupMenuButton<String>(
            tooltip: 'More',
            enabled: !_busy,
            onSelected: _menu,
            itemBuilder: (_) => [
              if (l.query.isNotEmpty) ...[
                _item('check', Icons.refresh, 'Look for new matches now'),
                _item('auto', l.auto ? Icons.lock_outline : Icons.autorenew,
                    l.auto ? 'Stop adding new matches' : 'Add new matches by itself'),
              ],
              _item('rename', Icons.drive_file_rename_outline, 'Rename'),
              _item('delete', Icons.delete_outline, 'Delete list'),
            ],
          ),
        ],
        const SizedBox(width: 8),
      ]),
      body: _error != null && _titles == null
          ? ServerDownCard(error: _error, onRetry: _load)
          : _titles == null
              ? const Center(child: CircularProgressIndicator())
              : CustomScrollView(slivers: [
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        if (_busy) const LinearProgressIndicator(),
                        Text(
                          _editing
                              ? 'Tap a title to take it off.'
                              : [
                                  titles.length == 1 ? '1 title' : '${titles.length} titles',
                                  if (l != null && l.query.isNotEmpty) 'from "${l.query}"',
                                  if (l != null && l.query.isNotEmpty)
                                    l.auto ? 'adds new matches by itself' : 'stays as it is',
                                ].join(' · '),
                          style: theme.textTheme.bodyMedium?.copyWith(color: _editing ? Sp.amber : Sp.muted),
                        ),
                        if (titles.isEmpty)
                          const Padding(
                            padding: EdgeInsets.all(40),
                            child: Text('Nothing on this list yet. Use "Add to list" in a poster\'s menu or on a title\'s page.',
                                textAlign: TextAlign.center),
                          ),
                      ]),
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.all(20),
                    sliver: SliverGrid.builder(
                      gridDelegate: _grid,
                      itemCount: titles.length,
                      itemBuilder: (context, i) {
                        final item = titles[i];
                        if (!_editing) return browsePoster(context, item, onRemoveFromList: () => _remove(item));
                        return PosterCard(
                          title: item.name,
                          subtitle: item.year.isEmpty ? null : item.year,
                          imageUrl: item.poster,
                          tag: 'Take off',
                          onTap: () => _remove(item),
                        );
                      },
                    ),
                  ),
                ]),
    );
  }
}

// ---------------------------------------------------------------- Home

/// A pinned list as a row on Home.
class UserListRow extends StatefulWidget {
  final UserList list;
  const UserListRow({super.key, required this.list});

  @override
  State<UserListRow> createState() => _UserListRowState();
}

class _UserListRowState extends State<UserListRow> {
  // Kept between rebuilds of Home, so rows don't flash; one per list.
  static final Map<String, (String, List<BrowseItem>)> _kept = {};
  String? _asked;
  String? _error;

  String _key(AppState app) => '${app.trackerUrl}|${app.profileId}|${widget.list.id}';

  Future<void> _load(AppState app) async {
    final key = _key(app), version = widget.list.version;
    try {
      final m = await app.tracker?.list(widget.list.id);
      if (m != null) _kept[key] = (version, _items(m['items']));
      if (mounted) setState(() => _error = null);
    } catch (_) {
      if (mounted) setState(() => _error = 'Couldn\'t load this list');
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final l = widget.list;
    final kept = _kept[_key(app)];
    // Loaded again only when the list changed (or, after an error, when Home
    // refreshes).
    final want = '${_key(app)}|${l.version}|${app.historyVersion}';
    if (kept?.$1 != l.version && _asked != want) {
      _asked = want;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load(app);
      });
    }
    final items = kept == null ? const <BrowseItem>[] : visibleBrowseItems(app, kept.$2);
    if (kept != null && items.isEmpty) return const SizedBox();
    return PosterRow(
      title: l.name,
      loading: kept == null && _error == null,
      error: kept == null ? _error : null,
      onSeeAll: () => _openList(context, l),
      children: [for (final i in items.take(40)) browsePoster(context, i)],
    );
  }
}
