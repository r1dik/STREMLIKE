import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../lists.dart';
import '../settings.dart';

String _why(Object e) => '$e'.replaceFirst('Exception: ', '');

/// Asks for a list's name; null if cancelled.
Future<String?> askListName(BuildContext context, {String title = 'New list', String name = '', String ok = 'Create'}) =>
    showDialog<String>(context: context, builder: (_) => _NameDialog(title: title, name: name, ok: ok));

class _NameDialog extends StatefulWidget {
  final String title, name, ok;
  const _NameDialog({required this.title, required this.name, required this.ok});

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.name);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _done() {
    final n = _name.text.trim();
    if (n.isNotEmpty) Navigator.pop(context, n);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: TextField(
          controller: _name,
          autofocus: true,
          maxLength: 80,
          decoration: const InputDecoration(labelText: 'Name', hintText: 'Halloween movies'),
          onSubmitted: (_) => _done(),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: _done, child: Text(widget.ok)),
        ],
      );
}

/// "Add to list": tick the lists a title should be on, or start a new one.
Future<void> showAddToList(BuildContext context,
        {required String id, required String type, required String name, String? poster, List<String> genres = const []}) =>
    showDialog<void>(
      context: context,
      builder: (_) => _AddToListDialog(item: {
        'id': id,
        'type': type,
        'name': name,
        if (poster != null) 'poster': poster,
        'genres': genres.take(20).toList(),
      }),
    );

class _AddToListDialog extends StatefulWidget {
  final Map<String, dynamic> item;
  const _AddToListDialog({required this.item});

  @override
  State<_AddToListDialog> createState() => _AddToListDialogState();
}

class _AddToListDialogState extends State<_AddToListDialog> {
  late final AppState app = context.read<AppState>();
  List<UserList>? _lists;
  final Map<int, bool> _on = {};
  final Set<int> _busy = {};
  String? _error;

  String get _id => '${widget.item['id']}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final got = await app.tracker!.lists(has: _id);
      if (!mounted) return;
      setState(() {
        _lists = [for (final l in got) UserList.fromJson(l)];
        for (final l in _lists!) {
          _on[l.id] = l.has;
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = _why(e));
    }
  }

  Future<void> _set(UserList l, bool on) async {
    if (!_busy.add(l.id)) return;
    setState(() {
      _on[l.id] = on;
      _error = null;
    });
    try {
      on ? await app.tracker!.addToList(l.id, widget.item) : await app.tracker!.removeFromList(l.id, _id);
      app.refreshLists();
    } catch (e) {
      if (mounted) {
        setState(() {
          _on[l.id] = !on;
          _error = _why(e);
        });
      }
    } finally {
      _busy.remove(l.id);
    }
  }

  Future<void> _new() async {
    final messenger = ScaffoldMessenger.of(context);
    final name = await askListName(context);
    if (name == null || !mounted) return;
    try {
      await app.tracker!.createList({'name': name, 'items': [widget.item]});
      app.refreshLists();
      if (mounted) Navigator.pop(context);
      messenger.showSnackBar(SnackBar(content: Text('Added ${widget.item['name']} to $name')));
    } catch (e) {
      if (mounted) setState(() => _error = _why(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final lists = _lists;
    return AlertDialog(
      title: Text('Add ${widget.item['name']} to a list', maxLines: 2, overflow: TextOverflow.ellipsis),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (lists == null && _error == null)
              const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())),
            for (final l in lists ?? const <UserList>[])
              CheckboxListTile(
                value: _on[l.id] ?? false,
                title: Text(l.name),
                onChanged: (v) => _set(l, v ?? false),
              ),
            if (lists != null && lists.isEmpty) const Text('You have no lists yet.'),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
          ]),
        ),
      ),
      actions: [
        TextButton.icon(onPressed: _new, icon: const Icon(Icons.add), label: const Text('New list')),
        FilledButton(autofocus: true, onPressed: () => Navigator.pop(context), child: const Text('Done')),
      ],
    );
  }
}
