import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../channels.dart';
import '../device.dart';
import '../lists.dart';
import '../nav.dart';
import '../settings.dart';
import '../theme.dart';
import '../wake.dart';
import '../widgets/list_dialogs.dart';
import 'tune_screen.dart';

String _why(Object e) => '$e'.replaceFirst('Exception: ', '');

String clockTime(BuildContext context, DateTime t) => TimeOfDay.fromDateTime(t).format(context);

void openChannels(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ChannelsScreen()));

/// Asks again on a timer while the page is showing: often while channels are
/// being set up, once a minute otherwise.
mixin _Refreshing<T extends StatefulWidget> on State<T> {
  Timer? _timer;
  DateTime _asked = DateTime.fromMillisecondsSinceEpoch(0);
  bool _onTop = true;

  bool get settingUp;
  Future<void> refresh();

  @override
  void initState() {
    super.initState();
    _again();
    _timer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
      final wait = settingUp ? 4 : 60;
      if (DateTime.now().difference(_asked).inSeconds >= wait) {
        _again();
      } else {
        setState(() {}); // progress, and what's on, move with the clock
      }
    });
  }

  /// Back from watching (or another page): programmes may have moved or been
  /// swapped meanwhile.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final top = ModalRoute.of(context)?.isCurrent ?? true;
    if (top && !_onTop) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _again();
      });
    }
    _onTop = top;
  }

  Future<void> _again() {
    _asked = DateTime.now();
    return refresh();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

// ---------------------------------------------------------------- the guide

/// TV channels: each channel with what's on now and the rest of the day.
class ChannelsScreen extends StatefulWidget {
  const ChannelsScreen({super.key});

  @override
  State<ChannelsScreen> createState() => _ChannelsScreenState();
}

class _ChannelsScreenState extends State<ChannelsScreen> with _Refreshing {
  List<TvChannel>? _channels;
  String? _error;

  @override
  bool get settingUp => _channels?.any((c) => c.loading > 0) ?? false;

  @override
  Future<void> refresh() async {
    final t = context.read<AppState>().tracker;
    if (t == null) return;
    try {
      final got = [for (final c in await t.channels()) TvChannel.fromJson(c)];
      if (mounted) {
        setState(() {
          _channels = got;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = _why(e));
    }
  }

  Future<void> _go(Future<void> Function() what) async {
    await what();
    if (mounted) await _again();
  }

  Future<void> _new() => _go(() => Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => NewChannelScreen(hasToonami: _channels?.any((c) => c.preset == 'toonami') ?? false))));

  @override
  Widget build(BuildContext context) {
    final channels = _channels;
    final now = DateTime.now();
    return Scaffold(
      appBar: AppBar(title: const Text('TV channels'), actions: [
        FilledButton.icon(
          autofocus: Device.isTv && (channels?.isEmpty ?? false),
          onPressed: _new,
          icon: const Icon(Icons.add),
          label: const Text('New channel'),
        ),
        const SizedBox(width: 16),
      ]),
      body: channels == null
          ? _error != null
              ? ServerDownCard(error: _error, onRetry: _again)
              : const Center(child: CircularProgressIndicator())
          : channels.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.live_tv, size: 56, color: Sp.muted),
                      const SizedBox(height: 16),
                      const Text(
                        'Flip to a channel and land in the middle of whatever\'s on.\n'
                        'Tap New channel to add Toonami, or make one from a list or a category.',
                        textAlign: TextAlign.center,
                      ),
                    ]),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.only(bottom: 32),
                  itemCount: channels.length,
                  itemBuilder: (context, i) => _ChannelRow(
                    key: ValueKey(channels[i].id),
                    channel: channels[i],
                    now: now,
                    autofocus: i == 0,
                    onWatch: () => _go(() => watchChannel(context, channels[i], channels)),
                    onOpen: () => _go(() => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => ChannelScreen(id: channels[i].id, name: channels[i].name, all: channels)))),
                  ),
                ),
    );
  }
}

