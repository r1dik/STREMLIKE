import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../desktop.dart';
import '../device.dart';
import '../pairing.dart';
import '../downloads.dart';
import '../languages.dart';
import 'customize_home_screen.dart';
import '../settings.dart';
import '../upscale.dart';
import '../tracker_client.dart';
import '../updater.dart';
import '../widgets/anilist_settings.dart';
import '../widgets/people_settings.dart';
import '../widgets/tmdb_settings.dart';
import '../widgets/ratings_settings.dart';
import '../widgets/server_update.dart';
import '../widgets/debrid_settings.dart';
import '../widgets/problem_report.dart';
import '../widgets/skip_share_settings.dart';
import '../widgets/update_dialog.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _Section {
  final String title;
  final String blurb;
  final IconData icon;
  const _Section(this.title, this.blurb, this.icon);
}

class _SettingsScreenState extends State<SettingsScreen> {
  static const _sections = [
    _Section('Profiles', 'Who watches, PINs, kids', Icons.people_outline),
    _Section('Server', 'Connection, backups, sync', Icons.dns_outlined),
    _Section('Addons', 'Your Stremio addons', Icons.extension_outlined),
    _Section('Playback', 'Auto-play, quality, skipping', Icons.play_circle_outline),
    _Section('Audio & subtitles', 'Languages and subtitles', Icons.subtitles_outlined),
    _Section('Home & posters', 'Rows, hidden titles, ratings', Icons.home_outlined),
    _Section('Connected services', 'AniList, TMDB, debrid, skip times', Icons.link),
    _Section('This device', 'Downloads, problem reports', Icons.devices_outlined),
    _Section('Updates', 'App version', Icons.system_update_alt),
  ];

  /// Open category; on phones null means the list of categories.
  int? _open;

  Future<Map<String, dynamic>?>? _backup;
  String? _backupFor;

  /// Asked once per tracker, not on every rebuild.
  Future<Map<String, dynamic>?> _backupStatus(AppState state) {
    final key = '${state.trackerUrl}|${state.profileId}';
    if (_backup == null || _backupFor != key) {
      _backupFor = key;
      _backup = state.tracker!.backupStatus().then<Map<String, dynamic>?>((v) => v, onError: (_) => null);
    }
    return _backup!;
  }

  late final AppState app;
  late final TextEditingController _url;
  late final TextEditingController _token;
  late final TextEditingController _ghToken;
  late final TextEditingController _dlFolder;
  String? _updateStatus;
  bool _checking = false;
  final _addon = TextEditingController();
  String? _trackerStatus;
  bool _testing = false;

  @override
  void initState() {
    super.initState();
    app = context.read<AppState>();
    _url = TextEditingController(text: app.trackerUrl);
    _token = TextEditingController(text: app.trackerToken);
    _ghToken = TextEditingController(text: app.githubToken);
    _dlFolder = TextEditingController(
        text: app.downloads.folder == DownloadManager.defaultFolder ? '' : app.downloads.folder);
  }

