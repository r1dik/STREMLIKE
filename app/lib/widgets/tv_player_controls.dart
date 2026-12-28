import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';

import '../settings.dart';

/// A button in the TV player's menu.
class TvAction {
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  const TvAction(this.label, this.icon, this.onTap);
}

/// Player controls for a TV remote (Fire TV / Android TV).
///
/// Menu hidden: OK = play/pause (or the Skip / Next button on screen),
/// left/right = 10 s back/forward, rewind/fast-forward = 30 s,
/// up/down = open the menu. Back closes the menu, then leaves the player.
/// On a TV channel: up/down = change channel, OK = open the menu.
class TvPlayerControls extends StatefulWidget {
  final Player player;
  final String title;
  final List<TvAction> actions;

  /// OK pressed with the menu hidden: return true if something on screen
  /// (Skip intro, Next episode) took it.
  final bool Function() onSelect;

  /// Up pressed with the menu hidden: true if a card on screen took it.
  final bool Function()? onUp;

  /// Watching a TV channel: up / down (1 / -1) changes channel, and OK opens
  /// the menu.
  final void Function(int step)? onChannel;

  /// The remote is on a card over the video.
  final bool Function()? cardFocused;

  const TvPlayerControls({
    super.key,
    required this.player,
    required this.title,
    required this.actions,
    required this.onSelect,
    this.onUp,
    this.onChannel,
    this.cardFocused,
  });

  @override
  State<TvPlayerControls> createState() => TvPlayerControlsState();
}

class TvPlayerControlsState extends State<TvPlayerControls> {
  final _root = FocusNode(debugLabel: 'tv-player');
  final _bar = FocusNode(debugLabel: 'tv-seekbar');
  final List<FocusNode> _buttons = [FocusNode(debugLabel: 'tv-btn-0')];

  FocusNode _node(int i) {
    while (_buttons.length <= i) {
      _buttons.add(FocusNode(debugLabel: 'tv-btn-${_buttons.length}'));
    }
    return _buttons[i];
  }
  bool _visible = false;
  Timer? _hide;
  // Seeking with the remote: show where you'll land before jumping.
  Duration? _seekTarget;
  Timer? _seekCommit;

  Player get p => widget.player;

  @override
  void dispose() {
    _hide?.cancel();
    _seekCommit?.cancel();
    _root.dispose();
    _bar.dispose();
    for (final b in _buttons) {
      b.dispose();
    }
    super.dispose();
  }