/// One channel: its name, then its day from left to right.
class _ChannelRow extends StatelessWidget {
  final TvChannel channel;
  final DateTime now;
  final bool autofocus;
  final VoidCallback onWatch, onOpen;
  const _ChannelRow(
      {super.key,
      required this.channel,
      required this.now,
      required this.autofocus,
      required this.onWatch,
      required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final slots = channel.from(now);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
        child: Row(children: [
          Flexible(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(channel.name,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleLarge),
              Text(channel.status(), style: theme.textTheme.bodySmall?.copyWith(color: Sp.muted)),
            ]),
          ),
          const SizedBox(width: 12),
          // Close to the name, so up and down on a remote stay on the left,
          // with what's on now.
          TextButton.icon(
            onPressed: onOpen,
            icon: const Icon(Icons.calendar_view_day_outlined, size: 18),
            label: const Text('Schedule & shows'),
          ),
        ]),
      ),
      if (channel.loading > 0)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: LinearProgressIndicator(value: channel.of == 0 ? null : (channel.of - channel.loading) / channel.of),
        ),
      if (slots.isNotEmpty)
        SizedBox(
          height: 148,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: slots.length,
            itemBuilder: (context, i) => _SlotTile(
              slot: slots[i],
              now: now,
              autofocus: autofocus && i == 0,
              onTap: i == 0 ? onWatch : () => openDetails(context, slots[i].type, slots[i].metaId),
            ),
          ),
        ),
    ]);
  }
}

class _SlotTile extends StatefulWidget {
  final ChannelSlot slot;
  final DateTime now;
  final bool autofocus;
  final VoidCallback onTap;
  const _SlotTile({required this.slot, required this.now, required this.autofocus, required this.onTap});

  @override
  State<_SlotTile> createState() => _SlotTileState();
}

