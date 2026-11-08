import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../profiles.dart';
import '../settings.dart';

/// Settings section: profiles for everyone who watches on your server.
class PeopleSettings extends StatefulWidget {
  const PeopleSettings({super.key});

  @override
  State<PeopleSettings> createState() => _PeopleSettingsState();
}

class _PeopleSettingsState extends State<PeopleSettings> {
  late final AppState app;

  @override
  void initState() {
    super.initState();
    app = context.read<AppState>();
    app.refreshProfiles();
  }

  void _snack(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<String?> _askName(String title, {String initial = ''}) {
    final c = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: c,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Name', border: OutlineInputBorder()),
          onSubmitted: (v) => Navigator.pop(d, v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: const Text('OK')),
        ],
      ),
    );
  }

  Future<void> _add() async {
    final name = await _askName('Add a profile');
    if (name == null || name.isEmpty) return;
    try {
      final p = await app.addProfile(name);
      if (!mounted) return;
      final go = await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text('Added ${p.name}'),
          content: const Text('Switch to this profile now?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Later')),
            FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Switch')),
          ],
        ),
      );
      if (go == true && mounted) await switchToProfile(context, p);
    } catch (e) {
      _snack('Couldn\'t add the profile: $e');
    }
  }

  Future<void> _rename(Profile p) async {
    final n = await _askName('Rename', initial: p.name);
    if (n == null || n.isEmpty) return;
    try {
      await app.renameProfile(p, n);
    } catch (e) {
      _snack('Couldn\'t rename: $e');
    }
  }

  Future<void> _delete(Profile p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Delete ${p.name}?'),
        content: const Text('Their history, Continue Watching, library and settings are deleted from '
            'your server on every device. This can\'t be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await app.deleteProfile(p);
    } catch (e) {
      _snack('Couldn\'t delete: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final theme = Theme.of(context);

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Profiles', style: theme.textTheme.titleLarge),
      const SizedBox(height: 4),
      Text('Everyone gets their own history, Continue Watching, library and settings. '
          'Profiles are saved on your server, so they show up on every device.',
          style: theme.textTheme.bodyMedium),
      const SizedBox(height: 8),
      if (state.tracker == null)
        const Text('Connect your tracker above to use profiles.')
      else if (state.profiles.isEmpty)
        Text('Update your tracker (server release) to use profiles.',
            style: TextStyle(color: theme.colorScheme.error))
      else ...[
        for (final p in state.profiles)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: CircleAvatar(child: Text(p.initial)),
            title: Text(p.name),
            subtitle: p.id == state.profileId ? const Text('Watching now') : null,
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              if (p.id != state.profileId)
                TextButton(onPressed: () => switchToProfile(context, p), child: const Text('Switch')),
              IconButton(tooltip: 'Rename', icon: const Icon(Icons.edit_outlined), onPressed: () => _rename(p)),
              if (!p.isMain && p.id != state.profileId)
                IconButton(
                  tooltip: 'Delete',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => _delete(p),
                ),
            ]),
          ),
        OutlinedButton.icon(
          icon: const Icon(Icons.person_add_alt),
          label: const Text('Add profile'),
          onPressed: _add,
        ),
        if (state.profiles.length > 1)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Ask "Who\'s watching?" when the app starts'),
            value: state.askWhoOnStart,
            onChanged: app.setAskWhoOnStart,
          ),
      ],
    ]);
  }
}

/// Switch profile, and for someone new, ask how to set them up.
Future<void> switchToProfile(BuildContext context, Profile p) async {
  final app = context.read<AppState>();
  final messenger = ScaffoldMessenger.of(context);
  await app.switchProfile(p);
  if (!context.mounted) return;
  if (app.newProfileNeedsSettings) {
    final copy = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (d) => AlertDialog(
        title: Text('Set up ${p.name}'),
        content: const Text('This profile has no addons or settings yet.\n\n'
            'Copy this device\'s addons and options (good for family sharing your debrid), or start '
            'fresh so they can add their own?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Start fresh')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Copy this device')),
        ],
      ),
    );
    await app.setUpNewProfile(copyThisDevice: copy == true);
  }
  messenger.showSnackBar(SnackBar(content: Text('Now watching as ${p.name}')));
}

/// "Who's watching?" picker.
Future<void> showWhoIsWatching(BuildContext context) async {
  final app = context.read<AppState>();
  final picked = await showDialog<Profile>(
    context: context,
    builder: (d) => AlertDialog(
      title: const Center(child: Text('Who\'s watching?')),
      content: Wrap(spacing: 24, runSpacing: 16, alignment: WrapAlignment.center, children: [
        for (final p in app.profiles)
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => Navigator.pop(d, p),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                CircleAvatar(radius: 40, child: Text(p.initial, style: const TextStyle(fontSize: 32))),
                const SizedBox(height: 8),
                Text(p.name),
              ]),
            ),
          ),
      ]),
    ),
  );
  if (picked != null && context.mounted) await switchToProfile(context, picked);
}