  void _show({bool focusMenu = false, bool focusBar = false}) {
    setState(() => _visible = true);
    _armHide();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (focusMenu) _buttons.first.requestFocus();
      if (focusBar) _bar.requestFocus();
    });
  }

  void _armHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 6), () {
      if (!mounted || !p.state.playing) return;
      // A popup (audio & subtitles, stream info...) is open on top: leave the
      // menu and the remote's focus alone until it closes.
      if (!_onTop) return _armHide();
      _close();
    });
  }

  /// No popup is open over the player.
  bool get _onTop => ModalRoute.of(context)?.isCurrent ?? true;

  void _close() {
    setState(() => _visible = false);
    if (_onTop && !(widget.cardFocused?.call() ?? false)) _root.requestFocus();
  }

  bool get menuOpen => _visible;

  void closeMenu() {
    if (_visible) _close();
  }

  /// A card over the video is gone: the remote works the player again.
  void takeFocus() {
    if (!_visible && _onTop) _root.requestFocus();
  }

  void _seekBy(int seconds) {
    final dur = p.state.duration;
    final from = _seekTarget ?? p.state.position;
    var to = from + Duration(seconds: seconds);
    if (to < Duration.zero) to = Duration.zero;
    if (dur > Duration.zero && to > dur) to = dur - const Duration(seconds: 1);
    setState(() => _seekTarget = to);
    _seekCommit?.cancel();
    // Several presses in a row add up before the player jumps.
    _seekCommit = Timer(const Duration(milliseconds: 600), () {
      final t = _seekTarget;
      if (t != null) p.seek(t);
      if (mounted) setState(() => _seekTarget = null);
    });
    _armHide();
  }

  static bool _isOk(LogicalKeyboardKey k) =>
      k == LogicalKeyboardKey.select ||
      k == LogicalKeyboardKey.enter ||
      k == LogicalKeyboardKey.numpadEnter ||
      k == LogicalKeyboardKey.gameButtonA;

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.mediaPlayPause || k == LogicalKeyboardKey.mediaPlay ||
        k == LogicalKeyboardKey.mediaPause) {
      p.playOrPause();
      _show();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaRewind) {
      _show();
      _seekBy(-30);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaFastForward) {
      _show();
      _seekBy(30);
      return KeyEventResult.handled;
    }
    // The bar is showing but nothing on it is picked (just after a pause):
    // OK and the arrows still work the player.
    if (_visible && !node.hasPrimaryFocus) {
      // Menu open: arrows move between buttons (handled further up).
      _armHide();
      return KeyEventResult.ignored;
    }
    if (e is KeyRepeatEvent && !(k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight)) {
      return KeyEventResult.handled;
    }
    final channel = widget.onChannel;
    if (channel != null) {
      final up = k == LogicalKeyboardKey.channelUp || (!_visible && k == LogicalKeyboardKey.arrowUp);
      final down = k == LogicalKeyboardKey.channelDown || (!_visible && k == LogicalKeyboardKey.arrowDown);
      if (up || down) {
        channel(up ? 1 : -1);
        return KeyEventResult.handled;
      }
      if (_isOk(k)) {
        _show(focusMenu: true);
        return KeyEventResult.handled;
      }
    }
    if (_isOk(k) || k == LogicalKeyboardKey.space) {
      if (!widget.onSelect()) {
        p.playOrPause();
        _show();
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight) {
      _show(focusBar: true);
      _seekBy(k == LogicalKeyboardKey.arrowLeft ? -10 : 10);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowUp && (widget.onUp?.call() ?? false)) return KeyEventResult.handled;
    if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown ||
        k == LogicalKeyboardKey.contextMenu) {
      _show(focusMenu: true);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _onBarKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight) {
      _seekBy(k == LogicalKeyboardKey.arrowLeft ? -10 : 10);
      return KeyEventResult.handled;
    }
    if (_isOk(k)) {
      p.playOrPause();
      _armHide();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  static String _fmt(Duration d) {
    final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  Widget _button(int i, IconData icon, String label, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(right: 12),
      child: FilledButton.tonalIcon(
        focusNode: _node(i),
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith(
              (s) => s.contains(WidgetState.focused) ? Colors.white : Colors.white24),
          foregroundColor: WidgetStateProperty.resolveWith(
              (s) => s.contains(WidgetState.focused) ? Colors.black : Colors.white),
          padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 18, vertical: 14)),
        ),
        icon: Icon(icon),
        label: Text(label),
        onPressed: () {
          _armHide();
          onTap();
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_visible,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: Focus(
        focusNode: _root,
        autofocus: true,
        onKeyEvent: _onKey,
        child: AnimatedOpacity(
          opacity: _visible ? 1 : 0,
          duration: const Duration(milliseconds: 200),
          child: IgnorePointer(
            ignoring: !_visible,
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.black54, Colors.transparent, Colors.transparent, Colors.black87],
                  stops: [0, 0.25, 0.55, 1],
                ),
              ),
              padding: const EdgeInsets.fromLTRB(48, 32, 48, 36),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w600)),
                const Spacer(),
                StreamBuilder<Duration>(
                  stream: p.stream.position,
                  initialData: p.state.position,
                  builder: (context, snap) {
                    final dur = p.state.duration;
                    final pos = _seekTarget ?? snap.data ?? Duration.zero;
                    final frac = dur.inMilliseconds <= 0 ? 0.0 : (pos.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0);
                    return Focus(
                      focusNode: _bar,
                      onKeyEvent: _onBarKey,
                      child: Builder(builder: (context) {
                        final focused = Focus.of(context).hasFocus;
                        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 150),
                            height: focused ? 10 : 6,
                            decoration: BoxDecoration(
                              color: Colors.white24,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: FractionallySizedBox(
                              alignment: Alignment.centerLeft,
                              widthFactor: frac,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: Color(context.select<AppState, int>((a) => a.seekBarColor)),
                                  borderRadius: BorderRadius.circular(5),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(children: [
                            StreamBuilder<bool>(
                              stream: p.stream.playing,
                              initialData: p.state.playing,
                              builder: (_, s) => Icon(s.data == true ? Icons.play_arrow : Icons.pause,
                                  color: Colors.white70, size: 20),
                            ),
                            const SizedBox(width: 8),
                            Text('${_fmt(pos)} / ${_fmt(dur)}',
                                style: const TextStyle(color: Colors.white, fontSize: 16)),
                            const Spacer(),
                            if (focused)
                              const Text('◀ ▶ to skip  ·  OK to pause',
                                  style: TextStyle(color: Colors.white60, fontSize: 14)),
                          ]),
                        ]);
                      }),
                    );
                  },
                ),
                const SizedBox(height: 20),
                FocusTraversalGroup(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(children: [
                      StreamBuilder<bool>(
                        stream: p.stream.playing,
                        initialData: p.state.playing,
                        builder: (_, s) => _button(0, s.data == true ? Icons.pause : Icons.play_arrow,
                            s.data == true ? 'Pause' : 'Play', () => p.playOrPause()),
                      ),
                      for (var i = 0; i < widget.actions.length; i++)
                        _button(i + 1, widget.actions[i].icon, widget.actions[i].label, widget.actions[i].onTap),
                    ]),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
