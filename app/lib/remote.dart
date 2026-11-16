import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'device.dart';
import 'nav.dart';
import 'screens/streams_screen.dart';
import 'settings.dart';
import 'widgets/people_settings.dart' show switchToProfile;

/// The player that's open on this device, so a phone can control it.
abstract class RemoteTarget {
  static RemoteTarget? current;

  /// title, playing, position, duration (seconds)
  Map<String, dynamic> remoteState();
  void remoteCommand(Map<String, dynamic> cmd);
}

/// "Play on TV": TVs and PCs check in with the server every few seconds and
/// pick up anything a phone sent them.
class RemoteReceiver {
  final AppState app;
  final GlobalKey<NavigatorState> navigator;
  Timer? _timer;
  bool _busy = false;
  String? _id;

  RemoteReceiver(this.app, this.navigator);

  static Future<String> deviceId() async {
    final p = await SharedPreferences.getInstance();
    var id = p.getString('deviceId');
    if (id == null) {
      final r = Random.secure();
      id = List.generate(16, (_) => r.nextInt(16).toRadixString(16)).join();
      await p.setString('deviceId', id);
    }
    return id;
  }

  static String get deviceName {
    if (Device.isTv) return Device.model.isEmpty ? 'TV' : 'TV (${Device.model})';
    if (Device.android) return Device.model.isEmpty ? 'Phone' : Device.model;
    try {
      return Platform.localHostname;
    } catch (_) {
      return 'PC';
    }
  }

  static String get kind => Device.isTv ? 'tv' : (Device.android ? 'phone' : 'pc');

  /// Phones only send; TVs and PCs can be played on.
  static bool get receives => !Device.touch;

  void start() {
    if (!receives) return;
    _timer = Timer.periodic(const Duration(milliseconds: 2500), (_) => _tick());
  }

  void dispose() => _timer?.cancel();

  Future<void> _tick() async {
    final t = app.tracker;
    if (_busy || t == null || !app.trackerFeatures.contains('remote')) return;
    _busy = true;
    try {
      _id ??= await deviceId();
      final cmds = await t.remoteHello(
        deviceId: _id!,
        name: deviceName,
        kind: kind,
        receives: true,
        state: RemoteTarget.current?.remoteState(),
      );
      for (final c in cmds) {
        await _run(c);
      }
    } catch (_) {
      // server unreachable: try again next time
    } finally {
      _busy = false;
    }
  }

  Future<void> _run(Map<String, dynamic> c) async {
    if (c['action'] == 'search') {
      final q = '${c['query'] ?? ''}'.trim();
      if (q.isNotEmpty) requestSearch(q);
      return;
    }
    if (c['action'] != 'play') {
      RemoteTarget.current?.remoteCommand(c);
      return;
    }
    final ctx = navigator.currentContext;
    if (ctx == null) return;
    // Play it as whoever sent it.
    final pid = (c['profile_id'] as num?)?.toInt();
    if (pid != null && pid != app.profileId) {
      final p = app.profiles.where((x) => x.id == pid).firstOrNull;
      if (p != null) await switchToProfile(ctx, p);
    }
    // Close whatever's playing, then start the new one.
    navigator.currentState?.popUntil((r) => r.isFirst);
    navigator.currentState?.push(MaterialPageRoute(
      builder: (_) => StreamsScreen(
        type: '${c['type'] ?? 'movie'}',
        metaId: '${c['meta_id'] ?? c['video_id']}',
        videoId: '${c['video_id'] ?? c['meta_id']}',
      ),
    ));
  }
}

/// "Play on..." button: pick a TV/PC and start this there.
Future<void> playOnAnotherDevice(BuildContext context,
    {required String type, required String metaId, required String videoId, required String title}) async {
  final app = context.read<AppState>();
  final t = app.tracker;
  if (t == null) return;
  final me = await RemoteReceiver.deviceId();
  List<Map<String, dynamic>> devices;
  try {
    devices = await t.remoteDevices(exclude: me);
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Couldn\'t reach your server: $e')));
    }
    return;
  }
  if (!context.mounted) return;
  if (devices.isEmpty) {
    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('No TV found'),
        content: const Text('Open Stream Player on your Fire TV (or PC) first. It shows up here '
            'within a few seconds while the app is open.'),
        actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('OK'))],
      ),
    );
    return;
  }
  final picked = await showModalBottomSheet<Map<String, dynamic>>(
    context: context,
    builder: (s) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(title: Text('Play "$title" on...', style: Theme.of(s).textTheme.titleMedium)),
        for (final d in devices)
          ListTile(
            leading: Icon(d['kind'] == 'tv' ? Icons.tv : Icons.computer),
            title: Text('${d['name']}'),
            subtitle: Text((d['state'] as Map?)?['title'] != null
                ? 'Playing ${(d['state'] as Map)['title']}'
                : 'Ready'),
            onTap: () => Navigator.pop(s, d),
          ),
      ]),
    ),
  );
  if (picked == null || !context.mounted) return;
  try {
    await t.remoteCommand('${picked['device_id']}',
        {'action': 'play', 'type': type, 'meta_id': metaId, 'video_id': videoId, 'title': title});
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Couldn\'t send it: $e')));
    }
    return;
  }
  if (!context.mounted) return;
  await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => RemoteScreen(deviceId: '${picked['device_id']}', deviceName: '${picked['name']}')));
}

