import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../anilist.dart' show AniList;
import '../settings.dart';
import '../trakt.dart';
import '../watch_sync.dart';

/// Settings sections: connect Trakt, and share marked intros with SkipDB.
class TraktSettings extends StatefulWidget {
  const TraktSettings({super.key});

  @override
  State<TraktSettings> createState() => _TraktSettingsState();
}

class _TraktSettingsState extends State<TraktSettings> {
  late final AppState app;
  final _id = TextEditingController();
  final _secret = TextEditingController();
  bool _connected = false;
  bool _sync = true;
  bool _share = false;
  String? _userCode;
  String? _status;
  bool _waiting = false;
  bool _cancel = false;

  @override
  void initState() {
    super.initState();
    app = context.read<AppState>();
    _load();
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    _id.text = p.getString(Trakt.kClientId) ?? '';
    _secret.text = p.getString(Trakt.kSecret) ?? '';
    _connected = await Trakt.isConnected();
    _sync = p.getBool(Trakt.kSync) ?? true;
    _share = p.getBool(SkipDbShare.kShare) ?? false;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _cancel = true;
    _id.dispose();
    _secret.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final id = _id.text.trim(), secret = _secret.text.trim();
    if (id.isEmpty || secret.isEmpty) {
      setState(() => _status = 'Paste both the Client ID and Client Secret first.');
      return;
    }
    final p = await SharedPreferences.getInstance();
    await p.setString(Trakt.kClientId, id);
    await p.setString(Trakt.kSecret, secret);
    setState(() {
      _status = null;
      _waiting = true;
      _cancel = false;
    });
    try {
      final code = await Trakt.deviceCode(id);
      setState(() => _userCode = '${code['user_code']}');
      await Clipboard.setData(ClipboardData(text: _userCode!));
      await AniList.openInBrowser('${code['verification_url'] ?? 'https://trakt.tv/activate'}');
      await Trakt.waitForApproval(
          clientId: id, secret: secret, code: code, cancelled: () => _cancel);
      _connected = true;
      _userCode = null;
      app.settingsChanged();
    } catch (e) {
      _status = '$e'.replaceFirst('Exception: ', '');
      _userCode = null;
    }
    if (mounted) setState(() => _waiting = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Trakt', style: theme.textTheme.titleLarge),
      const SizedBox(height: 4),
      if (_connected) ...[
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.check_circle, color: Colors.greenAccent),
          title: const Text('Connected'),
          subtitle: const Text('Movies and episodes you finish are added to your Trakt history'),
          trailing: TextButton(
            onPressed: () async {
              await Trakt.disconnect();
              app.settingsChanged();
              setState(() => _connected = false);
            },
            child: const Text('Disconnect'),
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Log finished movies and episodes to Trakt'),
          value: _sync,
          onChanged: (v) async {
            (await SharedPreferences.getInstance()).setBool(Trakt.kSync, v);
            app.settingsChanged();
            setState(() => _sync = v);
          },
        ),
      ] else ...[
        Text(
          '1. On trakt.tv go to Settings → Your API Apps → New Application. Name it "Stream Player" '
          'and set the Redirect URI to  urn:ietf:wg:oauth:2.0:oob  then save.\n'
          '2. Copy its Client ID and Client Secret here and click Connect.',
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: TextField(
              controller: _id,
              decoration: const InputDecoration(labelText: 'Client ID', border: OutlineInputBorder()),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              controller: _secret,
              obscureText: true,
              decoration:
                  const InputDecoration(labelText: 'Client Secret', border: OutlineInputBorder()),
            ),
          ),
          const SizedBox(width: 12),
          FilledButton(
            onPressed: _waiting ? () => setState(() => _cancel = true) : _connect,
            child: Text(_waiting ? 'Cancel' : 'Connect'),
          ),
        ]),
        if (_userCode != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Row(children: [
              const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 12),
              Expanded(
                child: Text.rich(TextSpan(children: [
                  const TextSpan(text: 'Your browser opened trakt.tv/activate. Enter this code (it\'s copied): '),
                  TextSpan(
                      text: _userCode,
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18, letterSpacing: 2)),
                ])),
              ),
            ]),
          ),
      ],
      if (_status != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(_status!, style: TextStyle(color: theme.colorScheme.error)),
        ),
      const Divider(height: 48),
      Text('Skip times', style: theme.textTheme.titleLarge),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Share intros and credits I mark with SkipDB'),
        subtitle: const Text(
            'SkipDB is an open database other players use too. Only the show, episode and times are '
            'sent (no account). Shared times are published under the ODbL licence.'),
        value: _share,
        onChanged: (v) async {
          (await SharedPreferences.getInstance()).setBool(SkipDbShare.kShare, v);
          app.settingsChanged();
          setState(() => _share = v);
        },
      ),
    ]);
  }
}