  Future<void> _checkUpdates() async {
    setState(() {
      _checking = true;
      _updateStatus = null;
    });
    await app.setGithubToken(_ghToken.text);
    final updater = Updater.forApp(app);
    try {
      final info = await updater.check();
      if (info == null) {
        _updateStatus = 'You\'re on the newest build.';
      } else if (mounted) {
        setState(() => _checking = false);
        await showUpdateDialog(context, updater, info);
        return;
      }
    } catch (e) {
      _updateStatus = '$e'.replaceFirst('Exception: ', '');
    }
    if (mounted) setState(() => _checking = false);
  }

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    _ghToken.dispose();
    _dlFolder.dispose();
    _addon.dispose();
    super.dispose();
  }

  Future<void> _saveTracker() async {
    setState(() {
      _testing = true;
      _trackerStatus = null;
    });
    var url = _url.text.trim();
    if (url.isNotEmpty && !url.startsWith('http')) url = 'http://$url';
    try {
      await TrackerClient(url.replaceFirst(RegExp(r'/+$'), ''), _token.text.trim()).test();
      await app.saveTracker(url, _token.text);
      _trackerStatus = 'Connected';
    } catch (e) {
      _trackerStatus = 'Could not connect: $e';
    }
    if (mounted) setState(() => _testing = false);
  }

  /// A friend adding another of their own devices: a one-time link for
  /// their own profile.
  Future<void> _inviteMyDevice() async {
    final p = app.activeProfile;
    if (p == null) return;
    final messenger = ScaffoldMessenger.of(context);
    String link;
    try {
      (link, _) = await app.inviteLink(p);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Couldn\'t make a link: ${'$e'.replaceFirst('Exception: ', '')}')));
      return;
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Add another device'),
        content: SizedBox(
          width: 480,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('On the other device, install Stream Player, open Settings › Server › Join with an invite '
                'and paste this link. It signs that device in to your profile, works once, and runs out in 7 days.'),
            const SizedBox(height: 16),
            SelectableText(link, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            Text('A device on the same Wi-Fi? Set up another device above is quicker (no link to type).', style: Theme.of(d).textTheme.bodySmall),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Done')),
          FilledButton.icon(
            icon: const Icon(Icons.copy),
            label: const Text('Copy link'),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: link));
              messenger.showSnackBar(const SnackBar(content: Text('Link copied')));
            },
          ),
        ],
      ),
    );
  }

  /// A friend's invite link: signs this app in to the profile made for you.
  Future<void> _joinWithInvite() async {
    final c = TextEditingController();
    final link = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Join with an invite'),
        content: SizedBox(
          width: 480,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Paste the invite link your friend sent you. Accept their Tailscale share first '
                'so this device can reach their server.'),
            const SizedBox(height: 12),
            TextField(
              controller: c,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Invite link',
                hintText: 'http://100.x.x.x:8090/join/ABCD-EFGH-JKMN',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (v) => Navigator.pop(d, v.trim()),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: const Text('Join')),
        ],
      ),
    );
    if (link == null || link.isEmpty || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final name = await app.joinWithInvite(link);
      _url.text = app.trackerUrl;
      _token.text = app.trackerToken;
      messenger.showSnackBar(SnackBar(content: Text('You\'re in. Watching as $name')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('$e'.replaceFirst('Exception: ', ''))));
    }
    if (mounted) setState(() {});
  }

  Future<void> _addAddon() async {
    final url = _addon.text.trim();
    if (url.isEmpty) return;
    _addon.clear();
    await app.addAddon(url);
  }

  @override
  Widget build(BuildContext context) {
    context.watch<AppState>();
    final theme = Theme.of(context);
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= 760;
      if (wide) {
        final i = _open ?? 0;
        return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SizedBox(
            width: 260,
            child: ListView(padding: const EdgeInsets.fromLTRB(12, 24, 12, 24), children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                child: Text('Settings', style: theme.textTheme.headlineMedium),
              ),
              for (var n = 0; n < _sections.length; n++) _sectionTile(n, selected: n == i),
            ]),
          ),
          const VerticalDivider(width: 1),
          Expanded(
            child: ListView(
              key: PageStorageKey('settings-$i'),
              padding: const EdgeInsets.all(24),
              children: [
                Text(_sections[i].title, style: theme.textTheme.headlineSmall),
                const SizedBox(height: 16),
                ..._body(i, context),
              ],
            ),
          ),
        ]);
      }
      final i = _open;
      if (i == null) {
        return ListView(padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 8), children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Text('Settings', style: theme.textTheme.headlineMedium),
          ),
          for (var n = 0; n < _sections.length; n++) _sectionTile(n),
        ]);
      }
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(() => _open = null);
        },
        child: ListView(
          key: PageStorageKey('settings-$i'),
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          children: [
            Row(children: [
              IconButton(
                tooltip: 'All settings',
                icon: const Icon(Icons.arrow_back),
                onPressed: () => setState(() => _open = null),
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(_sections[i].title, style: theme.textTheme.headlineSmall)),
            ]),
            const SizedBox(height: 12),
            ..._body(i, context),
          ],
        ),
      );
    });
  }

  Widget _sectionTile(int n, {bool selected = false}) {
    final s = _sections[n];
    return ListTile(
      autofocus: Device.isTv && n == 0,
      selected: selected,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      leading: Icon(s.icon),
      title: Text(s.title),
      subtitle: Text(n == 7 && Desktop.supported ? 'Downloads, Windows, problem reports' : s.blurb,
          maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: selected ? null : const Icon(Icons.chevron_right),
      onTap: () => setState(() => _open = n),
    );
  }

  /// A small heading that groups the settings inside a section.
  Widget _subheading(String text) => Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 2, left: 16),
        child: Text(text,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(color: Theme.of(context).colorScheme.primary)),
      );

  Widget _heading(String text) => Padding(
        padding: const EdgeInsets.only(top: 24, bottom: 4),
        child: Text(text, style: Theme.of(context).textTheme.titleLarge),
      );

  List<Widget> _body(int i, BuildContext context) {
    final state = app;
    final theme = Theme.of(context);
    switch (i) {
      case 1:
        return [
        Text('Your tracker server', style: theme.textTheme.titleLarge),
        const SizedBox(height: 4),
        Text('Your self-hosted tracker for Continue Watching, library and watched episodes.',
            style: theme.textTheme.bodyMedium),
        const SizedBox(height: 12),
        // No long key to type with a TV remote: get it from your phone.
        Wrap(spacing: 12, runSpacing: 8, children: [
          if (Device.isTv || state.tracker == null)
            FilledButton.tonalIcon(
              autofocus: Device.isTv && state.tracker == null,
              icon: const Icon(Icons.phonelink_setup),
              label: const Text('Set up from another device'),
              onPressed: () async {
                await showReceivePairing(context);
                _url.text = app.trackerUrl;
                _token.text = app.trackerToken;
              },
            ),
          if (state.tracker != null && !Device.isTv)
            OutlinedButton.icon(
              icon: const Icon(Icons.tv),
              label: const Text('Set up another device'),
              onPressed: () => showSendPairing(context),
            ),
          OutlinedButton.icon(
            icon: const Icon(Icons.forward_to_inbox_outlined),
            label: const Text('Join with an invite'),
            onPressed: _joinWithInvite,
          ),
        ]),
        if (state.isFriendLogin) ...[
          const SizedBox(height: 8),
          Row(children: [
            Icon(Icons.verified_user_outlined, size: 18, color: theme.colorScheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text('Signed in with an invite as ${state.activeProfile?.name ?? 'your profile'}. '
                  'The server\'s owner manages the server and addons.',
                  style: theme.textTheme.bodyMedium),
            ),
          ]),
          if (state.activeProfile != null) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              icon: const Icon(Icons.add_to_queue),
              label: const Text('Add another device'),
              onPressed: _inviteMyDevice,
            ),
          ],
        ],
        if (state.tracker != null && !state.isFriendLogin) ...[
          const SizedBox(height: 8),
          FutureBuilder<Map<String, dynamic>?>(
            future: _backupStatus(state),
            builder: (context, snap) {
              final b = snap.data;
              if (b == null) return const SizedBox.shrink();
              final when = DateTime.tryParse('${b['latest'] ?? ''}')?.toLocal();
              String text;
              var warn = false;
              if (when == null) {
                text = 'No server backup yet';
                warn = true;
              } else {
                final ago = DateTime.now().difference(when);
                final agoText = ago.inHours < 1
                    ? '${ago.inMinutes} min ago'
                    : ago.inHours < 48
                        ? '${ago.inHours} h ago'
                        : '${ago.inDays} days ago';
                warn = ago.inHours > 50;
                text = 'Last server backup $agoText  ·  ${b['count']} kept';
              }
              return Row(children: [
                Icon(warn ? Icons.warning_amber : Icons.backup_outlined,
                    size: 18, color: warn ? theme.colorScheme.error : theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
              ]);
            },
          ),
        ],
        if (state.tracker != null && !state.isFriendLogin && state.trackerFeatures.contains('update-now'))
          const ServerUpdateTile(),
        if (state.tracker != null && !state.isFriendLogin && state.trackerFeatures.contains('public-url'))
          const PublicUrlTile(),
        const SizedBox(height: 12),
        TextField(
          controller: _url,
          decoration: const InputDecoration(
            labelText: 'Server address',
            hintText: 'http://100.x.x.x:8090',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _token,
          obscureText: true,
          decoration: const InputDecoration(
            labelText: 'API token',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        Row(children: [
          FilledButton(
            onPressed: _testing ? null : _saveTracker,
            child: Text(_testing ? 'Testing...' : 'Save & test'),
          ),
          const SizedBox(width: 16),
          if (_trackerStatus != null)
            Expanded(
              child: Text(_trackerStatus!,
                  style: TextStyle(
                      color: _trackerStatus == 'Connected'
                          ? Colors.greenAccent
                          : theme.colorScheme.error)),
            ),
        ]),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Sync settings between my devices'),
          subtitle: Text(
              'Addons, playback options, Home layout and AniList login are kept on your tracker'
              '${state.syncStatus.isEmpty ? '' : '  ·  ${state.syncStatus}'}'),
          value: state.syncSettings,
          onChanged: app.setSyncSettings,
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Let my server do the work'),
          subtitle: Text(!state.trackerFeatures.contains('brain')
              ? 'Update your tracker (server release) to use this'
              : !state.syncSettings
                  ? 'Needs "Sync settings between my devices" on'
                  : 'Your server talks to your addons: same picks on every device, and Home, search and '
                      'title pages load from its cache. Falls back to this device if the server can\'t be reached.'),
          value: state.serverBrain,
          onChanged: app.setServerBrain,
        ),
        ];
      case 0:
        return const [PeopleSettings()];
      case 2:
        return [
        if (state.addonsFromMainProfile) ...[
        Text(
          'Every profile on your server uses the main profile\'s addons, and only the main profile can '
          'add, remove or reorder them. Changes reach this device by themselves.',
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 12),
        if (state.loading) const LinearProgressIndicator(),
        for (final url in state.addonUrls) _addonTile(state, url, key: ValueKey(url), canRemove: false),
        ] else ...[
        Text(
          'Paste each addon\'s manifest link (from AIOStreams, AIOMetadata, StremThru, ...). '
          'Order matters: the first addon with details for a title is used.',
          style: theme.textTheme.bodyMedium,
        ),
        if (state.trackerFeatures.contains('shared-addons') && state.syncSettings && state.tracker != null) ...[
          const SizedBox(height: 4),
          Text('Every profile on your server uses this list, and only this profile can change it.',
              style: theme.textTheme.bodySmall),
        ],
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: TextField(
              controller: _addon,
              decoration: const InputDecoration(
                labelText: 'Manifest URL',
                hintText: 'https://.../manifest.json',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (_) => _addAddon(),
            ),
          ),
          const SizedBox(width: 12),
          FilledButton.icon(
              onPressed: _addAddon, icon: const Icon(Icons.add), label: const Text('Add')),
        ]),
        const SizedBox(height: 12),
        if (state.loading) const LinearProgressIndicator(),
        ReorderableListView(
          shrinkWrap: true,
          buildDefaultDragHandles: true,
          physics: const NeverScrollableScrollPhysics(),
          onReorder: (from, to) => app.moveAddon(from, to > from ? to - 1 : to),
          children: [
            for (final url in state.addonUrls)
              _addonTile(state, url, key: ValueKey(url)),
          ],
        ),
        ],
        ];
      case 3:
        return [
        _subheading('Picking streams'),
        SwitchListTile(
          title: const Text('Auto-play the best stream'),
          subtitle: const Text('Starts the best match for this device after a short countdown'),
          value: state.autoPlayBest,
          onChanged: (v) => app.setStreamPrefs(autoPlay: v),
        ),
        ListTile(
          title: const Text('Highest quality to pick'),
          subtitle: Text(state.maxHeight == 0
              ? 'Matches your screen (${state.pickPrefs.effectiveMaxHeight == 2160 ? '4K' : '${state.pickPrefs.effectiveMaxHeight}p'} here)'
              : 'Streams above this are skipped when choosing automatically'),
          trailing: DropdownButton<int>(
            value: state.maxHeight,
            onChanged: (v) => app.setStreamPrefs(maxH: v ?? 0),
            items: const [
              DropdownMenuItem(value: 0, child: Text('Match my screen')),
              DropdownMenuItem(value: 2160, child: Text('4K')),
              DropdownMenuItem(value: 1440, child: Text('1440p')),
              DropdownMenuItem(value: 1080, child: Text('1080p')),
              DropdownMenuItem(value: 720, child: Text('720p')),
            ],
          ),
        ),
        if (state.cachedOnly)
          const ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('Only cached streams'),
            subtitle: Text('This profile only gets streams that play instantly. Set by the server\'s owner'),
          )
        else
          SwitchListTile(
            title: const Text('Skip uncached streams'),
            subtitle: const Text('Only auto-pick streams your debrid can play instantly'),
            value: state.skipUncached,
            onChanged: (v) => app.setStreamPrefs(skipUnc: v),
          ),
        if (!state.cachedOnly && state.trackerFeatures.contains('ready-next'))
          SwitchListTile(
            title: const Text('Get the next episode ready on TorBox'),
            subtitle: const Text('While you watch, if the next episode isn\'t cached, your server has TorBox '
                'start downloading it, so it plays right away instead of waiting'),
            value: state.readyNextOnTorbox,
            onChanged: app.setReadyNextOnTorbox,
          ),
        SwitchListTile(
          title: const Text('Avoid Dolby Vision-only streams'),
          subtitle: const Text('They show wrong colours on most PC screens; DV + HDR is fine'),
          value: state.avoidDvOnly,
          onChanged: (v) => app.setStreamPrefs(avoidDv: v),
        ),
        _subheading('While watching'),
        SwitchListTile(
          title: const Text('Skip intros automatically'),
          subtitle: const Text('Otherwise a "Skip intro" button appears'),
          value: state.autoSkipIntro,
          onChanged: app.setAutoSkipIntro,
        ),
        SwitchListTile(
          title: const Text('Play next episode automatically'),
          subtitle: const Text('Uses a stream from the same source when possible'),
          value: state.autoNextEpisode,
          onChanged: app.setAutoNextEpisode,
        ),
        ListTile(
          enabled: state.autoNextEpisode,
          title: const Text('Ask "Still watching?"'),
          subtitle: const Text('Stops before the next episode when nothing was pressed for this many '
              'episodes in a row, so episodes don\'t keep playing (and counting as watched) if you fall asleep. TV channels wait three times as long'),
          trailing: DropdownButton<int>(
            value: const [0, 1, 2, 3, 4, 5].contains(state.stillWatchingAfter) ? state.stillWatchingAfter : 2,
            onChanged: state.autoNextEpisode ? (v) => app.setStillWatchingAfter(v ?? 2) : null,
            items: const [
              DropdownMenuItem(value: 0, child: Text('Never')),
              DropdownMenuItem(value: 1, child: Text('After 1 episode')),
              DropdownMenuItem(value: 2, child: Text('After 2 episodes')),
              DropdownMenuItem(value: 3, child: Text('After 3 episodes')),
              DropdownMenuItem(value: 4, child: Text('After 4 episodes')),
              DropdownMenuItem(value: 5, child: Text('After 5 episodes')),
            ],
          ),
        ),
        SwitchListTile(
          title: const Text('Skip filler episodes (anime)'),
          subtitle: const Text('Next Up and the next episode skip episodes Anime Filler List marks as filler. '
              'Filler and mixed episodes are tagged in episode lists either way.'),
          value: state.skipFiller,
          onChanged: app.setSkipFiller,
        ),
        SwitchListTile(
          title: const Text('Even out loud scenes'),
          subtitle: Text(Device.android
              ? 'Turns down sudden loud moments in Dolby Digital sound (other sound stays as it is on this device)'
              : 'Turns down sudden loud moments and lifts quiet dialogue'),
          value: state.normalizeAudio,
          onChanged: app.setNormalizeAudio,
        ),
        ListTile(
          title: const Text('Progress bar colour'),
          subtitle: const Text('The bar along the bottom of the player'),
          trailing: Wrap(spacing: 6, children: [
            for (final c in AppState.seekBarColors)
              Tooltip(
                message: '#${c.toRadixString(16).substring(2).toUpperCase()}',
                child: InkResponse(
                  onTap: () => app.setSeekBarColor(c),
                  radius: 18,
                  child: Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: Color(c),
                      shape: BoxShape.circle,
                      border: Border.all(
                          color: state.seekBarColor == c ? Colors.white : Colors.white24,
                          width: state.seekBarColor == c ? 3 : 1),
                    ),
                  ),
                ),
              ),
          ]),
        ),
        _subheading('Title pages'),
        SwitchListTile(
          title: const Text('Background trailers on title pages'),
          subtitle: const Text('Netflix-style: a muted trailer plays behind the artwork (uses more data). On TVs, the artwork slowly zooms instead'),
          value: state.bgTrailers,
          onChanged: app.setBgTrailers,
        ),
        _subheading('This device only'),
        SwitchListTile(
          title: const Text('Hardware video decoding'),
          subtitle: const Text('This device only. Turn off if some videos show a garbled, '
              'striped picture (some TV sticks); costs more battery and CPU'),
          value: state.hardwareDecoding,
          onChanged: app.setHardwareDecoding,
        ),
        if (Upscale.supported) ...[
          ListTile(
            title: const Text('Anime upscaling (Anime4K)'),
            subtitle: Text(state.hardwareDecoding
                ? 'Sharpens line art and upscales to your screen on the graphics card. '
                    'U in the player turns it on or off for that video'
                : 'Needs hardware decoding (above)'),
            trailing: DropdownButton<String>(
              value: const ['off', 'anime', 'all'].contains(state.upscaleWhen) ? state.upscaleWhen : 'anime',
              onChanged: state.hardwareDecoding ? (v) => app.setUpscale(when: v ?? 'anime') : null,
              items: const [
                DropdownMenuItem(value: 'anime', child: Text('Anime only')),
                DropdownMenuItem(value: 'all', child: Text('Everything')),
                DropdownMenuItem(value: 'off', child: Text('Off')),
              ],
            ),
          ),
          ListTile(
            enabled: state.hardwareDecoding && state.upscaleWhen != 'off',
            title: const Text('Upscaling style'),
            subtitle: const Text('A suits most anime; B is softer; C cleans up older or low-resolution video'),
            trailing: DropdownButton<String>(
              value: Upscale.presets.containsKey(state.upscaleMode) ? state.upscaleMode : 'A',
              onChanged: state.hardwareDecoding ? (v) => app.setUpscale(mode: v ?? 'A') : null,
              items: [
                for (final m in Upscale.presets.keys)
                  DropdownMenuItem(value: m, child: Text(Upscale.presetNames[m]!)),
              ],
            ),
          ),
        ],
        if (Device.isTv)
          SwitchListTile(
            title: const Text('Match the video\'s frame rate'),
            subtitle: const Text('Switches the TV to 24 Hz for films (and other rates to match), so '
                'camera pans don\'t judder. On Fire TV, also turn on Match Original Frame Rate in '
                'Settings > Display & Sounds > Display'),
            value: state.matchFrameRate,
            onChanged: app.setMatchFrameRate,
          ),
        if (state.badReleases.isNotEmpty)
          ListTile(
            title: Text('Skipped releases on this device (${state.badReleases.length})'),
            subtitle: Text(state.badReleases.map((k) => k.split(':').skip(1).join(':')).join(', '),
                maxLines: 2, overflow: TextOverflow.ellipsis),
            trailing: TextButton(onPressed: app.clearBadReleases, child: const Text('Clear')),
          ),
        ];
      case 4:
        return [
        ListTile(
          title: const Text('Preferred audio language'),
          subtitle: const Text('Picked automatically when a video has it'),
          trailing: DropdownButton<String>(
            value: state.audioLang,
            onChanged: (v) => app.setAudioLang(v ?? ''),
            items: [
              const DropdownMenuItem(value: '', child: Text('Video default')),
              for (final l in languages) DropdownMenuItem(value: l.code, child: Text(l.name)),
            ],
          ),
        ),
        ListTile(
          title: const Text('Preferred subtitles'),
          subtitle: const Text('Uses subtitles inside the video file'),
          trailing: DropdownButton<String>(
            value: state.subtitleLang,
            onChanged: (v) => app.setSubtitleLang(v ?? ''),
            items: [
              const DropdownMenuItem(value: '', child: Text('Video default')),
              const DropdownMenuItem(value: 'off', child: Text('Off')),
              for (final l in languages) DropdownMenuItem(value: l.code, child: Text(l.name)),
            ],
          ),
        ),
        SwitchListTile(
          title: const Text('Only show subtitles when the audio isn\'t my language'),
          subtitle: Text(state.audioLang.isEmpty
              ? 'Pick a preferred audio language above to use this'
              : 'Subtitles turn off when the audio is in your language (keeping "Signs & Songs" '
                  'if there are any), and come on for other languages'),
          value: state.subsOnlyForeign,
          onChanged: app.setSubsOnlyForeign,
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Per-show languages'),
          subtitle: Text(state.showLangs.isEmpty
              ? 'Change audio or subtitles while watching a show and it\'s remembered for that show'
              : 'Remembered for ${state.showLangs.length} shows'),
          trailing: state.showLangs.isEmpty
              ? null
              : TextButton(onPressed: () => app.clearShowLangs(), child: const Text('Reset all')),
        ),
        ];
      case 5:
        return [
        Text('Home', style: theme.textTheme.titleLarge),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Customize Home rows'),
          subtitle: const Text('Reorder or hide rows'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context)
              .push(MaterialPageRoute(builder: (_) => const CustomizeHomeScreen())),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Hidden titles'),
          subtitle: Text(state.hiddenTitles.isEmpty
              ? 'Right-click a poster → Not interested to hide it from your rows'
              : '${state.hiddenTitles.length} hidden from your rows and Surprise me'),
          trailing: state.hiddenTitles.isEmpty
              ? null
              : TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (d) => AlertDialog(
                      title: const Text('Hidden titles'),
                      content: SizedBox(
                        width: 420,
                        height: 400,
                        child: ListenableBuilder(
                          listenable: app,
                          builder: (context, _) => ListView(children: [
                            for (final e in app.hiddenTitles.entries)
                              ListTile(
                                title: Text(e.value),
                                trailing: TextButton(
                                  onPressed: () => app.setHidden(e.key, e.value, false),
                                  child: const Text('Show again'),
                                ),
                              ),
                          ]),
                        ),
                      ),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Done')),
                      ],
                    ),
                  ),
                  child: const Text('Manage'),
                ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Notify me about new episodes'),
          subtitle: Text('When a show in your library or that you\'re watching gets a new episode '
              '(${Desktop.supported ? 'while the app is open or in the tray' : 'even with the app closed'})'),
          value: state.notifyNewEpisodes,
          onChanged: app.setNotifyNewEpisodes,
        ),
        const Divider(height: 48),
        const RatingsSettings(),
        ];
      case 6:
        return const [
          AniListSettings(),
          Divider(height: 48),
          TmdbSettings(),
          Divider(height: 48),
          DebridSettings(),
          Divider(height: 48),
          SkipShareSettings(),
        ];
      case 7:
        return [
        Text('Downloads', style: theme.textTheme.titleLarge),
        const SizedBox(height: 8),
        if (Device.android)
          Text('Downloads are saved in Stream Player\'s own storage on this device and play from the '
              'Downloads tab. Removing the app removes them too.',
              style: theme.textTheme.bodyMedium)
        else ...[
        Row(children: [
          Expanded(
            child: TextField(
              controller: _dlFolder,
              decoration: InputDecoration(
                labelText: 'Download folder',
                hintText: DownloadManager.defaultFolder,
                border: const OutlineInputBorder(),
              ),
              onSubmitted: app.setDownloadFolder,
            ),
          ),
          const SizedBox(width: 12),
          FilledButton(
            onPressed: () {
              app.setDownloadFolder(_dlFolder.text);
              ScaffoldMessenger.of(context)
                  .showSnackBar(const SnackBar(content: Text('Download folder saved')));
            },
            child: const Text('Save'),
          ),
          const SizedBox(width: 8),
          OutlinedButton(onPressed: () => app.downloads.openFolder(), child: const Text('Open')),
        ]),
        const SizedBox(height: 4),
        Text('Leave empty for ${DownloadManager.defaultFolder}. Applies to new downloads.',
            style: theme.textTheme.bodySmall),
        ],
        _heading('Problems'),
        const ProblemReportTile(),
        if (Desktop.supported) ...[
          _heading('Windows'),
          StatefulBuilder(
            builder: (context, setLocal) => Column(children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Keep running in the tray when closed'),
                subtitle: const Text(
                    'The X button hides the window; downloads and new-episode alerts keep going. Quit from the tray icon.'),
                value: Desktop.instance.closeToTray,
                onChanged: (v) async {
                  await Desktop.instance.setCloseToTray(v);
                  setLocal(() {});
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Start with Windows'),
                subtitle: const Text('Starts quietly in the tray when you sign in'),
                value: Desktop.instance.startWithWindows,
                onChanged: (v) async {
                  await Desktop.instance.setStartWithWindows(v);
                  setLocal(() {});
                },
              ),
            ]),
          ),
        ],
        ];
      default:
        return [
        Text(kBuildNumber > 0 ? 'You have build $kBuildNumber.' : 'Development build (updates off).',
            style: theme.textTheme.bodyMedium),
        SwitchListTile(
          title: const Text('Check for updates when the app starts'),
          value: state.autoCheckUpdates,
          onChanged: app.setAutoCheckUpdates,
        ),
        TextField(
          controller: _ghToken,
          obscureText: true,
          decoration: InputDecoration(
            labelText: state.trackerFeatures.contains('updates')
                ? 'GitHub token (not needed: your server handles updates)'
                : 'GitHub token (only needed while the repo is private)',
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        Row(children: [
          FilledButton(
            onPressed: _checking || !Updater.supported ? null : _checkUpdates,
            child: Text(_checking ? 'Checking...' : 'Check now'),
          ),
          const SizedBox(width: 16),
          if (_updateStatus != null) Expanded(child: Text(_updateStatus!)),
        ]),
        ];
    }
  }

  Widget _addonTile(AppState state, String url, {required Key key, bool canRemove = true}) {
    final manifest = state.manifests.where((m) => m.transportUrl == url).firstOrNull;
    final error = state.addonErrors[url];
    // A friend's app uses your addons but never shows their links: an addon
    // link lets anyone stream with your setup.
    final hide = state.isFriendLogin;
    final display = hide
        ? 'Added by the server\'s owner'
        : url.length > 70
            ? '${url.substring(0, 40)}...${url.substring(url.length - 25)}'
            : url;
    return ListTile(
      key: key,
      leading: Icon(error != null ? Icons.error_outline : Icons.extension,
          color: error != null ? Theme.of(context).colorScheme.error : null),
      title: Text(manifest?.name ?? (error != null ? 'Failed to load' : 'Loading...')),
      subtitle: Text(error != null ? '$error\n$display' : display, maxLines: error != null ? 3 : 1, overflow: TextOverflow.ellipsis),
      trailing: Padding(
        // Room for the drag handle when the list can be reordered.
        padding: EdgeInsets.only(right: canRemove ? 32 : 0),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (!hide)
          IconButton(
            tooltip: 'Copy manifest link',
            icon: const Icon(Icons.copy),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: url));
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Copied ${manifest?.name ?? 'the manifest link'}')));
            },
          ),
          if (canRemove)
            IconButton(
              tooltip: 'Remove',
              icon: const Icon(Icons.delete_outline),
              onPressed: () => app.removeAddon(url),
            ),
        ]),
      ),
    );
  }
}

