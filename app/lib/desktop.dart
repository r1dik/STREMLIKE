import 'dart:async';
import 'dart:io';
import 'dart:ui' show Offset, PlatformDispatcher, Rect, Size;

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:shared_preferences/shared_preferences.dart';
// The classic tray API (kept by the package as legacy.dart).
// ignore: deprecated_member_use
import 'package:tray_manager/legacy.dart';
import 'package:window_manager/window_manager.dart';

import 'app_log.dart';
import 'window_place.dart';

/// Window and tray behaviour on Windows: close to tray, start with Windows.
class Desktop with WindowListener, TrayListener {
  static final Desktop instance = Desktop._();
  Desktop._();

  static const _kCloseToTray = 'closeToTray';
  static const _kStartup = 'startWithWindows';
  static const startupFlag = '--minimized';

  bool closeToTray = true;
  bool startWithWindows = false;
  bool _ready = false;

  static bool get supported => Platform.isWindows;

  Future<void> init(List<String> args) async {
    if (!supported) return;
    final p = await SharedPreferences.getInstance();
    closeToTray = p.getBool(_kCloseToTray) ?? true;
    startWithWindows = p.getBool(_kStartup) ?? false;

    await windowManager.ensureInitialized();
    windowManager.addListener(this);
    await windowManager.setPreventClose(closeToTray);
    await windowManager.setMinimumSize(const Size(900, 560));
    await _restoreWindow(p);

    try {
      launchAtStartup.setup(
        appName: 'Stream Player',
        appPath: Platform.resolvedExecutable,
        args: const [startupFlag],
      );
    } catch (_) {}

    try {
      await trayManager.setIcon('assets/tray.ico');
      await trayManager.setToolTip('Stream Player');
      await trayManager.setContextMenu(Menu(items: [
        MenuItem(key: 'show', label: 'Open Stream Player'),
        MenuItem(key: 'new', label: 'New window'),
        MenuItem.separator(),
        MenuItem(key: 'restart', label: 'Restart'),
        MenuItem(key: 'quit', label: 'Quit'),
      ]));
      trayManager.addListener(this);
      _ready = true;
    } catch (_) {
      // No tray icon: closing the window just quits.
      await windowManager.setPreventClose(false);
    }

    // Started with Windows: stay in the tray until clicked.
    if (args.contains(startupFlag) && _ready) {
      await windowManager.hide();
    }
  }

  Future<void> show() async {
    // A monitor may have gone while the app sat in the tray.
    if (!inMini && !await windowManager.isMaximized() && !await windowManager.isFullScreen()) {
      await _ensureOnScreen();
    }
    await windowManager.show();
    await windowManager.focus();
  }

  /// The app opens one window; this flag (also on the taskbar's
  /// right-click menu) opens another anyway.
  static const newWindowFlag = '--new-window';

  /// Another Stream Player window.
  Future<void> newWindow() async {
    if (!supported) return;
    await Process.start(Platform.resolvedExecutable, const [newWindowFlag], mode: ProcessStartMode.detached);
  }

  /// Close and open again (Ctrl+Shift+R, or Restart in the tray menu).
  Future<void> restart() async {
    if (!supported) return;
    // The new copy starts while this one is still open, so it has to skip
    // the "already open" check.
    await Process.start(Platform.resolvedExecutable, const [newWindowFlag], mode: ProcessStartMode.detached);
    await quit();
  }

  Future<void> quit() async {
    await windowManager.setPreventClose(false);
    await trayManager.destroy();
    AppLog.closing();
    await windowManager.destroy();
    exit(0);
  }

  // ---------------- remembered size & position ----------------

  static const _kBounds = 'windowBounds';
  static const _kMax = 'windowMaximized';
  Timer? _saveTimer;

  /// The window's scale (window_manager works in logical pixels at it).
  double get _scale {
    final s = windowManager.getDevicePixelRatio();
    return s > 0 ? s : 1.0;
  }

  static Rect _times(Rect r, double k) => Rect.fromLTWH(r.left * k, r.top * k, r.width * k, r.height * k);

  /// A monitor's work area (without the taskbar) in physical pixels.
  static Rect _workArea(Display d) {
    final k = (d.scaleFactor ?? 1).toDouble();
    final pos = d.visiblePosition ?? Offset.zero;
    final size = d.visibleSize ?? d.size;
    return Rect.fromLTWH(pos.dx * k, pos.dy * k, size.width * k, size.height * k);
  }

