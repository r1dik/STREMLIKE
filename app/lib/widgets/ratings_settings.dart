import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import '../ratings.dart';
import '../settings.dart';

/// Settings section: IMDb, Rotten Tomatoes and AniList scores on posters.
class RatingsSettings extends StatefulWidget {
  const RatingsSettings({super.key});

  @override
  State<RatingsSettings> createState() => _RatingsSettingsState();
}

class _RatingsSettingsState extends State<RatingsSettings> {
  late final AppState app;
  late final TextEditingController _mdb;
  late final TextEditingController _omdb;
  String? _status;
  bool _ok = false;
  String? _busy;

  @override
  void initState() {
    super.initState();
    app = context.read<AppState>();
    _mdb = TextEditingController(text: app.mdblistKey);
    _omdb = TextEditingController(text: app.omdbKey);
  }

  @override
  void dispose() {
    _mdb.dispose();
    _omdb.dispose();
    super.dispose();
  }

  // Both are tested with The Shawshank Redemption.
  Future<void> _testMdblist(String k) async {
    final r = await http
        .get(Uri.https('api.mdblist.com', '/imdb/movie/tt0111161', {'apikey': k}))
        .timeout(const Duration(seconds: 12));
    if (r.statusCode == 401 || r.statusCode == 403) throw Exception('MDBList didn\'t accept that key');
    if (r.statusCode == 429) throw Exception('MDBList says today\'s limit is used up. Try tomorrow.');
    final j = jsonDecode(utf8.decode(r.bodyBytes));
    if (j is! Map || j['ratings'] == null) {
      throw Exception(j is Map && j['error'] != null ? 'MDBList: ${j['error']}' : 'MDBList returned ${r.statusCode}');
    }
  }

  Future<void> _testOmdb(String k) async {
    final r = await http
        .get(Uri.https('www.omdbapi.com', '/', {'apikey': k, 'i': 'tt0111161'}))
        .timeout(const Duration(seconds: 10));
    final j = jsonDecode(utf8.decode(r.bodyBytes));
    if (j is! Map || j['Response'] != 'True') {
      throw Exception(j is Map && j['Error'] != null ? 'OMDb: ${j['Error']}' : 'OMDb returned ${r.statusCode}');
    }
  }

  Future<void> _save(String which) async {
    final c = which == 'mdblist' ? _mdb : _omdb;
    final k = c.text.trim();
    setState(() => _busy = which);
    try {
      if (k.isNotEmpty) await (which == 'mdblist' ? _testMdblist(k) : _testOmdb(k));
      await (which == 'mdblist' ? app.setMdblistKey(k) : app.setOmdbKey(k));
      Ratings.instance.reset();
      setState(() {
        _ok = true;
        _status = k.isEmpty
            ? 'Removed'
            : 'Working. Scores fill in as you browse (the first time takes a minute for a big library).';
      });
    } catch (e) {
      setState(() {
        _ok = false;
        _status = '$e'.replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Widget _keyRow(String which, TextEditingController c, String label) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Row(children: [
          Expanded(
            child: TextField(
              controller: c,
              obscureText: true,
              decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
              onSubmitted: (_) => _save(which),
            ),
          ),
          const SizedBox(width: 12),
          FilledButton(
            onPressed: _busy != null ? null : () => _save(which),
            child: Text(_busy == which ? 'Testing...' : 'Save & test'),
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = context.watch<AppState>();
    final serverOk = state.trackerFeatures.contains('ratings');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Ratings on posters', style: theme.textTheme.titleLarge),
      const SizedBox(height: 4),
      Text(
        'Anime get their AniList score with no setup. For IMDb and Rotten Tomatoes, add a free key: '
        'MDBList is best (Rotten Tomatoes for shows too): mdblist.com → log in → Preferences → API Access. '
        'OMDb also works (mostly movies): omdbapi.com → API Key → FREE. '
        'If you add both, MDBList is used. Your server saves the scores, so the free limits are plenty, '
        'and every device and profile uses the same keys.',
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
      if (state.keysFromMainProfile)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
              state.mdblistKey.isEmpty && state.omdbKey.isEmpty
                  ? 'The main profile adds these keys for everyone. None added yet.'
                  : 'Using the main profile\'s ${state.mdblistKey.isNotEmpty ? 'MDBList' : 'OMDb'} key.',
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        )
      else ...[
        _keyRow('mdblist', _mdb, 'MDBList API key (recommended)'),
        _keyRow('omdb', _omdb, 'OMDb API key'),
      ],
      ValueListenableBuilder<String?>(
        valueListenable: Ratings.instance.problem,
        builder: (_, p, __) => p == null
            ? const SizedBox()
            : Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('Lookups paused: $p. Saved scores still show; the rest fill in when it resets '
                    '(MDBList and OMDb reset daily). Adding both keys doubles how many you get.',
                    style: const TextStyle(color: Colors.amber)),
              ),
      ),
      if (_status != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(_status!, style: TextStyle(color: _ok ? Colors.greenAccent : theme.colorScheme.error)),
        ),
    ]);
  }
}
