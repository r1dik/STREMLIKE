import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/upscale_sizer.dart';

// Run with: flutter test unit_test   (from app/)

/// Stands in for media_kit: a picture size, resize calls, and whether the
/// video is still loading.
class FakePlayer {
  PixelSize? drawn;
  bool busy = false;
  bool refuse = false; // the GPU never takes the new size
  bool throwOnBig = false;
  final calls = <String>[];
  final log = <String>[];
  PixelSize video = (w: 1440, h: 1080);
  int pending = 0;

  Future<void> setSize(int? w, int? h) async {
    calls.add(w == null ? 'normal' : '${w}x$h');
    if (w != null && throwOnBig) throw Exception('setSize failed');
    if (refuse && w != null) return;
    pending++;
    await Future.delayed(const Duration(milliseconds: 5));
    pending--;
    drawn = w == null ? video : (w: w, h: h!);
  }

  UpscaleSizer sizer({List<String>? guard}) => UpscaleSizer(
        setSize: setSize,
        drawnSize: () => drawn,
        isBusy: () => busy,
        log: log.add,
        onBigStart: () async => guard?.add('start'),
        onBigDone: () async => guard?.add('done'),
        settle: const Duration(milliseconds: 20),
        confirmWait: const Duration(milliseconds: 80),
        poll: const Duration(milliseconds: 2),
        retryAfter: const Duration(milliseconds: 15),
        maxRetries: 4,
      );
}

const screen4k = (w: 3840.0, h: 2160.0);

UpscaleView view({bool on = true, int? w = 1440, int? h = 1080}) =>
    UpscaleView(on: on, videoW: w, videoH: h, screenW: screen4k.w, screenH: screen4k.h);

Future<void> settle(UpscaleSizer s, [int ms = 120]) async {
  await Future.delayed(Duration(milliseconds: ms));
  await s.idle;
}

void main() {
  test('target is the screen size in the video\'s shape', () {
    expect(UpscaleSizer.targetFor(view()), (w: 2880, h: 2160)); // 4:3 on 4K
    expect(UpscaleSizer.targetFor(view(w: 1920, h: 1080)), (w: 3840, h: 2160));
    expect(UpscaleSizer.targetFor(view(w: 3840, h: 2160)), isNull); // already 4K
    expect(UpscaleSizer.targetFor(view(on: false)), isNull);
    expect(UpscaleSizer.targetFor(view(w: null, h: null)), isNull);
  });

  test('waits for the video to open at its own size before the 4K picture', () async {
    final p = FakePlayer();
    final s = p.sizer();
    // Video size known, but media_kit hasn't resized yet and it's loading.
    p.busy = true;
    s.request(view());
    await settle(s, 40);
    expect(p.calls, isEmpty);
    // Opened: media_kit put the picture at the video's size.
    p.drawn = p.video;
    p.busy = false;
    await settle(s);
    expect(p.calls, ['2880x2160']);
    expect(p.drawn, (w: 2880, h: 2160));
    expect(p.log.last, contains('drawing at 2880x2160'));
  });

  test('a burst of changes while opening makes one resize, never two at once', () async {
    final p = FakePlayer()..drawn = (w: 1440, h: 1080);
    final s = p.sizer();
    var most = 0;
    for (var i = 0; i < 6; i++) {
      s.request(view());
      if (p.pending > most) most = p.pending;
      await Future.delayed(const Duration(milliseconds: 3));
    }
    await settle(s);
    expect(p.calls, ['2880x2160']);
    expect(most, 0);
  });

  test('if media_kit puts the picture back to the video size, 4K comes back', () async {
    final p = FakePlayer()..drawn = (w: 1440, h: 1080);
    final s = p.sizer();
    s.request(view());
    await settle(s);
    expect(p.drawn, (w: 2880, h: 2160));
    // A new stream of a different size: media_kit resizes to it by itself.
    p.video = (w: 1920, h: 1080);
    p.drawn = p.video;
    s.request(view(w: 1920, h: 1080));
    await settle(s);
    expect(p.drawn, (w: 3840, h: 2160));
    // Same target again after media_kit reset: its memory is cleared first.
    p.drawn = p.video;
    s.request(view(w: 1920, h: 1080));
    await settle(s);
    expect(p.calls.sublist(p.calls.length - 2), ['normal', '3840x2160']);
    expect(p.drawn, (w: 3840, h: 2160));
  });

  test('falls back to the normal size when the 4K picture doesn\'t take', () async {
    final guard = <String>[];
    final p = FakePlayer()
      ..drawn = (w: 1440, h: 1080)
      ..refuse = true;
    final s = p.sizer(guard: guard);
    s.request(view());
    await settle(s, 200);
    expect(p.calls, ['2880x2160', 'normal']);
    expect(s.failed, isTrue);
    expect(p.log.last, contains('using the normal size for this video'));
    expect(guard, ['start', 'done']);
    // Stays at normal size for this video.
    s.request(view());
    await settle(s);
    expect(p.calls, ['2880x2160', 'normal']);
    // Switched off and on (or a new video): tries again.
    p.refuse = false;
    s.reset();
    s.request(view());
    await settle(s);
    expect(p.drawn, (w: 2880, h: 2160));
  });

  test('an error asking for 4K falls back instead of crashing', () async {
    final p = FakePlayer()
      ..drawn = (w: 1440, h: 1080)
      ..throwOnBig = true;
    final s = p.sizer();
    s.request(view());
    await settle(s);
    expect(p.calls, ['2880x2160', 'normal']);
    expect(s.failed, isTrue);
  });

  test('turning upscaling off goes back to normal size straight away', () async {
    final p = FakePlayer()..drawn = (w: 1440, h: 1080);
    final s = p.sizer();
    s.request(view());
    await settle(s);
    s.request(view(on: false));
    await Future.delayed(const Duration(milliseconds: 2));
    await s.idle;
    await Future.delayed(const Duration(milliseconds: 10));
    expect(p.calls, ['2880x2160', 'normal']);
    expect(p.drawn, p.video);
  });

  test('gives up quietly if the video never settles', () async {
    final p = FakePlayer()..busy = true;
    final s = p.sizer();
    s.request(view());
    await settle(s, 200);
    expect(p.calls, isEmpty);
    expect(p.log.last, contains('never settled'));
  });

  test('nothing runs after the player closes', () async {
    final p = FakePlayer()..drawn = (w: 1440, h: 1080);
    final s = p.sizer();
    s.request(view());
    s.dispose();
    await settle(s);
    expect(p.calls, isEmpty);
  });
}
