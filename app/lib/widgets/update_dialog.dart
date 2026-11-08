import 'dart:io' show Platform;

import 'package:flutter/material.dart';

import '../updater.dart';

/// "Update available" dialog with a download progress bar.
Future<void> showUpdateDialog(BuildContext context, Updater updater, UpdateInfo info) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _UpdateDialog(updater: updater, info: info),
  );
}

class _UpdateDialog extends StatefulWidget {
  final Updater updater;
  final UpdateInfo info;
  const _UpdateDialog({required this.updater, required this.info});

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  double? _progress;
  String? _error;

  Future<void> _install() async {
    setState(() {
      _progress = 0;
      _error = null;
    });
    try {
      await widget.updater.install(widget.info, onProgress: (p) {
        if (mounted) setState(() => _progress = p);
      });
      // Android shows its own "Install update?" screen from here.
      if (Platform.isAndroid && mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          _progress = null;
          _error = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _progress != null;
    return AlertDialog(
      title: const Text('Update available'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Build ${widget.info.build} is ready (you have build $kBuildNumber). '
                '${Platform.isAndroid ? 'Android will ask you to confirm installing it.' : 'The app will close, update and reopen by itself.'}'),
            if (busy) ...[
              const SizedBox(height: 16),
              LinearProgressIndicator(value: _progress == 0 ? null : _progress),
              const SizedBox(height: 6),
              Text(_progress! >= 1 ? 'Installing...' : 'Downloading ${(_progress! * 100).round()}%'),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: const Text('Later'),
        ),
        FilledButton(
          onPressed: busy ? null : _install,
          child: const Text('Update now'),
        ),
      ],
    );
  }
}