/// The server's public address (Tailscale Funnel): invites use it, and
/// friends' apps switch to it, so friends don't need Tailscale.
class PublicUrlTile extends StatefulWidget {
  const PublicUrlTile({super.key});

  @override
  State<PublicUrlTile> createState() => _PublicUrlTileState();
}

class _PublicUrlTileState extends State<PublicUrlTile> {
  late final _c = TextEditingController(text: context.read<AppState>().publicUrl);
  String? _msg;
  bool _busy = false;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      await context.read<AppState>().setPublicUrl(_c.text);
      _msg = _c.text.trim().isEmpty
          ? 'Cleared. Friends use your Tailscale address again.'
          : 'Saved. New invites use it, and friends\' apps switch to it by themselves.';
    } catch (e) {
      _msg = '$e'.replaceFirst('Exception: ', '');
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    if (_c.text.isEmpty && app.publicUrl.isNotEmpty && _msg == null) _c.text = app.publicUrl;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: TextField(
              controller: _c,
              decoration: const InputDecoration(
                labelText: 'Address for friends (Tailscale Funnel)',
                hintText: 'https://nucbox.tail1234.ts.net',
                helperText: 'With this set, friends only need Stream Player and their invite link',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (_) => _save(),
            ),
          ),
          const SizedBox(width: 12),
          FilledButton(onPressed: _busy ? null : _save, child: const Text('Save')),
        ]),
        if (_msg != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_msg!, style: theme.textTheme.bodySmall),
          ),
      ]),
    );
  }
}
