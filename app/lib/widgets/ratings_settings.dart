import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import '../ratings.dart';
import '../settings.dart';

/// Settings section: IMDb and Rotten Tomatoes scores on posters.
class RatingsSettings extends StatefulWidget {
  const RatingsSettings({super.key});

  @override
  State<RatingsSettings> createState() => _RatingsSettingsState();
}

class _RatingsSettingsState extends State<RatingsSettings> {
  late final AppState app;
  late final TextEditingController _key;
  String? _status;
  bool _ok = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    app = context.read<AppState>();
    _key = TextEditingController(text: app.omdbKey);
  }

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final k = _key.text.trim();
    if (k.isEmpty) {
      await app.setOmdbKey('');
      Ratings.instance.reset();
      setState(() {
        _ok = true;
        _status = 'Removed';
      });
      return;
    }
    setState(() => _busy = true);
    try {
      // Test it with The Shawshank Redemption.
      final r = await http
          .get(Uri.https('www.omdbapi.com', '/', {'apikey': k, 'i': 'tt0111161'}))
          .timeout(const Duration(seconds: 10));
      final j = jsonDecode(utf8.decode(r.bodyBytes));
      if (j is! Map || j['Response'] != 'True') {
        throw Exception(j is Map && j['Error'] != null ? '${j['Error']}' : 'OMDb returned ${r.statusCode}');
      }
      await app.setOmdbKey(k);
      Ratings.instance.reset();
      setState(() {
        _ok = true;
        _status = 'Working. Scores show up on posters as you browse.';
      });
    } catch (e) {
      setState(() {
        _ok = false;
        _status = '$e'.replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = context.watch<AppState>();
    final serverOk = state.trackerFeatures.contains('ratings');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Ratings on posters', style: theme.textTheme.titleLarge),
      const SizedBox(height: 4),
      Text(
        'Shows the IMDb score and Rotten Tomatoes score on posters. Needs a free OMDb key: '
        'omdbapi.com → API Key → FREE (1,000 lookups a day). Your server saves the scores, '
        'so that\'s plenty, and every device and profile uses the same key.',
        style: theme.textTheme.bodyMedium,
      ),
      if (!serverOk)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('Update your server to use this.', style: TextStyle(color: theme.colorScheme.error)),
        ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Show ratings on posters'),
        value: state.posterRatings,
        onChanged: app.setPosterRatings,
      ),
      Row(children: [
        Expanded(
          child: TextField(
            controller: _key,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'OMDb API key', border: OutlineInputBorder()),
            onSubmitted: (_) => _save(),
          ),
        ),
        const SizedBox(width: 12),
        FilledButton(onPressed: _busy ? null : _save, child: Text(_busy ? 'Testing...' : 'Save & test')),
      ]),
      if (_status != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(_status!, style: TextStyle(color: _ok ? Colors.greenAccent : theme.colorScheme.error)),
        ),
    ]);
  }
}
