import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// Desktop player: hover the seek bar to see the picture at that point.
///
/// A small muted second player opens the same stream (only once you hover)
/// and jumps to the time under the mouse. Sits over the controls without
/// taking clicks, so the seek bar works as before.
class SeekPreview extends StatefulWidget {
  final Player player;
  final String? url;
  final Map<String, String> headers;

  /// Where media_kit's desktop seek bar is: above the bottom button bar.
  static const double barBottom = 56, barHeight = 36, barSide = 16;

  const SeekPreview({super.key, required this.player, required this.url, this.headers = const {}});

  @override
  State<SeekPreview> createState() => _SeekPreviewState();
}

class _SeekPreviewState extends State<SeekPreview> {
  Player? _p;
  VideoController? _c;
  String? _opened;
  double? _x; // mouse x on the bar
  Duration? _target;
  bool _seeking = false;
  bool _ready = false;

  static const double _w = 240, _h = 135;

  @override
  void didUpdateWidget(SeekPreview old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) {
      _opened = null; // other stream: reopen on the next hover
      _ready = false;
    }
  }

  @override
  void dispose() {
    _p?.dispose();
    super.dispose();
  }

  Future<void> _ensureOpen() async {
    final url = widget.url;
    if (url == null || _opened == url) return;
    _opened = url;
    _ready = false;
    final p = _p ??= Player(configuration: const PlayerConfiguration(muted: true, title: 'Seek preview'));
    _c ??= VideoController(p, configuration: const VideoControllerConfiguration(width: 320, height: 180));
    final native = p.platform;
    if (native is NativePlayer) {
      // Picture only, and quick (keyframe) jumps.
      for (final (k, v) in [('aid', 'no'), ('sid', 'no'), ('hr-seek', 'no'), ('cache', 'no')]) {
        try {
          await native.setProperty(k, v);
        } catch (_) {}
      }
    }
    await p.open(Media(url, httpHeaders: widget.headers), play: false);
    if (!mounted) return;
    setState(() => _ready = true); // the picture, also when the mouse stays put
    _seekLoop();
  }

  /// Jumps to wherever the mouse is now; skips the in-between spots while a
  /// jump is still loading.
  Future<void> _seekLoop() async {
    if (_seeking || !_ready || _p == null) return;
    _seeking = true;
    Duration? done;
    try {
      while (mounted && _target != null && _target != done) {
        done = _target;
        await _p!.seek(done!);
        await Future.delayed(const Duration(milliseconds: 120));
      }
    } catch (_) {
    } finally {
      _seeking = false;
    }
  }

  void _hover(double x, double barWidth) {
    final dur = widget.player.state.duration;
    if (dur <= Duration.zero || barWidth <= 0) return;
    final f = (x / barWidth).clamp(0.0, 1.0);
    setState(() => _x = x.clamp(0.0, barWidth));
    _target = Duration(milliseconds: (dur.inMilliseconds * f).round());
    _ensureOpen().catchError((_) {});
    _seekLoop();
  }

  /// Just the picture. A whole Video widget in here would share the player's
  /// own look settings and throw them away when the preview closes, so
  /// subtitle size and height stopped changing after a hover.
  Widget _picture(VideoController c) => ValueListenableBuilder<int?>(
        valueListenable: c.id,
        builder: (_, id, __) => ValueListenableBuilder<Rect?>(
          valueListenable: c.rect,
          builder: (_, rect, __) => id == null || rect == null || rect.isEmpty
              ? const SizedBox()
              : FittedBox(child: SizedBox(width: rect.width, height: rect.height, child: Texture(textureId: id))),
        ),
      );

  static String _fmt(Duration d) {
    final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final barWidth = c.maxWidth - SeekPreview.barSide * 2;
      final target = _target;
      return Stack(clipBehavior: Clip.none, children: [
        Positioned(
          left: SeekPreview.barSide,
          right: SeekPreview.barSide,
          bottom: SeekPreview.barBottom,
          height: SeekPreview.barHeight,
          child: MouseRegion(
            // Hover only: clicks and drags still reach the real seek bar.
            hitTestBehavior: HitTestBehavior.translucent,
            opaque: false,
            onHover: (e) => _hover(e.localPosition.dx, barWidth),
            onExit: (_) => setState(() => _x = null),
            child: const SizedBox.expand(),
          ),
        ),
        if (_x != null && target != null && widget.url != null)
          Positioned(
            left: (SeekPreview.barSide + _x! - _w / 2).clamp(4.0, (c.maxWidth - _w - 4).clamp(4.0, double.infinity)),
            bottom: SeekPreview.barBottom + SeekPreview.barHeight + 6,
            child: IgnorePointer(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Container(
                  width: _w,
                  height: _h,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: Colors.black,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.white54),
                    boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 12)],
                  ),
                  child: _c == null || !_ready
                      ? const Center(
                          child: SizedBox(
                              width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))
                      : _picture(_c!),
                ),
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(4)),
                  child: Text(_fmt(target), style: const TextStyle(color: Colors.white, fontSize: 13)),
                ),
              ]),
            ),
          ),
      ]);
    });
  }
}