/// The phone as a remote for what's playing on the TV.
class RemoteScreen extends StatefulWidget {
  final String deviceId;
  final String deviceName;
  const RemoteScreen({super.key, required this.deviceId, required this.deviceName});

  @override
  State<RemoteScreen> createState() => _RemoteScreenState();
}

class _RemoteScreenState extends State<RemoteScreen> {
  Map<String, dynamic>? _state;
  bool _online = true;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final t = context.read<AppState>().tracker;
    if (t == null) return;
    try {
      final all = await t.remoteDevices();
      final d = all.where((x) => x['device_id'] == widget.deviceId).firstOrNull;
      if (!mounted) return;
      setState(() {
        _online = d != null;
        _state = d == null ? null : Map<String, dynamic>.from(d['state'] as Map? ?? const {});
      });
    } catch (_) {}
  }

  Future<void> _send(String action, [double? seconds]) async {
    final t = context.read<AppState>().tracker;
    if (t == null) return;
    try {
      await t.remoteCommand(widget.deviceId, {'action': action, if (seconds != null) 'seconds': seconds});
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Not sent: $e')));
    }
  }

  static String _fmt(num? s) {
    if (s == null) return '--:--';
    final d = Duration(seconds: s.round());
    final h = d.inHours, m = d.inMinutes % 60, sec = d.inSeconds % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final st = _state ?? const {};
    final playing = st['playing'] == true;
    final pos = st['position'] as num?;
    final dur = st['duration'] as num?;
    final frac = (pos != null && dur != null && dur > 0) ? (pos / dur).clamp(0.0, 1.0).toDouble() : 0.0;
    Widget big(IconData icon, String tip, VoidCallback onTap, {double size = 36}) => IconButton.filledTonal(
          tooltip: tip,
          iconSize: size,
          padding: const EdgeInsets.all(16),
          onPressed: _online ? onTap : null,
          icon: Icon(icon),
        );
    return Scaffold(
      appBar: AppBar(title: Text(widget.deviceName)),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(children: [
            const Spacer(),
            Icon(Icons.tv, size: 56, color: theme.colorScheme.primary),
            const SizedBox(height: 16),
            Text(
              !_online
                  ? 'The TV isn\'t responding. Is Stream Player still open on it?'
                  : (st['title'] as String?) ?? 'Starting...',
              textAlign: TextAlign.center,
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 24),
            LinearProgressIndicator(value: frac),
            const SizedBox(height: 8),
            Row(children: [Text(_fmt(pos)), const Spacer(), Text(_fmt(dur))]),
            const SizedBox(height: 32),
            Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              big(Icons.replay_10, 'Back 10 seconds', () => _send('seek', -10)),
              big(playing ? Icons.pause : Icons.play_arrow, playing ? 'Pause' : 'Play',
                  () => _send('toggle'), size: 48),
              big(Icons.forward_30, 'Forward 30 seconds', () => _send('seek', 30)),
            ]),
            const SizedBox(height: 24),
            TextField(
              enabled: _online,
              textInputAction: TextInputAction.search,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                labelText: 'Search on TV',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (q) async {
                if (q.trim().isEmpty) return;
                final t = context.read<AppState>().tracker;
                try {
                  await t?.remoteCommand(widget.deviceId, {'action': 'search', 'query': q.trim()});
                  if (context.mounted) {
                    ScaffoldMessenger.of(context)
                        .showSnackBar(SnackBar(content: Text('Searching for "${q.trim()}" on the TV')));
                  }
                } catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Not sent: $e')));
                  }
                }
              },
            ),
            const SizedBox(height: 24),
            Wrap(spacing: 12, runSpacing: 12, alignment: WrapAlignment.center, children: [
              OutlinedButton.icon(
                  onPressed: _online ? () => _send('skip') : null,
                  icon: const Icon(Icons.fast_forward),
                  label: const Text('Skip intro')),
              OutlinedButton.icon(
                  onPressed: _online ? () => _send('next') : null,
                  icon: const Icon(Icons.skip_next),
                  label: const Text('Next episode')),
              OutlinedButton.icon(
                  onPressed: _online ? () => _send('stop') : null,
                  icon: const Icon(Icons.stop),
                  label: const Text('Stop')),
            ]),
            const Spacer(),
          ]),
        ),
      ),
    );
  }
}
