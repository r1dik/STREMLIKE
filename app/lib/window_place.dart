import 'dart:math' as math;
import 'dart:ui' show Rect, Size;

/// Where the Windows app's window opens, worked out from the spot saved last
/// time and the monitors connected right now. Everything here is in physical
/// screen pixels, so monitors with different scaling compare correctly.
///
/// A saved spot is kept only if most of the window would be on the monitors
/// that are connected now and its title bar can be grabbed. Otherwise (for
/// example a Miracast/wireless display or a monitor that's gone) the window
/// opens centred on the primary monitor.
class WindowPlace {
  /// Share of the window that has to be on connected monitors.
  static const minVisible = 0.5;

  /// The title bar strip that has to be reachable, in physical pixels.
  static const titleBarHeight = 32.0;
  static const minTitleBarWidth = 120.0;

  /// Whether [window] is mostly on the monitors [screens] (their work areas).
  static bool isVisible(Rect window, List<Rect> screens) {
    if (window.width <= 0 || window.height <= 0 || screens.isEmpty) return false;
    var shown = 0.0;
    for (final s in screens) {
      final o = window.intersect(s);
      if (o.width > 0 && o.height > 0) shown += o.width * o.height;
    }
    if (shown < window.width * window.height * minVisible) return false;
    final bar = Rect.fromLTWH(window.left, window.top, window.width, titleBarHeight);
    return screens.any((s) {
      final o = bar.intersect(s);
      return o.width >= math.min(minTitleBarWidth, window.width) && o.height > 0;
    });
  }

  /// The spot to open at. [saved] is last time's window (null if none),
  /// [screens] the work areas of the connected monitors, [primary] the
  /// primary monitor's work area and [defaultSize] the size to use when the
  /// saved one doesn't fit there. Returns [saved] itself when it's fine.
  static Rect choose({
    required Rect? saved,
    required List<Rect> screens,
    required Rect primary,
    required Size defaultSize,
    required Size minSize,
  }) {
    if (saved != null && isVisible(saved, screens)) return saved;
    var size = saved?.size ?? defaultSize;
    if (size.width > primary.width || size.height > primary.height) size = defaultSize;
    // Never bigger than the primary monitor (nor smaller than the minimum).
    size = Size(
      size.width.clamp(math.min(minSize.width, primary.width), primary.width).toDouble(),
      size.height.clamp(math.min(minSize.height, primary.height), primary.height).toDouble(),
    );
    return Rect.fromLTWH(
      (primary.left + (primary.width - size.width) / 2).roundToDouble(),
      (primary.top + (primary.height - size.height) / 2).roundToDouble(),
      size.width,
      size.height,
    );
  }

  /// Reads a saved spot: "left,top,width,height[,scale]". The scale is the
  /// one the numbers were saved at (older versions didn't save it; then
  /// [fallbackScale] is used). Returns the spot in physical pixels.
  static Rect? parse(String? saved, double fallbackScale) {
    final b = (saved ?? '').split(',').map((v) => double.tryParse(v.trim())).toList();
    if ((b.length != 4 && b.length != 5) || b.contains(null)) return null;
    final scale = b.length == 5 && b[4]! > 0 ? b[4]! : fallbackScale;
    final r = Rect.fromLTWH(b[0]! * scale, b[1]! * scale, b[2]! * scale, b[3]! * scale);
    if (r.width <= 0 || r.height <= 0) return null;
    return r;
  }

  /// Writes [logical] (as the window reports it at [scale]) for [parse].
  static String format(Rect logical, double scale) =>
      '${[logical.left, logical.top, logical.width, logical.height].map((v) => v.round()).join(',')},'
      '${scale.toStringAsFixed(3)}';
}