class _SlotTileState extends State<_SlotTile> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.slot;
    final theme = Theme.of(context);
    final on = s.isOn(widget.now);
    return Padding(
      padding: const EdgeInsets.all(4),
      child: Material(
        color: on ? Sp.inkHighest : Sp.inkHigh,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          autofocus: widget.autofocus,
          onTap: widget.onTap,
          onFocusChange: (f) => setState(() => _focused = f),
          child: Container(
            width: on ? 320 : 230,
            foregroundDecoration: _focused
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Sp.amber, width: Device.isTv ? 4 : 3))
                : null,
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (s.poster != null)
                SizedBox(
                  width: on ? 92 : 64,
                  child: Image.network(s.poster!,
                      fit: BoxFit.cover, cacheWidth: 200, errorBuilder: (context, error, stack) => const SizedBox()),
                ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(on ? 'On now' : clockTime(context, s.starts),
                        maxLines: 1,
                        style: theme.textTheme.labelMedium
                            ?.copyWith(color: on ? Sp.amber : Sp.muted, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text(s.show,
                        maxLines: on ? 2 : 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                    if (s.line.isNotEmpty)
                      Text(s.line, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
                    if (s.instead != null)
                      Text('Instead of ${s.instead}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(color: Sp.muted)),
                    if (on) ...[
                      const Spacer(),
                      Row(children: [
                        const Icon(Icons.play_arrow, size: 18, color: Sp.amber),
                        const SizedBox(width: 4),
                        Expanded(child: LinearProgressIndicator(value: s.part(widget.now), minHeight: 4)),
                        const SizedBox(width: 8),
                        Text('until ${clockTime(context, s.ends)}', style: theme.textTheme.bodySmall),
                      ]),
                    ],
                  ]),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- one channel

/// A channel's day, top to bottom, and the shows on it.
class ChannelScreen extends StatefulWidget {
  final int id;
  final String name;

  /// All your channels, for changing channel while watching this one.
  final List<TvChannel> all;
  const ChannelScreen({super.key, required this.id, required this.name, required this.all});

  @override
  State<ChannelScreen> createState() => _ChannelScreenState();
}

class _ChannelScreenState extends State<ChannelScreen> with _Refreshing {
  TvChannel? _channel;
  String? _error;
  bool _busy = false;

  @override
  bool get settingUp => (_channel?.loading ?? 0) > 0 || (_channel?.checking ?? 0) > 0;

  @override
  Future<void> refresh() async {
    final t = context.read<AppState>().tracker;
    if (t == null) return;
    try {
      final m = await t.channel(widget.id);
      if (!mounted) return;
      setState(() {
        _error = m == null ? 'That channel was deleted' : null;
        if (m != null) _channel = TvChannel.fromJson(m);
      });
    } catch (e) {
      if (mounted) setState(() => _error = _why(e));
    }
  }

  void _toast(String text, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), action: action));
  }

  Future<bool> _change(Future<void> Function() what) async {
    if (_busy) return false;
    setState(() => _busy = true);
    try {
      await what();
      await _again();
      return true;
    } catch (e) {
      _toast('Couldn\'t do that: ${_why(e)}');
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setShow(ChannelShow s, bool on) async {
    final t = context.read<AppState>().tracker!;
    if (await _change(() => t.setChannelShow(widget.id, s.id, on: on))) {
      _toast(on ? '${s.name} is back on ${_channel?.name}' : 'Took ${s.name} off ${_channel?.name}',
          action: on ? null : SnackBarAction(label: 'Undo', onPressed: () => _setShow(s, true)));
    }
  }

  Future<void> _menu(String choice) async {
    final c = _channel;
    final t = context.read<AppState>().tracker;
    if (c == null || t == null) return;
    switch (choice) {
      case 'rename':
        final name = await askListName(context, title: 'Rename channel', name: c.name, ok: 'Rename');
        if (name != null) await _change(() => t.updateChannel(c.id, name: name));
      case 'audio':
        await _change(() => t.updateChannel(c.id, myAudio: !c.myAudio));
      case 'delete':
        final sure = await showDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
            title: Text('Delete ${c.name}?'),
            content: const Text('Only the channel goes. Your lists, library and what you\'ve watched stay.'),
            actions: [
              TextButton(autofocus: true, onPressed: () => Navigator.pop(d, false), child: const Text('Keep it')),
              FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Delete')),
            ],
          ),
        );
        if (sure != true || !mounted) return;
        final nav = Navigator.of(context);
        try {
          await t.deleteChannel(c.id);
          if (mounted) nav.pop();
        } catch (e) {
          _toast('Couldn\'t delete it: ${_why(e)}');
        }
    }
  }

  PopupMenuItem<String> _item(String value, IconData icon, String label) => PopupMenuItem(
      value: value,
      child: Row(children: [Icon(icon, size: 20), const SizedBox(width: 12), Flexible(child: Text(label))]));

  @override
  Widget build(BuildContext context) {
    final c = _channel;
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text(c?.name ?? widget.name),
          bottom: const TabBar(tabs: [Tab(text: 'Schedule'), Tab(text: 'Shows')]),
          actions: [
            if (c != null) ...[
              if (c.slots.isNotEmpty)
                FilledButton.icon(
                  autofocus: Device.isTv,
                  onPressed: () => watchChannel(context, c, widget.all),
                  icon: const Icon(Icons.live_tv, size: 18),
                  label: const Text('Watch'),
                ),
              PopupMenuButton<String>(
                tooltip: 'More',
                enabled: !_busy,
                onSelected: _menu,
                itemBuilder: (_) => [
                  _item('audio', c.myAudio ? Icons.check_box_outlined : Icons.check_box_outline_blank,
                      'Anime only in my audio language'),
                  _item('rename', Icons.drive_file_rename_outline, 'Rename'),
                  _item('delete', Icons.delete_outline, 'Delete channel'),
                ],
              ),
            ],
            const SizedBox(width: 8),
          ],
        ),
        body: c == null
            ? _error != null
                ? ServerDownCard(error: _error, onRetry: _again)
                : const Center(child: CircularProgressIndicator())
            : TabBarView(children: [_schedule(context, c), _shows(context, c)]),
      ),
    );
  }

  Widget _schedule(BuildContext context, TvChannel c) {
    final theme = Theme.of(context);
    final now = DateTime.now();
    final slots = c.from(now);
    if (slots.isEmpty) return Center(child: Text(_error ?? c.status()));
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: slots.length,
      itemBuilder: (context, i) {
        final s = slots[i];
        final on = s.isOn(now);
        final newDay = i > 0 && s.starts.day != slots[i - 1].starts.day;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (newDay)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
              child: Text('Tomorrow', style: theme.textTheme.titleMedium?.copyWith(color: Sp.amber)),
            ),
          ListTile(
            selected: on,
            leading: SizedBox(
              width: 76,
              child: Text(on ? 'On now' : clockTime(context, s.starts),
                  style: theme.textTheme.bodyMedium?.copyWith(
                      color: on ? Sp.amber : Sp.muted, fontWeight: on ? FontWeight.w700 : null)),
            ),
            title: Text(s.show, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: s.line.isEmpty && s.instead == null
                ? null
                : Text([if (s.line.isNotEmpty) s.line, if (s.instead != null) 'instead of ${s.instead}'].join('  ·  '),
                    maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: on ? const Icon(Icons.play_arrow, color: Sp.amber) : null,
            onTap: () => on ? watchChannel(context, c, widget.all) : openDetails(context, s.type, s.metaId),
          ),
        ]);
      },
    );
  }

  Widget _shows(BuildContext context, TvChannel c) {
    final theme = Theme.of(context);
    return ListView(padding: const EdgeInsets.only(bottom: 32), children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
        child: Text(
          [
            c.status(),
            if (c.listId != null) 'follows your list',
            'each day starts at 4 PM',
          ].join('  ·  '),
          style: theme.textTheme.bodyMedium?.copyWith(color: Sp.muted),
        ),
      ),
      for (final s in c.lineup)
        ListTile(
          enabled: s.airs || s.removed,
          leading: SizedBox(
            width: 40,
            height: 56,
            child: s.poster == null
                ? const Icon(Icons.tv, color: Sp.muted)
                : ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: Image.network(s.poster!,
                        fit: BoxFit.cover,
                        cacheWidth: 100,
                        errorBuilder: (context, error, stack) => const Icon(Icons.tv, color: Sp.muted)),
                  ),
          ),
          title: Text(s.name, style: s.airs ? null : const TextStyle(color: Sp.muted)),
          subtitle: Text(s.note),
          trailing: s.removed
              ? TextButton(onPressed: _busy ? null : () => _setShow(s, true), child: const Text('Put back'))
              : TextButton(onPressed: _busy ? null : () => _setShow(s, false), child: const Text('Take off')),
        ),
    ]);
  }
}

