import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../settings.dart';
import '../stream_picker.dart';

String debridLine(Map<String, dynamic> a) {
  if (a['ok'] != true) return '${a['error'] ?? 'Couldn\'t check'}';
  final plan = a['plan'] ?? '';
  if (a['expired'] == true) return '$plan · expired';
  final days = a['days_left'] as int?;
  final date = DateTime.tryParse('${a['expires'] ?? ''}')?.toLocal();
  if (days == null || date == null) return '$plan';
  final when = '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  return '$plan · $days day${days == 1 ? '' : 's'} left (until $when)';
}

const _serviceCodes = {'TorBox': 'tb', 'Real-Debrid': 'rd'};

/// Remembers which accounts have run out, so their streams are hidden.
List<Map<String, dynamic>> noteExpired(AppState app, List<Map<String, dynamic>> accounts) {
  app.setExpiredDebrid({
    for (final a in accounts)
      if (a['ok'] == true && a['expired'] == true && _serviceCodes[a['service']] != null) _serviceCodes[a['service']]!,
  });
  return accounts;
}

/// Settings → Connected services: debrid accounts (plan, days left).
class DebridSettings extends StatefulWidget {
  const DebridSettings({super.key});

  @override
  State<DebridSettings> createState() => _DebridSettingsState();
}

class _DebridSettingsState extends State<DebridSettings> {
  late final AppState app;
  late final TextEditingController _tb;
  late final TextEditingController _rd;
  Future<List<Map<String, dynamic>>>? _status;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    app = context.read<AppState>();
    _tb = TextEditingController(text: app.torboxKey);
    _rd = TextEditingController(text: app.realdebridKey);
    _refresh();
  }

  @override
  void dispose() {
    _tb.dispose();
    _rd.dispose();
    super.dispose();
  }

  void _refresh() {
    final t = app.tracker;
    _status = t == null || !app.trackerFeatures.contains('debrid') ? null : t.debrid().then((l) => noteExpired(app, l));
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    await app.setDebridKey('torbox', _tb.text);
    await app.setDebridKey('realdebrid', _rd.text);
    // Settings reach the server through sync; give it a moment.
    await Future<void>.delayed(const Duration(seconds: 2));
    if (!mounted) return;
    setState(() {
      _saving = false;
      _refresh();
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Debrid accounts', style: theme.textTheme.titleLarge),
      const SizedBox(height: 4),
      Text(
        'Shows your plan and how long it has left, and warns on Home a week before it runs out. '
        'Only used for that: your streams keep using the keys in AIOStreams. '
        'TorBox: torbox.app → Settings → API key. Real-Debrid: real-debrid.com/apitoken.',
        style: theme.textTheme.bodyMedium,
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _tb,
        obscureText: true,
        decoration: const InputDecoration(labelText: 'TorBox API key', border: OutlineInputBorder()),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _rd,
        obscureText: true,
        decoration: const InputDecoration(labelText: 'Real-Debrid API key', border: OutlineInputBorder()),
      ),
      const SizedBox(height: 12),
      FilledButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Checking...' : 'Save & check')),
      if (_status == null && app.tracker != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('Update your server to see your accounts here.', style: TextStyle(color: theme.colorScheme.error)),
        ),
      if (_status != null)
        FutureBuilder<List<Map<String, dynamic>>>(
          future: _status,
          builder: (context, snap) {
            if (snap.hasError) {
              return Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text('Couldn\'t check: ${'${snap.error}'.replaceFirst('Exception: ', '')}'),
              );
            }
            if (!snap.hasData) {
              return const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator());
            }
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final a in snap.data!)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    a['ok'] != true
                        ? Icons.error_outline
                        : a['warn'] == true
                            ? Icons.warning_amber
                            : Icons.check_circle_outline,
                    color: a['ok'] != true || a['warn'] == true ? Colors.amber : Colors.greenAccent,
                  ),
                  title: Text('${a['service']}'),
                  subtitle: Text(debridLine(a)),
                ),
            ]);
          },
        ),
      const SizedBox(height: 20),
      Text('Hide streams from', style: theme.textTheme.titleMedium),
      const SizedBox(height: 4),
      Text(
        'Streams through these services won\'t be offered. A service whose account has run out '
        '(from the check above) is hidden automatically.',
        style: theme.textTheme.bodyMedium,
      ),
      const SizedBox(height: 8),
      Consumer<AppState>(
        builder: (context, app, _) => Wrap(spacing: 8, runSpacing: 8, children: [
          for (final e in debridServices.entries)
            FilterChip(
              label: Text(app.expiredDebrid.contains(e.key) ? '${e.value} (expired)' : e.value),
              selected: app.streamServicesHidden.contains(e.key),
              onSelected: app.expiredDebrid.contains(e.key) ? null : (v) => app.setDebridHidden(e.key, v),
            ),
        ]),
      ),
    ]);
  }
}

/// Home: a warning when a debrid plan runs out within a week (or has).
class DebridWarning extends StatefulWidget {
  const DebridWarning({super.key});

  @override
  State<DebridWarning> createState() => _DebridWarningState();
}

class _DebridWarningState extends State<DebridWarning> {
  Future<List<Map<String, dynamic>>>? _status;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    final t = app.tracker;
    if (t != null && app.trackerFeatures.contains('debrid') &&
        (app.torboxKey.isNotEmpty || app.realdebridKey.isNotEmpty)) {
      _status = t.debrid().then((l) => noteExpired(app, l)).catchError((_) => <Map<String, dynamic>>[]);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_status == null || _closed) return const SizedBox.shrink();
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _status,
      builder: (context, snap) {
        final warn = (snap.data ?? const []).where((a) => a['ok'] == true && a['warn'] == true).toList();
        if (warn.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: Material(
            color: Colors.amber.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(10),
            child: ListTile(
              leading: const Icon(Icons.warning_amber, color: Colors.amber),
              title: Text(warn.map((a) => '${a['service']}: ${debridLine(a)}').join('\n')),
              subtitle: const Text('Renew it so playback doesn\'t stop.'),
              trailing: IconButton(
                tooltip: 'Hide for now',
                icon: const Icon(Icons.close),
                onPressed: () => setState(() => _closed = true),
              ),
            ),
          ),
        );
      },
    );
  }
}
