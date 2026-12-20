import 'dart:async';

/// A width and height in pixels.
typedef PixelSize = ({int w, int h});

/// What the upscaler needs to know to pick the size the player draws at.
class UpscaleView {
  const UpscaleView({
    required this.on,
    required this.videoW,
    required this.videoH,
    required this.screenW,
    required this.screenH,
  });

  final bool on;

  /// The video's display size (already swapped for 90/270 degree rotation),
  /// or null while it isn't known yet.
  final int? videoW, videoH;
  final double screenW, screenH;
}

/// Puts the player's picture at screen size for Anime4K, one step at a time.
///
/// Why this exists: media_kit resizes the picture by itself to the video's
/// own size whenever the video's size becomes known, and it does that
/// without looking at a size the app asked for. When a video opens, the
/// app's "draw at 4K" and media_kit's "draw at 1080p" used to go out in the
/// same instant. Whichever arrived last won, and a 4K resize landing while
/// the video engine was still setting up could close the app.
///
/// So this waits until the video has opened and media_kit's own resize has
/// finished (the picture is at the video's size and nothing has changed for
/// a moment), then asks for the bigger picture once, and checks it took. If
/// it doesn't take, or asking fails, it goes back to the normal size for
/// this video and logs why. Requests never overlap.
class UpscaleSizer {
  UpscaleSizer({
    required this.setSize,
    required this.drawnSize,
    required this.isBusy,
    required this.log,
    this.onBigStart,
    this.onBigDone,
    this.settle = const Duration(milliseconds: 900),
    this.confirmWait = const Duration(seconds: 3),
    this.poll = const Duration(milliseconds: 100),
    this.retryAfter = const Duration(seconds: 2),
    this.maxRetries = 15,
  });

  /// media_kit's VideoController.setSize: both null = the video's own size.
  final Future<void> Function(int? w, int? h) setSize;

  /// The size the player is drawing at right now (media_kit's rect), or null.
  final PixelSize? Function() drawnSize;

  /// True while the video is still loading or buffering.
  final bool Function() isBusy;
  final void Function(String) log;

  /// Called just before the bigger picture is asked for, and after it took
  /// or was undone (the player screen keeps a note in between, so a crash
  /// during the switch is known on the next start).
  final Future<void> Function()? onBigStart;
  final Future<void> Function()? onBigDone;

  final Duration settle, confirmWait, poll, retryAfter;
  final int maxRetries;

  /// The bigger picture failed for this video: stay at the normal size
  /// until [reset] (a new video, or upscaling switched off and on).
  bool failed = false;

  UpscaleView? _view;
  int _gen = 0;
  int _retries = 0;
  Timer? _timer;
  Future<void> _chain = Future.value();
  bool _disposed = false;

  /// The size this sizer last asked media_kit for (null = video size).
  PixelSize? _asked;

  /// The size to draw at for [v], or null for the video's own size: the
  /// screen's size in the video's shape, when that's bigger than the video.
  static PixelSize? targetFor(UpscaleView v) {
    final vw = v.videoW, vh = v.videoH;
    if (!v.on || vw == null || vh == null || vw <= 0 || vh <= 0) return null;
    if (v.screenW <= 0 || v.screenH <= 0) return null;
    var w = v.screenW, h = v.screenW * vh / vw;
    if (h > v.screenH) {
      h = v.screenH;
      w = v.screenH * vw / vh;
    }
    // Already at least screen size (4K on a 4K screen): nothing to add.
    if (w <= vw * 1.05) return null;
    final tw = w.round() & ~1, th = h.round() & ~1;
    if (tw <= 0 || th <= 0) return null;
    return (w: tw, h: th);
  }

  /// Something changed (video size, upscaling on/off, screen). Waits for
  /// things to settle, then applies the right size.
  void request(UpscaleView view, {bool now = false}) {
    if (_disposed) return;
    final sizeChanged = _view?.videoW != view.videoW || _view?.videoH != view.videoH || _view?.on != view.on;
    _view = view;
    if (sizeChanged) _retries = 0;
    final gen = ++_gen;
    _timer?.cancel();
    // Going back to normal size never waits: it can only make things safer.
    final wait = (now || targetFor(view) == null) ? Duration.zero : settle;
    _timer = Timer(wait, () => _chain = _chain.then((_) => _apply(gen)).catchError((_) {}));
  }

  /// A new video or a manual retry: forget an earlier failure.
  void reset() {
    failed = false;
    _retries = 0;
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _gen++;
  }

  /// Done for testing: waits for the queued work.
  Future<void> get idle => _chain;

  bool _stale(int gen) => _disposed || gen != _gen;

  Future<void> _normal() async {
    // Ask even when we think we're at normal size: it also clears
    // media_kit's memory of an earlier fixed size.
    if (_asked != null) {
      await setSize(null, null);
      _asked = null;
    }
  }

  Future<void> _apply(int gen) async {
    if (_stale(gen)) return;
    final v = _view;
    if (v == null) return;
    final target = targetFor(v);
    if (target == null || failed) {
      try {
        await _normal();
      } catch (e) {
        log('Upscaling size: $e');
      }
      return;
    }

    // Wait for the video to have opened at its own size (media_kit's resize
    // done) and not be loading. If it isn't there yet, look again shortly.
    final videoSize = (w: v.videoW!, h: v.videoH!);
    final drawn = drawnSize();
    if (drawn == target && _asked == target) return; // already right
    final atVideoSize = drawn == videoSize;
    if (isBusy() || !(atVideoSize || drawn == target)) {
      if (_retries++ < maxRetries) {
        _timer?.cancel();
        _timer = Timer(retryAfter, () {
          if (!_stale(gen)) _chain = _chain.then((_) => _apply(gen)).catchError((_) {});
        });
      } else {
        log('Upscaling: the video never settled, drawing at its own size');
      }
      return;
    }

    try {
      // media_kit skips a size it thinks it already has, even after it has
      // put the picture back to the video's size by itself. Clear that first.
      if (_asked == target) {
        await setSize(null, null);
        _asked = null;
        if (_stale(gen)) return;
      }
      await onBigStart?.call();
      log('Player: drawing at ${target.w}x${target.h} for upscaling (video ${videoSize.w}x${videoSize.h})');
      await setSize(target.w, target.h);
      _asked = target;

      // Check it took: the player reports the new picture size.
      final until = DateTime.now().add(confirmWait);
      while (drawnSize() != target) {
        if (_stale(gen)) {
          await onBigDone?.call();
          return;
        }
        if (DateTime.now().isAfter(until)) {
          throw StateError('the player stayed at ${drawnSize()?.w}x${drawnSize()?.h}');
        }
        await Future.delayed(poll);
      }
      await onBigDone?.call();
    } catch (e) {
      failed = true;
      log('Upscaling: couldn\'t draw at ${target.w}x${target.h} ($e); using the normal size for this video');
      try {
        await setSize(null, null);
      } catch (_) {}
      _asked = null;
      try {
        await onBigDone?.call();
      } catch (_) {}
    }
  }
}