// ---------------------------------------------------------------- new channel

class NewChannelScreen extends StatefulWidget {
  final bool hasToonami;
  const NewChannelScreen({super.key, required this.hasToonami});

  @override
  State<NewChannelScreen> createState() => _NewChannelScreenState();
}

class _NewChannelScreenState extends State<NewChannelScreen> {
  static const _ideas = ['90s anime', 'Superhero shows', 'Heist shows', '80s action movies', 'Cooking anime'];
  final _text = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    context.read<AppState>().refreshLists();
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _make(String name, {String preset = '', int? listId, String query = ''}) async {
    final t = context.read<AppState>().tracker;
    if (t == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final nav = Navigator.of(context);
    try {
      await t.createChannel(name, preset: preset, listId: listId, query: query);
      if (mounted) nav.pop();
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = _why(e);
        });
      }
    }
  }

  void _typed([String? idea]) {
    if (idea != null) _text.text = idea;
    final q = _text.text.trim();
    if (q.length >= 2) _make(listNameFor(q), query: q);
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);
    final lists = app.lists.where((l) => l.count > 0).toList();
    Widget title(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 8), child: Text(t, style: theme.textTheme.titleMedium));
    return Scaffold(
      appBar: AppBar(title: const Text('New channel')),
      body: ListView(padding: const EdgeInsets.only(bottom: 32), children: [
        if (_busy) const LinearProgressIndicator(),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
            child: Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          ),
        if (!widget.hasToonami) ...[
          title('Ready-made'),
          ListTile(
            autofocus: Device.isTv,
            enabled: !_busy,
            leading: const Icon(Icons.live_tv),
            title: const Text('Toonami'),
            subtitle: const Text('The shows Cartoon Network\'s Toonami had from 1997 to 2008'),
            trailing: const Icon(Icons.add),
            onTap: () => _make('Toonami', preset: 'toonami'),
          ),
        ],
        title('Type a category'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: TextField(
            controller: _text,
            enabled: !_busy,
            textInputAction: TextInputAction.go,
            decoration: InputDecoration(
              hintText: 'Like "90s anime"',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(tooltip: 'Make the channel', icon: const Icon(Icons.add), onPressed: _typed),
            ),
            onSubmitted: (_) => _typed(),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            for (final i in _ideas) ActionChip(label: Text(i), onPressed: _busy ? null : () => _typed(i)),
          ]),
        ),
        if (lists.isNotEmpty) title('From one of your lists'),
        for (final l in lists)
          ListTile(
            enabled: !_busy,
            leading: const Icon(Icons.playlist_play),
            title: Text(l.name),
            subtitle: Text(l.count == 1 ? '1 title' : '${l.count} titles'),
            trailing: const Icon(Icons.add),
            onTap: () => _make(l.name, listId: l.id),
          ),
      ]),
    );
  }
}
