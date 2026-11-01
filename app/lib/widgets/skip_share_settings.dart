import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../settings.dart';
import '../watch_sync.dart';

/// Settings section: share intros/credits you mark with SkipDB.
class SkipShareSettings extends StatefulWidget {
  const SkipShareSettings({super.key});

  @override
  State<SkipShareSettings> createState() => _SkipShareSettingsState();
}

class _SkipShareSettingsState extends State<SkipShareSettings> {
  bool _share = false;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      if (mounted) setState(() => _share = p.getBool(SkipDbShare.kShare) ?? false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Skip times', style: theme.textTheme.titleLarge),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Share intros and credits I mark with SkipDB'),
        subtitle: const Text(
            'SkipDB is an open database other players use too. Only the show, episode and times are '
            'sent (no account). Shared times are published under the ODbL licence.'),
        value: _share,
        onChanged: (v) async {
          (await SharedPreferences.getInstance()).setBool(SkipDbShare.kShare, v);
          if (!context.mounted) return;
          context.read<AppState>().settingsChanged();
          setState(() => _share = v);
        },
      ),
    ]);
  }
}
