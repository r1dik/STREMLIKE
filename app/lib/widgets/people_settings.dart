import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../profiles.dart';
import '../settings.dart';

/// Settings section: profiles on this device, your name, and (for the
/// server owner) logins for friends and family.
class PeopleSettings extends StatefulWidget {
  const PeopleSettings({super.key});

  @override
  State<PeopleSettings> createState() => _PeopleSettingsState();
}

class _PeopleSettingsState extends State<PeopleSettings> {
  late final AppState app;
  Future<List<Map<String, dynamic>>>? _users;

  @override
  void initState() {
    super.initState();
    app = context.read<AppState>();
    app.refreshMe().then((_) {
      if (mounted) setState(_loadUsers);
    });
  }

  void _loadUsers() {
    final t = app.tracker;
    _users = (t != null && app.isOwner) ? t.users() : null;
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

  // ---------------- this device ----------------

  Future<void> _addProfile() async {
    final code = TextEditingController();
    final added = await showDialog<Profile>(
      context: context,
      builder: (d) {
        String? error;
        bool busy = false;
        return StatefulBuilder(
          builder: (d, setLocal) => AlertDialog(
            title: const Text('Add a profile to this device'),
            content: SizedBox(
              width: 460,
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Paste the invite code the server owner sent you.'),
                const SizedBox(height: 12),
                TextField(
                  controller: code,
                  autofocus: true,
                  maxLines: 3,
                  decoration: const InputDecoration(
                      labelText: 'Invite code (starts with SP1-)', border: OutlineInputBorder()),
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(error!, style: TextStyle(color: Theme.of(d).colorScheme.error)),
                  ),
              ]),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
              FilledButton(
                onPressed: busy
                    ? null
                    : () async {
                        final p = InviteCode.decode(code.text);
                        if (p == null) {
                          setLocal(() => error = 'That doesn\'t look like an invite code.');
                          return;
                        }
                        setLocal(() {
                          busy = true;
                          error = null;
                        });
                        try {
                          final saved = await app.addProfile(p);
                          if (d.mounted) Navigator.pop(d, saved);
                        } catch (e) {
                          setLocal(() {
                            busy = false;
                            error = 'Couldn\'t connect: ${'$e'.replaceFirst('Exception: ', '')}\n'
                                'Make sure you can reach the server (e.g. Tailscale is on).';
                          });
                        }
                      },
                child: Text(busy ? 'Checking...' : 'Add'),
              ),
            ],
          ),
        );
      },
    );
    if (added == null || !mounted) return;
    final switchNow = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Added ${added.name}'),
        content: const Text('Switch to this profile now?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Later')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Switch')),
        ],
      ),
    );
    if (switchNow == true && mounted) await switchToProfile(context, added);
  }

  // ---------------- owner: logins ----------------

  Future<void> _invite() async {
    final name = await _askName('Invite someone');
    if (name == null || name.isEmpty) return;
    try {
      final u = await app.tracker!.createUser(name);
      if (!mounted) return;
      await _showInvite(name, '${u['token']}');
      setState(_loadUsers);
    } catch (e) {
      _snack('Couldn\'t create the login: $e');
    }
  }

  Future<void> _newCode(Map<String, dynamic> u) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('New invite code for ${u['name']}?'),
        content: const Text('Their current code stops working, so any device they\'re signed in on will '
            'need the new one. Their history and library are kept.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Make new code')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final r = await app.tracker!.resetToken(u['id'] as int);
      if (mounted) await _showInvite('${u['name']}', '${r['token']}');
    } catch (e) {
      _snack('Couldn\'t make a new code: $e');
    }
  }

  Future<void> _showInvite(String name, String token) async {
    final code = InviteCode.encode(url: app.trackerUrl, token: token, name: name);
    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Invite code for $name'),
        content: SizedBox(
          width: 520,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Send this to them. In Stream Player they go to Settings → People → '
                'Add profile and paste it. It\'s only shown once; you can make a new one any time.'),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(d).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(code, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
            ),
            const SizedBox(height: 12),
            Text(
              'They need to reach your server at ${app.trackerUrl}. Over Tailscale, share your server '
              'with them from the Tailscale admin page (Machines → your server → Share).',
              style: Theme.of(d).textTheme.bodySmall,
            ),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await app.addProfile(Profile(name: name, url: app.trackerUrl, token: token));
              if (d.mounted) Navigator.pop(d);
              _snack('$name can now be picked on this device too');
            },
            child: const Text('Also add to this device'),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.copy),
            label: const Text('Copy'),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: code));
              _snack('Invite code copied');
            },
          ),
        ],
      ),
    );
  }

  Future<void> _remove(Map<String, dynamic> u) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Remove ${u['name']}?'),
        content: const Text('Their login stops working and their history, library and settings are '
            'deleted from your server. This can\'t be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await app.tracker!.deleteUser(u['id'] as int);
      setState(_loadUsers);
    } catch (e) {
      _snack('Couldn\'t remove: $e');
    }
  }

  String _seen(dynamic iso) {
    final d = DateTime.tryParse('${iso ?? ''}')?.toLocal();
    if (d == null) return 'never signed in';
    final ago = DateTime.now().difference(d);
    if (ago.inMinutes < 10) return 'active now';
    if (ago.inHours < 24) return 'seen ${ago.inHours < 1 ? '${ago.inMinutes} min' : '${ago.inHours} h'} ago';
    return 'seen ${ago.inDays} days ago';
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final theme = Theme.of(context);
    final active = state.activeProfile;

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('People', style: theme.textTheme.titleLarge),
      const SizedBox(height: 4),
      Text('Everyone gets their own history, Continue Watching, library and settings.',
          style: theme.textTheme.bodyMedium),
      const SizedBox(height: 8),
      if (state.me == null && state.tracker != null)
        Text('Update your tracker (server release) to use profiles.',
            style: TextStyle(color: theme.colorScheme.error)),
      Text('Profiles on this device', style: theme.textTheme.titleSmall),
      for (final p in state.profiles)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: CircleAvatar(child: Text(p.initial)),
          title: Text(p.name + (p.isOwner ? '  (owner)' : '')),
          subtitle: p.sameLogin(active ?? const Profile(name: '', url: '', token: ''))
              ? const Text('Watching now')
              : null,
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            if (active == null || !p.sameLogin(active))
              TextButton(onPressed: () => switchToProfile(context, p), child: const Text('Switch')),
            if (active == null || !p.sameLogin(active))
              IconButton(
                tooltip: 'Remove from this device',
                icon: const Icon(Icons.close),
                onPressed: () => app.removeProfile(p),
              ),
            if (active != null && p.sameLogin(active))
              TextButton(
                onPressed: () async {
                  final n = await _askName('Your name', initial: p.name);
                  if (n == null || n.isEmpty) return;
                  try {
                    await app.tracker!.renameMe(n);
                    await app.refreshMe();
                  } catch (e) {
                    _snack('Couldn\'t rename: $e');
                  }
                },
                child: const Text('Rename'),
              ),
          ]),
        ),
      Row(children: [
        OutlinedButton.icon(
          icon: const Icon(Icons.person_add_alt),
          label: const Text('Add profile (invite code)'),
          onPressed: _addProfile,
        ),
      ]),
      if (state.profiles.length > 1)
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Ask "Who\'s watching?" when the app starts'),
          value: state.askWhoOnStart,
          onChanged: app.setAskWhoOnStart,
        ),
      if (state.isOwner) ...[
        const SizedBox(height: 16),
        Text('Logins on your server', style: theme.textTheme.titleSmall),
        FutureBuilder<List<Map<String, dynamic>>>(
          future: _users,
          builder: (context, snap) {
            if (!snap.hasData) {
              return snap.hasError
                  ? Text('Couldn\'t load: ${snap.error}')
                  : const Padding(padding: EdgeInsets.all(8), child: LinearProgressIndicator());
            }
            return Column(children: [
              for (final u in snap.data!)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    backgroundColor: theme.colorScheme.secondaryContainer,
                    child: Text('${u['name']}'.isEmpty ? '?' : '${u['name']}'[0].toUpperCase()),
                  ),
                  title: Text('${u['name']}${u['is_owner'] == true ? '  (you, owner)' : ''}'),
                  subtitle: Text(_seen(u['last_seen'])),
                  trailing: u['is_owner'] == true
                      ? null
                      : Row(mainAxisSize: MainAxisSize.min, children: [
                          TextButton(onPressed: () => _newCode(u), child: const Text('New invite code')),
                          IconButton(
                            tooltip: 'Rename',
                            icon: const Icon(Icons.edit_outlined),
                            onPressed: () async {
                              final n = await _askName('Rename', initial: '${u['name']}');
                              if (n == null || n.isEmpty) return;
                              await app.tracker!.renameUser(u['id'] as int, n);
                              setState(_loadUsers);
                            },
                          ),
                          IconButton(
                            tooltip: 'Remove',
                            icon: const Icon(Icons.person_remove_outlined),
                            onPressed: () => _remove(u),
                          ),
                        ]),
                ),
            ]);
          },
        ),
        FilledButton.icon(
          icon: const Icon(Icons.group_add_outlined),
          label: const Text('Invite someone'),
          onPressed: _invite,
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
