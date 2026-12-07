import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app_log.dart';
import '../device.dart';
import '../settings.dart';
import '../updater.dart';

/// "Send a problem report": this device's recent log (plus your server's,
/// added there) is saved on your server, where you can download it.
class ProblemReportTile extends StatelessWidget {
  const ProblemReportTile({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final ok = app.tracker != null && app.trackerFeatures.contains('reports');
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.bug_report_outlined),
      title: const Text('Send a problem report'),
      subtitle: Text(ok
          ? 'Something went wrong? Sends the last few minutes of this app\'s log to your server, '
              'with what you were doing. Download it from your server\'s page to share it.'
          : 'Connect and update your server to send reports.'),
      trailing: FilledButton.tonal(onPressed: ok ? () => _send(context, app) : null, child: const Text('Send')),
    );
  }

  Future<void> _send(BuildContext context, AppState app) async {
    final note = TextEditingController();
    final go = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Send a problem report'),
        content: SizedBox(
          width: 460,
          child: TextField(
            controller: note,
            autofocus: true,
            maxLines: 4,
            decoration: const InputDecoration(
              labelText: 'What happened? (optional)',
              hintText: 'e.g. Black Clover S2E8 had no sound',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Send')),
        ],
      ),
    );
    if (go != true || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final device = [
      Platform.operatingSystem,
      if (Device.isTv) 'TV',
      Platform.localHostname,
      'profile ${app.activeProfile?.name ?? app.profileId}',
    ].join(' · ');
    try {
      final id = await app.tracker!.sendReport(
        device: device,
        note: note.text.trim(),
        log: AppLog.text(),
        app: kBuildNumber > 0 ? 'build $kBuildNumber' : 'dev build',
      );
      messenger.showSnackBar(SnackBar(
        duration: const Duration(seconds: 8),
        content: Text('Report${id == null ? '' : ' #$id'} saved on your server. '
            'Download it from your server\'s page (${app.trackerUrl}/server) to share it.'),
      ));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Couldn\'t send the report: $e')));
    }
  }
}
