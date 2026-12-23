import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../anilist.dart';
import '../settings.dart';

/// Settings section: connect your AniList account.
class AniListSettings extends StatefulWidget {
  const AniListSettings({super.key});

  @override
  State<AniListSettings> createState() => _AniListSettingsState();
}

class _AniListSettingsState extends State<AniListSettings> {
  late final AppState app;
  late final TextEditingController _client;
  final _token = TextEditingController();
  String? _status;
  String? _user;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    app = context.read<AppState>();
    _client = TextEditingController(text: app.anilistClientId);
    if (app.anilistToken.isNotEmpty) _loadUser();
  }

  @override
  void dispose() {
    _client.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _loadUser() async {
    try {
      final v = await AniList(app.anilistToken).viewer();
      if (mounted) setState(() => _user = '${v['name']}');
    } catch (e) {
      if (mounted) setState(() => _status = '$e'.replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _openLogin() async {
    if (_client.text.trim().isEmpty) {
      setState(() => _status = 'Paste your Client ID first (step 1).');
      return;
    }
    await app.setAnilistClientId(_client.text);
    await AniList.openInBrowser(AniList.authorizeUrl(_client.text));
    setState(() => _status = 'Approve in your browser, then paste the token below.');
  }

  Future<void> _connect() async {
    final token = AniList.extractToken(_token.text);
    if (token.length < 20) {
      setState(() => _status = 'That doesn\'t look like a token.');
      return;
    }
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      final v = await AniList(token).viewer();
      await app.setAnilistToken(token);
      _token.clear();
      _user = '${v['name']}';
      _status = null;
    } catch (e) {
      _status = 'Couldn\'t connect: ${'$e'.replaceFirst('Exception: ', '')}';
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final theme = Theme.of(context);
    final connected = state.anilistToken.isNotEmpty;

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('AniList', style: theme.textTheme.titleLarge),
      const SizedBox(height: 4),
      if (connected) ...[
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.check_circle, color: Colors.greenAccent),
          title: Text(_user == null ? 'Connected' : 'Connected as $_user'),
          subtitle: const Text('Watching and Plan to Watch rows are on Home (Customize to move them).'),
          trailing: TextButton(
            onPressed: () {
              app.setAnilistToken('');
              setState(() => _user = null);
            },
            child: const Text('Disconnect'),
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Update AniList when I finish an episode'),
          subtitle: const Text('Only moves progress forward, and only when the show matches clearly'),
          value: state.anilistSync,
          onChanged: app.setAnilistSync,
        ),
      ] else ...[
        Text('One-time setup (about 2 minutes):', style: theme.textTheme.bodyMedium),
        const SizedBox(height: 8),
        Text(
          '1. On anilist.co go to Settings → Developer → Create New Client. '
          'Name it "Stream Player" and set the Redirect URL to:',
          style: theme.textTheme.bodyMedium,
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            Flexible(
              child: SelectableText(AniList.pinRedirect,
                  style: theme.textTheme.bodyMedium?.copyWith(fontFamily: 'monospace')),
            ),
            IconButton(
              tooltip: 'Copy',
              icon: const Icon(Icons.copy, size: 18),
              onPressed: () => Clipboard.setData(ClipboardData(text: AniList.pinRedirect)),
            ),
          ]),
        ),
        Text('   Save, then copy the Client ID (a number) here:', style: theme.textTheme.bodyMedium),
        const SizedBox(height: 8),
        // Under each other on a phone.
        Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SizedBox(
            width: 220,
            child: TextField(
              controller: _client,
              decoration: const InputDecoration(labelText: 'Client ID', border: OutlineInputBorder()),
            ),
          ),
          FilledButton.tonal(onPressed: _openLogin, child: const Text('2. Log in to AniList')),
        ]),
        const SizedBox(height: 12),
        Text('3. After approving, AniList shows a long token. Copy it and paste it here:',
            style: theme.textTheme.bodyMedium),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            child: TextField(
              controller: _token,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Token', border: OutlineInputBorder()),
              onSubmitted: (_) => _connect(),
            ),
          ),
          const SizedBox(width: 12),
          FilledButton(
              onPressed: _busy ? null : _connect, child: Text(_busy ? 'Connecting...' : 'Connect')),
        ]),
      ],
      if (_status != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(_status!, style: TextStyle(color: theme.colorScheme.error)),
        ),
    ]);
  }
}
