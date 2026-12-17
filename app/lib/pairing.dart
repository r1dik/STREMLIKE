import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'remote.dart' show RemoteReceiver;
import 'settings.dart';
import 'tracker_client.dart';

/// Setting up a TV (or another device) from a phone/PC that's already
/// connected, over your home Wi-Fi: the new device shows a 4-digit code,
/// the connected one finds it, you type the code, and it sends over the
/// server address and API key. Nothing long to type with a remote.
class Pairing {
  /// The new device listens here for the address and key.
  static const port = 47800;

  /// Discovery: the connected device shouts this on the Wi-Fi, devices
  /// waiting to be set up answer.
  static const _hello = 'streamplayer-pair?';
}

/// Shown on the device being set up (e.g. the Fire TV).
Future<void> showReceivePairing(BuildContext context) async {
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const _ReceiveDialog(),
  );
  if (ok == true && context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Connected to your server')));
  }
}

class _ReceiveDialog extends StatefulWidget {
  const _ReceiveDialog();

  @override
  State<_ReceiveDialog> createState() => _ReceiveDialogState();
}

class _ReceiveDialogState extends State<_ReceiveDialog> {
  final String _code = (1000 + Random.secure().nextInt(9000)).toString();
  HttpServer? _http;
  RawDatagramSocket? _udp;
  List<String> _ips = [];
  String? _error;
  String? _status;
  int _wrong = 0;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      _ips = [
        for (final nic in await NetworkInterface.list(type: InternetAddressType.IPv4))
          for (final a in nic.addresses)
            if (!a.isLoopback && !a.address.startsWith('100.')) a.address,
      ];
      _http = await HttpServer.bind(InternetAddress.anyIPv4, Pairing.port);
      _http!.listen(_onRequest);
      _udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, Pairing.port);
      _udp!.listen((e) {
        if (e != RawSocketEvent.read) return;
        final d = _udp?.receive();
        if (d == null || utf8.decode(d.data, allowMalformed: true) != Pairing._hello) return;
        final reply = jsonEncode({'name': RemoteReceiver.deviceName, 'port': Pairing.port});
        _udp?.send(utf8.encode(reply), d.address, d.port);
      });
    } catch (e) {
      _error = 'Couldn\'t start waiting for your phone: $e';
    }
    if (mounted) setState(() {});
  }

  Future<void> _onRequest(HttpRequest req) async {
    final res = req.response;
    try {
      if (req.method != 'POST' || req.uri.path != '/pair') {
        res.statusCode = 404;
        return;
      }
      if (_wrong >= 5) {
        res.statusCode = 429;
        res.write('Too many wrong codes. Close and reopen setup on the TV.');
        return;
      }
      final body = jsonDecode(await utf8.decodeStream(req)) as Map;
      if ('${body['code']}' != _code) {
        _wrong++;
        res.statusCode = 403;
        res.write('Wrong code');
        return;
      }
      final url = '${body['url'] ?? ''}'.trim();
      final token = '${body['token'] ?? ''}'.trim();
      if (mounted) setState(() => _status = 'Checking the server...');
      try {
        await TrackerClient(url, token).test();
      } catch (e) {
        res.statusCode = 502;
        res.write('The TV can\'t reach your server ($url). Is Tailscale on and signed in on the TV?');
        if (mounted) setState(() => _status = 'Can\'t reach $url from here. Is Tailscale on?');
        return;
      }
      if (!mounted) return;
      await context.read<AppState>().saveTracker(url, token);
      res.statusCode = 200;
      res.write('ok');
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      res.statusCode = 400;
      res.write('$e');
    } finally {
      await res.close();
    }
  }

  @override
  void dispose() {
    _http?.close(force: true);
    _udp?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('Set up from your phone'),
      content: SizedBox(
        width: 520,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (_error != null)
            Text(_error!, style: TextStyle(color: theme.colorScheme.error))
          else ...[
            const Text('On a phone or PC that\'s already connected, open Settings › Server › "Set up another device" '
                'and enter this code:'),
            const SizedBox(height: 16),
            Center(
              child: Text(_code,
                  style: theme.textTheme.displayMedium?.copyWith(letterSpacing: 12, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(height: 16),
            if (_ips.isNotEmpty)
              Text('This device: ${RemoteReceiver.deviceName}  ·  ${_ips.join(', ')}',
                  style: theme.textTheme.bodySmall),
            const SizedBox(height: 4),
            Text('Both need to be on the same Wi-Fi. Install Tailscale on this device too so it can reach '
                'your server from anywhere.',
                style: theme.textTheme.bodySmall),
            if (_status != null) ...[
              const SizedBox(height: 12),
              Text(_status!, style: theme.textTheme.bodyMedium),
            ],
          ],
        ]),
      ),
      actions: [
        TextButton(autofocus: true, onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
      ],
    );
  }
}