  /// The monitors connected right now: (all work areas, primary's work area
  /// and scale), or null if they can't be listed.
  static Future<(List<Rect>, Rect, double)?> _monitors() async {
    try {
      final all = await screenRetriever.getAllDisplays();
      final primary = await screenRetriever.getPrimaryDisplay();
      final screens = [for (final d in all) _workArea(d)].where((r) => r.width > 0 && r.height > 0).toList();
      final p = _workArea(primary);
      if (screens.isEmpty || p.width <= 0 || p.height <= 0) return null;
      return (screens, p, (primary.scaleFactor ?? 1).toDouble());
    } catch (_) {
      return null;
    }
  }

  /// Where to put a window that was at [saved] (physical pixels), given the
  /// monitors connected now. Null: leave it where it is.
  static Future<Rect?> _placeFor(Rect? saved) async {
    final m = await _monitors();
    if (m == null) return saved;
    final (screens, primary, k) = m;
    return WindowPlace.choose(
      saved: saved,
      screens: screens,
      primary: primary,
      defaultSize: Size(1400 * k, 860 * k),
      minSize: Size(900 * k, 560 * k),
    );
  }

  Future<void> _restoreWindow(SharedPreferences p) async {
    try {
      final scale = _scale;
      final saved = WindowPlace.parse(p.getString(_kBounds), scale);
      if (saved != null) {
        // Checked against the monitors connected right now, so a spot on a
        // monitor that's gone (a Miracast/wireless display, an unplugged
        // screen) opens centred on the primary monitor instead.
        final place = await _placeFor(saved);
        if (place != null) {
          final logical = _times(place, 1 / scale);
          await windowManager.setBounds(logical);
          // Forget the bad spot right away.
          if (place != saved) await p.setString(_kBounds, WindowPlace.format(logical, scale));
        }
      }
      // Maximized goes on whichever monitor the window is on now.
      if (p.getBool(_kMax) == true) await windowManager.maximize();
    } catch (_) {}
  }

  /// Moves the window to the primary monitor if it's no longer on a
  /// connected one.
  Future<void> _ensureOnScreen() async {
    try {
      final scale = _scale;
      final now = _times(await windowManager.getBounds(), scale);
      final place = await _placeFor(now);
      if (place != null && place != now) await windowManager.setBounds(_times(place, 1 / scale));
    } catch (_) {}
  }

