import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../party.dart';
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

  /// A friend who isn't in your home: a profile of their own and a link
  /// that signs their app in to just that profile.
  Future<void> _inviteFriend() async {
    final name = await _askName('Invite a friend');
    if (name == null || name.isEmpty) return;
    try {
      final p = await app.addProfile(name);
      if (mounted) await _showInvite(p);
    } catch (e) {
      _snack('Couldn\'t invite: ${'$e'.replaceFirst('Exception: ', '')}');
    }
  }

  Future<void> _showInvite(Profile p) async {
    final address = app.publicUrl.isNotEmpty ? app.publicUrl : app.trackerUrl;
    // A home-only address (192.168..., 10...) won't work for a friend
    // elsewhere: suggest the server's Tailscale address instead.
    final local = RegExp(r'://(192\.168\.|10\.|172\.(1[6-9]|2\d|3[01])\.|localhost)').hasMatch(address);
    String link;
    DateTime? until;
    try {
      (link, until) = await app.inviteLink(p);
    } catch (e) {
      _snack('Couldn\'t make an invite: ${'$e'.replaceFirst('Exception: ', '')}');
      return;
    }
    if (!mounted) return;
    final addr = TextEditingController(text: address);
    final code = link.substring(link.lastIndexOf('/join/') + 6);
    await showDialog<void>(
      context: context,
      builder: (d) => StatefulBuilder(builder: (d, set) {
        final shown = '${addr.text.trim().replaceFirst(RegExp(r'/+$'), '')}/join/$code';
        return AlertDialog(
          title: Text('Invite for ${p.name}'),
          content: SizedBox(
            width: 520,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Send this link to your friend. In Stream Player they choose Settings › Server › '
                  'Join with an invite and paste it. It signs their app in to only this profile, works once, '
                  'and runs out in 7 days.'),
              const SizedBox(height: 16),
              SelectableText(shown, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 16),
              TextField(
                controller: addr,
                onChanged: (_) => set(() {}),
                decoration: InputDecoration(
                  labelText: 'Server address in the link',
                  helperText: local
                      ? 'This is a home-only address. For a friend elsewhere use the server\'s public '
                          'address (Settings › Server › Address for friends) or its Tailscale address'
                      : app.publicUrl.isNotEmpty
                          ? 'Your server\'s public address: your friend needs nothing but Stream Player'
                          : 'The address your friend reaches your server on (Tailscale)',
                  helperMaxLines: 3,
                  border: const OutlineInputBorder(),
                ),
              ),
              if (until != null) ...[
                const SizedBox(height: 12),
                Text(
                    app.publicUrl.isNotEmpty
                        ? 'Works until ${until.month}/${until.day}.'
                        : 'Works until ${until.month}/${until.day}. They also need your Tailscale share '
                            'to reach the server.',
                    style: Theme.of(d).textTheme.bodySmall),
              ],
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d), child: const Text('Done')),
            FilledButton.icon(
              icon: const Icon(Icons.copy),
              label: const Text('Copy link'),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: shown));
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Invite link copied')));
              },
            ),
          ],
        );
      }),
    );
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

  Future<void> _menu(Profile p, String v) async {
    try {
      switch (v) {
        case 'rename':
          await _rename(p);
        case 'delete':
          await _delete(p);
        case 'invite':
          await _showInvite(p);
        case 'home':
          await app.setFriendProfile(p, false);
          _snack('${p.name} is back in "Who\'s watching?"');
        case 'access':
          final ok = await showDialog<bool>(
            context: context,
            builder: (d) => AlertDialog(
              title: Text('Remove ${p.name}\'s access?'),
              content: const Text('Their devices are signed out of your server and any unused invite stops '
                  'working. Their profile, history and settings stay, so you can invite them again later.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
                FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Remove access')),
              ],
            ),
          );
          if (ok == true) {
            await app.removeFriendAccess(p);
            _snack('${p.name} can no longer sign in');
          }
        case 'pin':
          String? current;
          if (p.hasPin) {
            current = await askPin(context, 'Current PIN for ${p.name}');
            if (current == null) return;
          }
          if (!mounted) return;
          final pin = await askPin(context, 'New PIN for ${p.name} (4 to 8 digits)');
          if (pin == null) return;
          await app.setPin(p, pin, currentPin: current);
          _snack('PIN set. This device stays unlocked.');
        case 'nopin':
          final current = await askPin(context, 'Current PIN for ${p.name}');
          if (current == null) return;
          await app.setPin(p, null, currentPin: current);
          _snack('PIN removed');
        case 'kids':
          if (p.kids) {
            final main = app.profiles.where((x) => x.isMain).firstOrNull;
            String? mainPin;
            if (main != null && main.hasPin) {
              mainPin = await askPin(context, 'PIN of ${main.name} (the main profile)');
              if (mainPin == null) return;
            }
            await app.setKids(p, false, mainPin: mainPin);
          } else {
            await app.setKids(p, true);
            _snack('${p.name} now only sees family-friendly titles. Add a PIN to the other profiles '
                'so it stays that way.');
          }
        case 'level':
          await app.setKids(p, true, level: p.kidsLevel == 'older' ? 'young' : 'older');
      }
    } catch (e) {
      _snack('$e'.replaceFirst('Exception: ', ''));
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final theme = Theme.of(context);
    final friend = state.isFriendLogin;

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (friend) ...[
        Text('You joined this server with an invite, so you only see your own profile. '
            'The server\'s owner sets the addons and server settings.',
            style: theme.textTheme.bodyMedium),
        const SizedBox(height: 8),
      ],
      Text('Everyone gets their own history, Continue Watching, library and settings. '
          'Profiles are saved on your server, so they show up on every device.',
          style: theme.textTheme.bodyMedium),
      const SizedBox(height: 8),
      if (state.tracker == null) ...[
        const Text('Connect your tracker above to use profiles.'),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          icon: const Icon(Icons.groups_outlined),
          label: const Text('Join watch together (share code)'),
          onPressed: () => showJoinParty(context),
        ),
      ]
      else if (state.profiles.isEmpty)
        Text('Update your tracker (server release) to use profiles.',
            style: TextStyle(color: theme.colorScheme.error))
      else ...[
        for (final p in state.homeProfiles) _tile(state, p, friend),
        Wrap(spacing: 12, runSpacing: 8, children: [
          if (!friend)
          OutlinedButton.icon(
            icon: const Icon(Icons.person_add_alt),
            label: const Text('Add profile'),
            onPressed: _add,
          ),
          if (!friend && state.trackerFeatures.contains('invites'))
            FilledButton.tonalIcon(
              icon: const Icon(Icons.forward_to_inbox_outlined),
              label: const Text('Invite a friend'),
              onPressed: _inviteFriend,
            ),
          OutlinedButton.icon(
            icon: const Icon(Icons.groups),
            label: const Text('Start watch together'),
            onPressed: () => startPartyLobby(context),
          ),
          OutlinedButton.icon(
            icon: const Icon(Icons.groups_outlined),
            label: const Text('Join watch together'),
            onPressed: () => showJoinParty(context),
          ),
        ]),
        if (state.homeProfiles.length > 1)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Ask "Who\'s watching?" when the app starts'),
            value: state.askWhoOnStart,
            onChanged: app.setAskWhoOnStart,
          ),
        if (state.friendProfiles.isNotEmpty) ...[
          const Divider(height: 40),
          Text('Friends', style: theme.textTheme.titleLarge),
          const SizedBox(height: 4),
          Text('People you invited. They watch from their own devices, so they\'re not in "Who\'s watching?" '
              'here. Make a new invite link or remove their access from the menu.',
              style: theme.textTheme.bodyMedium),
          const SizedBox(height: 4),
          for (final p in state.friendProfiles) _friendTile(state, p),
        ],
      ],
    ]);
  }

  Widget _tile(AppState state, Profile p, bool friend) =>
          ListTile(
        contentPadding: EdgeInsets.zero,
        leading: CircleAvatar(child: Text(p.initial)),
        title: Row(children: [
          Flexible(child: Text(p.name, overflow: TextOverflow.ellipsis)),
          if (p.hasPin) const Padding(padding: EdgeInsets.only(left: 6), child: Icon(Icons.lock, size: 16)),
          if (p.kids) const Padding(padding: EdgeInsets.only(left: 6), child: Icon(Icons.child_care, size: 16)),
        ]),
        subtitle: Text([
          if (p.id == state.profileId) 'Watching now',
          if (p.kids) 'Kids (${p.kidsLevel == 'older' ? 'older kids' : 'young kids'})',
          if (!friend && p.hasFriendKey) 'Signed in with an invite',
          if (!friend && p.invitePending) 'Invite waiting',
        ].join('  ·  ')),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (p.id != state.profileId)
            TextButton(onPressed: () => switchToProfile(context, p), child: const Text('Switch')),
          PopupMenuButton<String>(
            tooltip: 'More',
            onSelected: (v) => _menu(p, v),
            itemBuilder: (_) => [
              if (!friend) const PopupMenuItem(value: 'rename', child: Text('Rename')),
              PopupMenuItem(value: 'pin', child: Text(p.hasPin ? 'Change PIN' : 'Add a PIN')),
              if (p.hasPin) const PopupMenuItem(value: 'nopin', child: Text('Remove PIN')),
              if (friend) ...const <PopupMenuEntry<String>>[] else ...[
              if (!p.isMain && state.trackerFeatures.contains('invites'))
                PopupMenuItem(value: 'invite', child: Text(p.hasFriendKey ? 'New invite link' : 'Invite link')),
              if (!p.isMain && (p.hasFriendKey || p.invitePending))
                const PopupMenuItem(value: 'access', child: Text('Remove access')),
              if (!friend)
              PopupMenuItem(value: 'kids', child: Text(p.kids ? 'Make it a normal profile' : 'Make it a kids profile')),
              if (!friend && p.kids)
                PopupMenuItem(
                    value: 'level',
                    child: Text(p.kidsLevel == 'older' ? 'Kids: young kids only' : 'Kids: allow older kids (PG)')),
              if (!p.isMain && p.id != state.profileId) const PopupMenuItem(value: 'delete', child: Text('Delete')),
              ],
            ],
          ),
        ]),
      );

  Future<void> _setUncached(Profile p, bool on) async {
    try {
      final kept = await app.setFriendUncached(p, on);
      if (!kept) {
        _snack('Update your server (Settings › Server › Update now) to use this');
      } else {
        _snack(on
            ? '${p.name} can now see uncached streams. They download on your debrid account first.'
            : '${p.name} only sees cached streams again');
      }
    } catch (e) {
      _snack('$e'.replaceFirst('Exception: ', ''));
    }
  }

  /// A friend's profile: their invite and access, and whether they see
  /// uncached streams (only the main profile can change that).
  Widget _friendTile(AppState state, Profile p) => Column(mainAxisSize: MainAxisSize.min, children: [
        _friendRow(state, p),
        if (state.trackerFeatures.contains('friend-uncached'))
          SwitchListTile(
            contentPadding: const EdgeInsets.only(left: 56),
            dense: true,
            title: const Text('Can see uncached streams'),
            subtitle: Text(state.profileId == 1
                ? (p.seesUncached
                    ? 'Uncached ones download on your debrid account before they play'
                    : 'Off: only streams that play instantly')
                : 'Only the main profile can change this'),
            value: p.seesUncached,
            onChanged: state.profileId == 1 ? (v) => _setUncached(p, v) : null,
          ),
      ]);

  Widget _friendRow(AppState state, Profile p) => ListTile(
        contentPadding: EdgeInsets.zero,
        leading: CircleAvatar(child: Text(p.initial)),
        title: Text(p.name, overflow: TextOverflow.ellipsis),
        subtitle: Text(p.hasFriendKey
            ? 'Signed in with an invite'
            : p.invitePending
                ? 'Invite waiting'
                : 'Not signed in (no invite)'),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          TextButton(
            onPressed: () => _menu(p, 'invite'),
            child: Text(p.hasFriendKey ? 'New link' : 'Invite link'),
          ),
          PopupMenuButton<String>(
            tooltip: 'More',
            onSelected: (v) => _menu(p, v),
            itemBuilder: (_) => [
              if (p.hasFriendKey || p.invitePending)
                const PopupMenuItem(value: 'access', child: Text('Remove access')),
              const PopupMenuItem(value: 'rename', child: Text('Rename')),
              const PopupMenuItem(value: 'home', child: Text('Move to my profiles')),
              if (p.id != state.profileId) const PopupMenuItem(value: 'delete', child: Text('Delete')),
            ],
          ),
        ]),
      );
}