/// On the connected phone/PC: find devices waiting for setup and send
/// them the server address and key.
Future<void> showSendPairing(BuildContext context) => showDialog<void>(
      context: context,
      builder: (_) => const _SendDialog(),
    );

class _Found {
  final String name;
  final String ip;
  const _Found(this.name, this.ip);
}

class _SendDialog extends StatefulWidget {
  const _SendDialog();

  @override
  State<_SendDialog> createState() => _SendDialogState();
}

class _SendDialogState extends State<_SendDialog> {
  final Map<String, _Found> _found = {};
  RawDatagramSocket? _udp;
  Timer? _timer;
  final _ip = TextEditingController();
  final _code = TextEditingController();
  _Found? _picked;
  bool _sending = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _search();
  }

  Future<void> _search() async {
    try {
      _udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      _udp!.broadcastEnabled = true;
      _udp!.listen((e) {
        if (e != RawSocketEvent.read) return;
        final d = _udp?.receive();
        if (d == null) return;
        try {
          final j = jsonDecode(utf8.decode(d.data)) as Map;
          final f = _Found('${j['name'] ?? 'TV'}', d.address.address);
          if (mounted) setState(() => _found[f.ip] = f);
        } catch (_) {}
      });
      void shout() {
        final msg = utf8.encode(Pairing._hello);
        _udp?.send(msg, InternetAddress('255.255.255.255'), Pairing.port);
      }

      shout();
      _timer = Timer.periodic(const Duration(seconds: 2), (_) => shout());
    } catch (_) {}
  }

  @override
  void dispose() {
    _timer?.cancel();
    _udp?.close();
    super.dispose();
  }

  Future<void> _send() async {
    final ip = _picked?.ip ?? _ip.text.trim();
    if (ip.isEmpty || _code.text.trim().length != 4) {
      setState(() => _message = 'Pick the TV (or type its address) and enter the 4-digit code.');
      return;
    }
    final app = context.read<AppState>();
    setState(() {
      _sending = true;
      _message = 'Sending...';
    });
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.post(ip, Pairing.port, '/pair');
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({'code': _code.text.trim(), 'url': app.trackerUrl, 'token': app.trackerToken}));
      final res = await req.close().timeout(const Duration(seconds: 25));
      final text = await utf8.decodeStream(res);
      if (!mounted) return;
      if (res.statusCode == 200) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('${_picked?.name ?? 'The TV'} is connected to your server')));
        return;
      }
      setState(() => _message = text.isEmpty ? 'The TV said no (${res.statusCode})' : text);
    } catch (e) {
      if (mounted) {
        setState(() => _message = 'Couldn\'t reach the device at $ip. Is "Set up from another device" open on it, '
            'and are you on the same Wi-Fi?');
      }
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('Set up another device'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('On the new device (TV, phone or PC, on this Wi-Fi), open Stream Player › Settings › Server › "Set up from another device". '
                'It shows up here, then type the code it shows.'),
            const SizedBox(height: 12),
            if (_found.isEmpty)
              const Row(children: [
                SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                SizedBox(width: 12),
                Text('Looking on your Wi-Fi...'),
              ])
            else
              for (final f in _found.values)
                RadioListTile<String>(
                  contentPadding: EdgeInsets.zero,
                  value: f.ip,
                  groupValue: _picked?.ip,
                  onChanged: (_) => setState(() => _picked = f),
                  secondary: const Icon(Icons.tv),
                  title: Text(f.name),
                  subtitle: Text(f.ip),
                ),
            if (_found.isEmpty) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _ip,
                decoration: const InputDecoration(
                  labelText: 'Or the TV\'s address (shown on the TV)',
                  hintText: '192.168.1.42',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _code,
              keyboardType: TextInputType.number,
              maxLength: 4,
              decoration: const InputDecoration(labelText: 'Code on the TV', border: OutlineInputBorder()),
              onSubmitted: (_) => _send(),
            ),
            if (_message != null) Text(_message!, style: theme.textTheme.bodyMedium),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
        FilledButton(onPressed: _sending ? null : _send, child: const Text('Send')),
      ],
    );
  }
}
