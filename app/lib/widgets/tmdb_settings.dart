import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../extras.dart';
import '../settings.dart';

/// Settings section: optional TMDB key for movie collections.
class TmdbSettings extends StatefulWidget {
  const TmdbSettings({super.key});

  @override
  State<TmdbSettings> createState() => _TmdbSettingsState();
}

class _TmdbSettingsState extends State<TmdbSettings> {
  late final AppState app;
  late final TextEditingController _key;
  String? _status;
  bool _ok = false;

  @override
  void initState() {
    super.initState();
    app = context.read<AppState>();
    _key = TextEditingController(text: app.tmdbKey);
  }

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final k = _key.text.trim();
    if (k.isEmpty) {
      await app.setTmdbKey('');
      setState(() => _status = 'Removed');
      return;
    }
    try {
      await Tmdb(k).get('/configuration');
      await app.setTmdbKey(k);
      setState(() {
        _ok = true;
        _status = 'Connected';
      });
    } catch (e) {
      setState(() {
        _ok = false;
        _status = '$e'.replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('TMDB (optional)', style: theme.textTheme.titleLarge),
      const SizedBox(height: 4),
      Text(
        'Adds movie collections (e.g. "Part 2 of The Matrix Collection") and fills in '
        '"More like this" and actor pages when your addons don\'t. Use the same TMDB API key '
        'as in your AIOMetadata config, or get a free one at themoviedb.org → Settings → API.',
        style: theme.textTheme.bodyMedium,
      ),
      const SizedBox(height: 12),
      if (context.watch<AppState>().keysFromMainProfile)
        Text(
            context.watch<AppState>().tmdbKey.isEmpty
                ? 'The main profile adds this key for everyone. None added yet.'
                : 'Using the main profile\'s TMDB key.',
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant))
      else
      Row(children: [
        Expanded(
          child: TextField(
            controller: _key,
            obscureText: true,
            decoration: const InputDecoration(
                labelText: 'TMDB API key or read access token', border: OutlineInputBorder()),
            onSubmitted: (_) => _save(),
          ),
        ),
        const SizedBox(width: 12),
        FilledButton(onPressed: _save, child: const Text('Save & test')),
      ]),
      if (_status != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(_status!,
              style: TextStyle(color: _ok || _status == 'Removed' ? Colors.greenAccent : theme.colorScheme.error)),
        ),
    ]);
  }
}