  void _scheduleSave() {
    if (inMini) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), () async {
      if (inMini) return;
      if (await windowManager.isMaximized() || await windowManager.isFullScreen()) return;
      final r = await windowManager.getBounds();
      (await SharedPreferences.getInstance()).setString(_kBounds, WindowPlace.format(r, _scale));
    });
  }

  Future<void> _saveMaximized(bool v) async {
    // Going full screen un-maximizes for a moment; keep "maximized" saved.
    if (inMini || _maxBeforeFull) return;
    (await SharedPreferences.getInstance()).setBool(_kMax, v);
  }

  @override
  void onWindowResized() => _scheduleSave();

  @override
  void onWindowMoved() => _scheduleSave();

  @override
  void onWindowMaximize() => _saveMaximized(true);

  @override
  void onWindowUnmaximize() => _saveMaximized(false);

  // ---------------- full screen ----------------
  //
  // Two things can make the window cover the screen: cinema mode (the whole
  // app, F11 or the button under the side menu) and the player's own full
  // screen (double-click, F). Both go through here so one can't undo the
  // other: leaving the player's full screen keeps cinema mode on.

  /// Whether the window covers the whole screen right now.
  final fullScreen = ValueNotifier<bool>(false);
  bool _cinema = false;
  bool _videoFull = false;
  bool _between = false;
  bool _cinemaBeforeMini = false;

  /// Cinema mode on or off (F11).
  Future<void> toggleAppFullScreen() => setAppFullScreen(!fullScreen.value);

  Future<void> setAppFullScreen(bool on) async {
    if (!supported || inMini) return;
    _cinema = on;
    // Turning it off means off, even if the player had gone full screen too.
    if (!on) _videoFull = _between = false;
    await _applyFullScreen();
  }

  /// Called by the player when its video goes full screen.
  Future<void> enterVideoFullScreen() async {
    if (!supported || inMini) return;
    _videoFull = true;
    await _applyFullScreen();
  }

  /// Called by the player when its video leaves full screen.
  Future<void> exitVideoFullScreen() async {
    if (!supported) return;
    _videoFull = false;
    if (!inMini) await _applyFullScreen();
  }

  /// A TV channel is moving from one full-screen video to the next: the
  /// window stays full screen while the next one is looked up.
  Future<void> holdFullScreen(bool on) async {
    if (!supported || _between == on) return;
    _between = on;
    if (!on && !inMini) await _applyFullScreen();
  }

  /// Whether the window was maximized before going full screen.
  bool _maxBeforeFull = false;

  Future<void> _applyFullScreen() async {
    final want = _cinema || _videoFull || _between;
    try {
      if (await windowManager.isFullScreen() != want) {
        if (want) {
          // A maximized window only loses its title bar and stays under the
          // taskbar, so un-maximize it first and maximize it again after.
          // (Still set when coming back from the mini player.)
          _maxBeforeFull = _maxBeforeFull || await windowManager.isMaximized();
          if (_maxBeforeFull) await windowManager.unmaximize();
          await windowManager.setFullScreen(true);
        } else {
          await windowManager.setFullScreen(false);
          if (_maxBeforeFull) {
            _maxBeforeFull = false;
            await windowManager.maximize();
          }
        }
      }
    } catch (_) {}
    fullScreen.value = want;
  }

  @override
  void onWindowEnterFullScreen() => fullScreen.value = true;

  @override
  void onWindowLeaveFullScreen() {
    // Left some other way (e.g. Windows itself): forget both reasons.
    _cinema = false;
    _videoFull = false;
    _between = false;
    fullScreen.value = false;
  }

  // ---------------- mini player ----------------

  Rect? _savedBounds;
  bool get inMini => _savedBounds != null;

  /// Shrinks the whole window to a small always-on-top video in the corner.
  Future<void> enterMini() async {
    if (!supported || inMini) return;
    // Back to cinema mode afterwards if it was on.
    _cinemaBeforeMini = _cinema;
    _cinema = false;
    _videoFull = false;
    fullScreen.value = false;
    // (A window that was maximized before full screen is maximized again
    // when the mini player closes.)
    if (await windowManager.isFullScreen()) await windowManager.setFullScreen(false);
    if (await windowManager.isMaximized()) await windowManager.unmaximize();
    _savedBounds = await windowManager.getBounds();
    await windowManager.setMinimumSize(const Size(320, 180));
    await windowManager.setTitleBarStyle(TitleBarStyle.hidden, windowButtonVisibility: false);
    await windowManager.setAlwaysOnTop(true);
    const size = Size(480, 270);
    final display = PlatformDispatcher.instance.displays.first;
    final screen = display.size / display.devicePixelRatio;
    await windowManager.setBounds(Rect.fromLTWH(
        screen.width - size.width - 24, screen.height - size.height - 72, size.width, size.height));
  }

  Future<void> exitMini() async {
    final b = _savedBounds;
    if (!supported || b == null) return;
    _savedBounds = null;
    await windowManager.setAlwaysOnTop(false);
    await windowManager.setTitleBarStyle(TitleBarStyle.normal);
    await windowManager.setBounds(b);
    await windowManager.setMinimumSize(const Size(900, 560));
    if (_cinemaBeforeMini) {
      _cinemaBeforeMini = false;
      await setAppFullScreen(true);
    } else if (_maxBeforeFull) {
      _maxBeforeFull = false;
      await windowManager.maximize();
    }
  }

  Future<void> setCloseToTray(bool v) async {
    closeToTray = v;
    (await SharedPreferences.getInstance()).setBool(_kCloseToTray, v);
    if (supported) await windowManager.setPreventClose(v && _ready);
  }

  Future<void> setStartWithWindows(bool v) async {
    startWithWindows = v;
    (await SharedPreferences.getInstance()).setBool(_kStartup, v);
    try {
      v ? await launchAtStartup.enable() : await launchAtStartup.disable();
    } catch (_) {}
  }

  // Window X button: hide to tray instead of quitting.
  @override
  void onWindowClose() async {
    if (closeToTray && _ready) {
      await windowManager.hide();
    } else {
      await quit();
    }
  }

  @override
  void onTrayIconMouseDown() => show();

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'show':
        show();
      case 'new':
        newWindow();
      case 'restart':
        restart();
      case 'quit':
        quit();
    }
  }
}
