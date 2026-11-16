import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'settings.dart';

/// Wake-on-LAN: sends the "magic packet" that turns on a sleeping computer.
/// Works on your home network (the server's network card listens for it).
class Wake {
  static List<int>? _macBytes(String mac) {
    final hex = mac.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '');
    if (hex.length != 12) return null;
    return [for (var i = 0; i < 12; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)];
  }

  /// Sends the wake packet a few ways (broadcasts and straight to the server).
  static Future<bool> send(String mac, {String? broadcast, String? lanIp}) async {
    final m = _macBytes(mac);
    if (m == null) return false;
    final packet = [...List.filled(6, 0xFF), for (var i = 0; i < 16; i++) ...m];
    final targets = {'255.255.255.255', if (broadcast != null && broadcast.isNotEmpty) broadcast, if (lanIp != null && lanIp.isNotEmpty) lanIp};
    RawDatagramSocket? s;
    try {
      s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      s.broadcastEnabled = true;
      for (var round = 0; round < 3; round++) {
        for (final t in targets) {
          for (final port in const [9, 7]) {
            try {
              s.send(packet, InternetAddress(t), port);
            } catch (_) {}
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
      return true;
    } catch (_) {
      return false;
    } finally {
      s?.close();
    }
  }
}

/// "Can't reach your server" with Wake my server and Try again.
class ServerDownCard extends StatefulWidget {
  final String? error;
  final VoidCallback onRetry;
  final bool compact;
  const ServerDownCard({super.key, this.error, required this.onRetry, this.compact = false});

  @override
  State<ServerDownCard> createState() => _ServerDownCardState();
}

class _ServerDownCardState extends State<ServerDownCard> {
  String? _status;
  bool _busy = false;

  Future<void> _wake() async {
    final app = context.read<AppState>();
    setState(() {
      _busy = true;
      _status = 'Sending wake-up signal...';
    });
    await Wake.send(app.wakeMac, broadcast: app.wakeBroadcast, lanIp: app.wakeLanIp);
    if (!mounted) return;
    setState(() => _status = 'Waking your server. This can take up to a minute...');
    // Wait for it to answer, then load again.
    for (var i = 0; i < 30 && mounted; i++) {
      await Future<void>.delayed(const Duration(seconds: 4));
      try {
        await app.tracker?.test();
        if (!mounted) return;
        setState(() {
          _busy = false;
          _status = null;
        });
        widget.onRetry();
        return;
      } catch (_) {
        if (i % 5 == 4) await Wake.send(app.wakeMac, broadcast: app.wakeBroadcast, lanIp: app.wakeLanIp);
      }
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _status = 'Your server didn\'t wake up. Wake-on-LAN only works from your home Wi-Fi, '
            'and it may need turning on in the server\'s BIOS.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);
    final canWake = app.wakeMac.isNotEmpty;
    final buttons = Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
      if (canWake)
        FilledButton.icon(
          onPressed: _busy ? null : _wake,
          icon: const Icon(Icons.power_settings_new),
          label: const Text('Wake my server'),
        ),
      OutlinedButton.icon(onPressed: _busy ? null : widget.onRetry, icon: const Icon(Icons.refresh), label: const Text('Try again')),
    ]);
    final text = Text(
      _status ?? 'Can\'t reach your server. It may be asleep or off.',
      textAlign: TextAlign.center,
      style: theme.textTheme.bodyMedium,
    );
    if (widget.compact) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(children: [
          Icon(Icons.cloud_off, color: theme.colorScheme.error),
          const SizedBox(width: 10),
          Flexible(child: text),
          const SizedBox(width: 12),
          buttons,
        ]),
      );
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.cloud_off, size: 48, color: theme.colorScheme.error),
          const SizedBox(height: 12),
          text,
          if (widget.error != null && _status == null) ...[
            const SizedBox(height: 4),
            Text(widget.error!, textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
          ],
          const SizedBox(height: 16),
          buttons,
        ]),
      ),
    );
  }
}
