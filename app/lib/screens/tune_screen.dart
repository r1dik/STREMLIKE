import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../channels.dart';
import '../desktop.dart';
import '../device.dart';
import '../settings.dart';
import '../theme.dart';
import 'player_screen.dart';

/// Opens a channel on what's playing there now.
Future<void> watchChannel(BuildContext context, TvChannel channel, List<TvChannel> all) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => TuneScreen(channel: channel, all: all)));

/// The player for what a channel has on. [auto]: the one before it ended and
/// this follows by itself (for "Still watching?").
Route<void> channelPlayer(ChannelPlay play, {bool fullscreen = false, bool auto = false}) {
  final slot = play.tuned.slot;
  return MaterialPageRoute(
    builder: (_) => PlayerScreen(
      args: PlayerArgs(
        type: slot.type,
        metaId: slot.metaId,
        videoId: slot.videoId,
        meta: null,
        stream: play.tuned.streams.first,
        alternatives: play.tuned.streams,
        displayTitle: '${play.channel.name}  ·  ${slot.show}  ${slot.line}'.trim(),
        showName: slot.show,
        poster: slot.poster,
        season: slot.season,
        episode: slot.episode,
        fullscreen: fullscreen,
        channel: play,
        autoPlayed: auto,
      ),
    ),
  );
}

/// Between channels and programmes: finds the streams, then the player takes
/// over. Up / down (or Page Up / Page Down) keep flipping while it loads.
class TuneScreen extends StatefulWidget {
  final TvChannel channel;
  final List<TvChannel> all;

  /// The programme that just ended (the one following it is played).
  final int? after;

  /// The programme that wouldn't play on this device.
  final int? failed;
  final int failures;
  final bool fullscreen;

  const TuneScreen({
    super.key,
    required this.channel,
    required this.all,
    this.after,
    this.failed,
    this.failures = 0,
    this.fullscreen = false,
  });

  @override
  State<TuneScreen> createState() => _TuneScreenState();
}

class _TuneScreenState extends State<TuneScreen> {
  late TvChannel _channel = widget.channel;
  late int? _after = widget.after, _failed = widget.failed;
  int _ask = 0; // answers for a channel you've flipped past are dropped
  bool _playing = false; // on to the player
  String? _problem;
  Timer? _settle;

  @override
  void initState() {
    super.initState();
    _tune();
  }

  @override
  void dispose() {
    _settle?.cancel();
    if (!_playing && widget.fullscreen) Desktop.instance.holdFullScreen(false);
    super.dispose();
  }

  Future<void> _tune() async {
    final ask = ++_ask;
    setState(() => _problem = null);
    final app = context.read<AppState>();
    final channel = _channel;
    String problem;
    try {
      final t = await tuneTo(app, channel, after: _after, failed: _failed);
      if (!mounted || ask != _ask) return;
      if (t.streams.isNotEmpty) {
        _playing = true;
        Navigator.of(context).pushReplacement(channelPlayer(
            ChannelPlay(
                channel: channel, all: widget.all, tuned: t, failures: channel.id == widget.channel.id ? widget.failures : 0),
            fullscreen: widget.fullscreen,
            auto: _after != null || _failed != null));
        return;
      }
      problem = t.problem ?? 'Nothing ready to play was found';
    } catch (e) {
      problem = e is TimeoutException ? 'Your server took too long to answer' : '$e'.replaceFirst('Exception: ', '');
    }
    if (mounted && ask == _ask) setState(() => _problem = problem);
  }

  void _flip(int step) {
    if (widget.all.length < 2) return;
    _ask++;
    setState(() {
      _channel = channelAfter(widget.all, _channel, step);
      _after = _failed = null;
      _problem = null;
    });
    // Flipping past a few: only look for streams where you stop.
    _settle?.cancel();
    _settle = Timer(const Duration(milliseconds: 600), _tune);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final buttons = _problem != null; // then up / down is for them
    if (k == LogicalKeyboardKey.pageUp || k == LogicalKeyboardKey.channelUp ||
        (!buttons && k == LogicalKeyboardKey.arrowUp)) {
      _flip(1);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.pageDown || k == LogicalKeyboardKey.channelDown ||
        (!buttons && k == LogicalKeyboardKey.arrowDown)) {
      _flip(-1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final on = _channel.from(DateTime.now()).firstOrNull;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: Stack(children: [
          Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(32),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(_channel.name.toUpperCase(),
                    textAlign: TextAlign.center, style: Sp.title(MediaQuery.sizeOf(context).width < 600 ? 48 : 84)),
                const SizedBox(height: 16),
                if (_problem != null) ...[
                  Text(_problem!, textAlign: TextAlign.center, style: theme.textTheme.bodyLarge),
                  const SizedBox(height: 20),
                  Wrap(alignment: WrapAlignment.center, spacing: 12, runSpacing: 8, children: [
                    FilledButton.icon(
                      autofocus: true,
                      onPressed: _tune,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Try again'),
                    ),
                    if (widget.all.length > 1)
                      OutlinedButton(onPressed: () => _flip(1), child: const Text('Next channel')),
                    TextButton(onPressed: () => Navigator.of(context).maybePop(), child: const Text('Back to the guide')),
                  ]),
                ] else ...[
                  if (_after == null && _failed == null && on != null)
                    Text([on.show, on.line].where((s) => s.isNotEmpty).join('  ·  '),
                        textAlign: TextAlign.center, style: theme.textTheme.bodyLarge),
                  const SizedBox(height: 24),
                  const CircularProgressIndicator(),
                  if (widget.all.length > 1 && !Device.touch) ...[
                    const SizedBox(height: 24),
                    Text(Device.isTv ? '▲ ▼ to change channel' : 'Page Up / Page Down to change channel',
                        style: theme.textTheme.bodySmall?.copyWith(color: Sp.muted)),
                  ],
                ],
              ]),
            ),
          ),
          if (!Device.isTv)
            SafeArea(
              child: IconButton(
                tooltip: 'Back',
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.arrow_back),
              ),
            ),
        ]),
      ),
    );
  }
}
