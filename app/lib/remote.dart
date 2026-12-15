import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cast.dart';
import 'device.dart';
import 'models.dart';
import 'nav.dart';
import 'screens/cast_screen.dart';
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

  RawDatagramSocket? _lan;

  void start() {
    if (!receives) return;
    _timer = Timer.periodic(const Duration(milliseconds: 2500), (_) => _tick());
    _answerLan();
  }

  void dispose() {
    _timer?.cancel();
    _lan?.close();
  }

  /// Answers phones on the same Wi-Fi asking "who's here?", so Play on TV
  /// only lists TVs and PCs in the same home.
  Future<void> _answerLan() async {
    try {
      _id ??= await deviceId();
      final s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, lanPort, reuseAddress: true);
      _lan = s;
      s.listen((e) {
        if (e != RawSocketEvent.read) return;
        final dg = s.receive();
        if (dg == null || utf8.decode(dg.data, allowMalformed: true) != _lanAsk) return;
        s.send(utf8.encode('$_lanReply$_id'), dg.address, dg.port);
      });
    } catch (_) {}
  }

  static const lanPort = 41234;
  static const _lanAsk = 'STREAMPLAYER?';
  static const _lanReply = 'STREAMPLAYER:';

  /// Ids of the TVs/PCs with Stream Player open on this device's Wi-Fi.
  static Future<Set<String>> devicesOnThisNetwork() async {
    final ids = <String>{};
    final sockets = await castSearchSockets();
    final subs = <StreamSubscription>[];
    for (final s in sockets) {
      s.broadcastEnabled = true;
      subs.add(s.listen((e) {
        if (e != RawSocketEvent.read) return;
        final dg = s.receive();
        if (dg == null) return;
        final text = utf8.decode(dg.data, allowMalformed: true);
        if (text.startsWith(_lanReply)) ids.add(text.substring(_lanReply.length));
      }));
    }
    for (var i = 0; i < 3; i++) {
      for (final s in sockets) {
        final b = s.address.rawAddress;
        for (final to in [
          InternetAddress('255.255.255.255'),
          // The /24 broadcast too, for routers that don't pass the other.
          if (b.length == 4 && b[0] != 0) InternetAddress('${b[0]}.${b[1]}.${b[2]}.255'),
        ]) {
          try {
            s.send(utf8.encode(_lanAsk), to, lanPort);
          } catch (_) {}
        }
      }
      await Future.delayed(const Duration(milliseconds: 600));
    }
    for (final x in subs) {
      await x.cancel();
    }
    for (final s in sockets) {
      s.close();
    }
    return ids;
  }

  Future<void> _tick() async {
    final t = app.tracker;
    if (_busy || t == null || !app.trackerFeatures.contains('remote')) return;
    _busy = true;
    try {
      _id ??= await deviceId();
      final hello = await t.remoteHello(
        deviceId: _id!,
        name: deviceName,
        kind: kind,
        receives: true,
        state: RemoteTarget.current?.remoteState(),
      );
      app.noteAddonsAt(hello.addonsAt);
      for (final c in hello.commands) {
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

/// "Play on TV" button: pick a TV/PC with Stream Player open, or a TV to cast
/// to (Chromecast / Google TV, or a smart TV over DLNA), and start this there.
Future<void> playOnAnotherDevice(BuildContext context,
    {required String type,
    required String metaId,
    required String videoId,
    required String title,
    String? poster,
    List<StreamItem> streams = const [],
    double startAt = 0}) async {
  final picked = await showModalBottomSheet<Object>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _DevicePicker(title: title),
  );
  if (picked == null || !context.mounted) return;
  if (picked is CastDevice) {
    await castTo(
        context,
        picked,
        CastRequest(
            type: type,
            metaId: metaId,
            videoId: videoId,
            title: title,
            poster: poster,
            streams: streams,
            startAt: startAt));
    return;
  }
  final d = picked as Map<String, dynamic>;
  final t = context.read<AppState>().tracker;
  if (t == null) return;
  try {
    await t.remoteCommand('${d['device_id']}',
        {'action': 'play', 'type': type, 'meta_id': metaId, 'video_id': videoId, 'title': title});
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Couldn\'t send it: $e')));
    }
    return;
  }
  if (!context.mounted) return;
  await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => RemoteScreen(deviceId: '${d['device_id']}', deviceName: '${d['name']}')));
}

class _DevicePicker extends StatefulWidget {
  final String title;
  const _DevicePicker({required this.title});

  @override
  State<_DevicePicker> createState() => _DevicePickerState();
}

class _DevicePickerState extends State<_DevicePicker> {
  List<Map<String, dynamic>> _apps = [];
  final List<CastDevice> _casts = [];
  bool _searching = true;
  StreamSubscription<CastDevice>? _sub;

  @override
  void initState() {
    super.initState();
    _loadApps();
    _scan();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  /// TVs and PCs with Stream Player open, on this Wi-Fi only (not a
  /// friend's devices that use the same server).
  Future<void> _loadApps() async {
    final app = context.read<AppState>();
    final t = app.tracker;
    if (t == null || !app.trackerFeatures.contains('remote')) return;
    try {
      final me = await RemoteReceiver.deviceId();
      final results = await Future.wait([t.remoteDevices(exclude: me), RemoteReceiver.devicesOnThisNetwork()]);
      final list = results[0] as List<Map<String, dynamic>>;
      final here = results[1] as Set<String>;
      if (mounted) setState(() => _apps = list.where((d) => here.contains('${d['device_id']}')).toList());
    } catch (_) {}
  }

  void _scan() {
    _sub?.cancel();
    setState(() {
      _searching = true;
      _casts.clear();
    });
    _sub = discoverCastDevices().listen((d) {
      if (mounted) setState(() => _casts.add(d));
    }, onDone: () {
      if (mounted) setState(() => _searching = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final nothing = _apps.isEmpty && _casts.isEmpty;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
        child: ListView(shrinkWrap: true, children: [
          ListTile(
            title: Text('Play "${widget.title}" on...', style: theme.textTheme.titleMedium),
            trailing: _searching
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : IconButton(tooltip: 'Search again', icon: const Icon(Icons.refresh), onPressed: _scan),
          ),
          for (final d in _apps)
            ListTile(
              leading: Icon(d['kind'] == 'tv' ? Icons.tv : Icons.computer),
              title: Text('${d['name']}'),
              subtitle: Text((d['state'] as Map?)?['title'] != null
                  ? 'Stream Player · playing ${(d['state'] as Map)['title']}'
                  : 'Stream Player'),
              onTap: () => Navigator.pop(context, d),
            ),
          for (final d in _casts)
            ListTile(
              leading: Icon(d.kind == CastKind.chromecast ? Icons.cast : Icons.connected_tv),
              title: Text(d.name),
              subtitle: Text(d.kindLabel),
              onTap: () => Navigator.pop(context, d),
            ),
          if (nothing)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Text(
                _searching
                    ? 'Looking for TVs on your network...'
                    : 'No TV found. Open Stream Player on your Fire TV or PC, or make sure your '
                        'Chromecast or smart TV is on and on the same Wi-Fi as this device.',
                style: theme.textTheme.bodyMedium,
              ),
            ),
        ]),
      ),
    );
  }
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
