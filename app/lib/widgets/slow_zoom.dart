import 'package:flutter/material.dart';

/// Artwork that slowly zooms in and out, so a banner feels alive without a
/// video. Stands still when [moving] is false or the device asks for less
/// motion.
class SlowZoom extends StatefulWidget {
  final Widget child;
  final bool moving;
  const SlowZoom({super.key, required this.child, this.moving = true});

  @override
  State<SlowZoom> createState() => _SlowZoomState();
}

class _SlowZoomState extends State<SlowZoom> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(seconds: 24));
  late final _scale =
      Tween(begin: 1.0, end: 1.1).animate(CurvedAnimation(parent: _c, curve: Curves.easeInOut));

  void _update() {
    if (widget.moving && !MediaQuery.disableAnimationsOf(context)) {
      if (!_c.isAnimating) _c.repeat(reverse: true);
    } else {
      _c.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _update();
  }

  @override
  void didUpdateWidget(SlowZoom old) {
    super.didUpdateWidget(old);
    if (old.moving != widget.moving) _update();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ClipRect(
        child: RepaintBoundary(
          child: ScaleTransition(scale: _scale, child: RepaintBoundary(child: widget.child)),
        ),
      );
}