/// Switch profile, and for someone new, ask how to set them up.
/// Asks for a PIN (digits only). Null if cancelled.
Future<String?> askPin(BuildContext context, String title, {String? error}) {
  final c = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (d) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: c,
        autofocus: true,
        obscureText: true,
        keyboardType: TextInputType.number,
        maxLength: 8,
        decoration: InputDecoration(labelText: 'PIN', errorText: error, border: const OutlineInputBorder()),
        onSubmitted: (v) => Navigator.pop(d, v.trim()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: const Text('OK')),
      ],
    ),
  );
}

Future<void> switchToProfile(BuildContext context, Profile p) async {
  final app = context.read<AppState>();
  final messenger = ScaffoldMessenger.of(context);
  // A PIN profile this device hasn't unlocked yet.
  if (!app.isUnlocked(p)) {
    String? error;
    while (true) {
      final pin = await askPin(context, 'PIN for ${p.name}', error: error);
      if (pin == null || !context.mounted) return;
      try {
        await app.unlockProfile(p, pin);
        break;
      } catch (e) {
        error = '$e'.replaceFirst('Exception: ', '');
      }
      if (!context.mounted) return;
    }
  }
  await app.switchProfile(p);
  if (!context.mounted) return;
  if (app.newProfileNeedsSettings) {
    final copy = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (d) => AlertDialog(
        title: Text('Set up ${p.name}'),
        content: Text(app.addonsFromMainProfile
            ? 'This profile has no settings yet. It uses the main profile\'s addons.\n\n'
                'Copy this device\'s options (languages, subtitles, playback), or start fresh?'
            : 'This profile has no addons or settings yet.\n\n'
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
        for (final p in app.homeProfiles)
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => Navigator.pop(d, p),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Stack(clipBehavior: Clip.none, children: [
                  CircleAvatar(radius: 40, child: Text(p.initial, style: const TextStyle(fontSize: 32))),
                  if (p.hasPin)
                    const Positioned(right: -2, bottom: -2, child: Icon(Icons.lock, size: 20)),
                ]),
                const SizedBox(height: 8),
                Text(p.kids ? '${p.name} (kids)' : p.name),
              ]),
            ),
          ),
      ]),
    ),
  );
  if (picked != null && context.mounted) await switchToProfile(context, picked);
}
