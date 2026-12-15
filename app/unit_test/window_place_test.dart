import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/window_place.dart';

// Run with: flutter test unit_test   (from app/)

void main() {
  // Three monitors like Bryan's: two 2560x1440 and a 3440x1440 ultrawide,
  // work areas with a 48 px taskbar at the bottom.
  const left = Rect.fromLTWH(-2560, 0, 2560, 1392);
  const primary = Rect.fromLTWH(0, 0, 2560, 1392);
  const ultrawide = Rect.fromLTWH(2560, 0, 3440, 1392);
  const screens = [left, primary, ultrawide];

  Rect choose(Rect? saved) => WindowPlace.choose(
        saved: saved,
        screens: screens,
        primary: primary,
        defaultSize: const Size(1400, 860),
        minSize: const Size(900, 560),
      );

  test('a spot on a connected monitor is kept', () {
    for (final r in const [
      Rect.fromLTWH(100, 100, 1400, 860),
      Rect.fromLTWH(-2400, 50, 1600, 900),
      Rect.fromLTWH(3000, 200, 2000, 1000),
    ]) {
      expect(choose(r), same(r), reason: '$r');
    }
  });

  test('a window across two monitors is kept', () {
    const r = Rect.fromLTWH(2000, 100, 1400, 860);
    expect(choose(r), same(r));
  });

  test('a spot on a monitor that is gone opens centred on the primary', () {
    // Where a 4th (Miracast) display used to be, right of the ultrawide.
    const gone = Rect.fromLTWH(6200, 100, 1400, 860);
    final r = choose(gone);
    expect(r.size, const Size(1400, 860));
    expect(r.center.dx, closeTo(primary.center.dx, 1));
    expect(r.center.dy, closeTo(primary.center.dy, 1));
    // Same for a display that was below or above.
    expect(primary.contains(choose(const Rect.fromLTWH(200, 1600, 1400, 860)).center), isTrue);
    expect(primary.contains(choose(const Rect.fromLTWH(200, -1500, 1400, 860)).center), isTrue);
  });

  test('mostly off screen, or title bar out of reach, moves it', () {
    // Only a sliver on the ultrawide.
    expect(choose(const Rect.fromLTWH(5900, 100, 1400, 860)), isNot(const Rect.fromLTWH(5900, 100, 1400, 860)));
    // Most of it shows, but the title bar is above every monitor.
    expect(choose(const Rect.fromLTWH(100, -60, 1400, 860)), isNot(const Rect.fromLTWH(100, -60, 1400, 860)));
  });

  test('a saved size too big for the primary uses the default size', () {
    final r = choose(const Rect.fromLTWH(7000, 0, 3400, 1400));
    expect(r.size, const Size(1400, 860));
    expect(primary.contains(r.topLeft) && primary.contains(r.bottomRight - const Offset(1, 1)), isTrue);
  });

  test('a small primary monitor never gets a window bigger than itself', () {
    const small = Rect.fromLTWH(0, 0, 1280, 672);
    final r = WindowPlace.choose(
      saved: const Rect.fromLTWH(9000, 0, 1400, 860),
      screens: const [small],
      primary: small,
      defaultSize: const Size(1400, 860),
      minSize: const Size(900, 560),
    );
    expect(r.width, lessThanOrEqualTo(small.width));
    expect(r.height, lessThanOrEqualTo(small.height));
    expect(r.left, greaterThanOrEqualTo(0));
    expect(r.top, greaterThanOrEqualTo(0));
  });

  test('no monitors listed: nothing counts as visible', () {
    expect(WindowPlace.isVisible(const Rect.fromLTWH(0, 0, 100, 100), const []), isFalse);
  });

  test('saved spots read back in physical pixels', () {
    // Older versions saved 4 numbers in logical pixels.
    expect(WindowPlace.parse('100,50,1400,860', 1.5), const Rect.fromLTWH(150, 75, 2100, 1290));
    // Newer ones add the scale they were saved at.
    final s = WindowPlace.format(const Rect.fromLTWH(100, 50, 1400, 860), 1.25);
    expect(WindowPlace.parse(s, 1), const Rect.fromLTWH(125, 62.5, 1750, 1075));
    expect(WindowPlace.parse('', 1), isNull);
    expect(WindowPlace.parse('1,2,3', 1), isNull);
    expect(WindowPlace.parse('a,b,c,d', 1), isNull);
    expect(WindowPlace.parse('0,0,0,0', 1), isNull);
  });
}
