import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../home_rows.dart';
import '../settings.dart';

/// Drag rows into the order you want and switch off ones you don't use.
class CustomizeHomeScreen extends StatefulWidget {
  const CustomizeHomeScreen({super.key});

  @override
  State<CustomizeHomeScreen> createState() => _CustomizeHomeScreenState();
}

class _CustomizeHomeScreenState extends State<CustomizeHomeScreen> {
  late final AppState app;
  late List<HomeRowDef> _rows;
  late Set<String> _hidden;

  @override
  void initState() {
    super.initState();
    app = context.read<AppState>();
    _rows = homeRows(app);
    _hidden = {...app.homeHidden};
  }

  void _save() => app.setHomeLayout(_rows.map((r) => r.key).toList(), _hidden);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Customize Home'),
        actions: [
          TextButton(
            onPressed: () {
              setState(() {
                _hidden = {};
                app.homeOrder = [];
                _rows = homeRows(app);
              });
              _save();
            },
            child: const Text('Reset'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 8),
          child: Text('Drag the handle to reorder. Switch a row off to hide it. Changes save as you go.',
              style: theme.textTheme.bodyMedium),
        ),
        Expanded(
          child: ReorderableListView.builder(
            buildDefaultDragHandles: false,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            itemCount: _rows.length,
            onReorder: (from, to) {
              setState(() {
                final r = _rows.removeAt(from);
                _rows.insert(to > from ? to - 1 : to, r);
              });
              _save();
            },
            itemBuilder: (context, i) {
              final r = _rows[i];
              final on = !_hidden.contains(r.key);
              return Card(
                key: ValueKey(r.key),
                child: ListTile(
                  leading: ReorderableDragStartListener(
                    index: i,
                    child: const MouseRegion(
                        cursor: SystemMouseCursors.grab, child: Icon(Icons.drag_indicator)),
                  ),
                  title: Text(r.label,
                      style: on ? null : TextStyle(color: theme.disabledColor)),
                  subtitle: r.addon != null
                      ? Text(r.addon!.name)
                      : r.list != null
                          ? const Text('Your list')
                          : null,
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(
                      tooltip: 'Move to top',
                      icon: const Icon(Icons.vertical_align_top),
                      onPressed: i == 0
                          ? null
                          : () {
                              setState(() => _rows.insert(0, _rows.removeAt(i)));
                              _save();
                            },
                    ),
                    Switch(
                      value: on,
                      onChanged: (v) {
                        setState(() => v ? _hidden.remove(r.key) : _hidden.add(r.key));
                        _save();
                      },
                    ),
                  ]),
                ),
              );
            },
          ),
        ),
      ]),
    );
  }
}
