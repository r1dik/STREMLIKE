import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../settings.dart';

/// Settings → Server: "Update server now", with what's happening.
class ServerUpdateTile extends StatefulWidget {
  const ServerUpdateTile({super.key});

  @override
  State<ServerUpdateTile> createState() => _ServerUpdateTileState();
}

class _ServerUpdateTileState extends State<ServerUpdateTile> {
  Map<String, dynamic>? _st;
  String? _error;
  Timer? _poll;
  bool _sent = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  bool get _busy {
    final s = (_st?['status'] as Map?)?['state'];
    return _st?['requested'] == true || s == 'checking' || s == 'updating';
  }

  Future<void> _refresh() async {
    final t = context.read<AppState>().tracker;
    if (t == null) return;
    try {
      final st = await t.updateStatus();
      if (!mounted) return;
      setState(() {
        _st = st;
        _error = null;
      });
    } catch (e) {
      // The tracker restarts while it updates.
      if (mounted && _sent) setState(() => _error = 'Restarting...');
    }
    if (_sent && !_busy && _error == null) {
      _sent = false;
      _poll?.cancel();
      if (mounted) context.read<AppState>().refreshProfiles();
    }
  }

  Future<void> _update() async {
    final t = context.read<AppState>().tracker;
    if (t == null) return;
    try {
      final st = await t.updateNow();
      setState(() {
        _st = st;
        _sent = true;
        _error = null;
      });
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 3), (_) => _refresh());
    } catch (e) {
      setState(() => _error = '$e'.replaceFirst('Exception: ', ''));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final st = _st;
    final status = (st?['status'] as Map?) ?? const {};
    final state = status['state'];
    final helper = st?['helper'] == true;
    final at = DateTime.tryParse('${status['at'] ?? ''}')?.toLocal();
    String line;
    var color = theme.colorScheme.onSurfaceVariant;
    if (_error != null) {
      line = _error!;
      color = _error == 'Restarting...' ? Colors.amber : theme.colorScheme.error;
    } else if (st == null) {
      line = 'Checking...';
    } else if (!helper) {
      line = '${st['helper_note']}';
      color = Colors.amber;
    } else if (st['requested'] == true) {
      line = 'Asked the server to update...';
      color = Colors.amber;
    } else if (state == 'checking') {
      line = 'Checking for a new version...';
      color = Colors.amber;
    } else if (state == 'updating') {
      line = 'Installing the new version. The tracker restarts in a minute...';
      color = Colors.amber;
    } else if (state == 'failed') {
      line = 'Last update failed: ${status['message']}';
      color = theme.colorScheme.error;
    } else {
      line = state == 'updated' ? 'Updated${at != null ? ' ${_ago(at)}' : ''}' : 'Up to date';
      if (at != null && state != 'updated') line += '  ·  checked ${_ago(at)}';
      color = Colors.greenAccent;
    }
    final version = '${st?['version'] ?? ''}';
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.system_update_alt),
      title: Text('Server version${version.isEmpty ? '' : ': $version'}'),
      subtitle: Text(line, style: TextStyle(color: color)),
      trailing: FilledButton.tonal(
        onPressed: st == null || !helper || _busy || _error == 'Restarting...' ? null : _update,
        child: const Text('Update now'),
      ),
    );
  }

  static String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inHours < 48) return '${d.inHours} h ago';
    return '${d.inDays} days ago';
  }
}
