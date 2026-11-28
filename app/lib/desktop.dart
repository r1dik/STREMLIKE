import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher, Rect, Size;

import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:shared_preferences/shared_preferences.dart';
// The classic tray API (kept by the package as legacy.dart).
// ignore: deprecated_member_use
import 'package:tray_manager/legacy.dart';
import 'package:window_manager/window_manager.dart';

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
    await windowManager.destroy();
    exit(0);
  }

  // ---------------- remembered size & position ----------------

  static const _kBounds = 'windowBounds';
  static const _kMax = 'windowMaximized';
  Timer? _saveTimer;

  Future<void> _restoreWindow(SharedPreferences p) async {
    try {
      final b = (p.getString(_kBounds) ?? '').split(',').map(double.tryParse).toList();
      if (b.length == 4 && !b.contains(null)) {
        final r = Rect.fromLTWH(b[0]!, b[1]!, b[2]!, b[3]!);
        // Ignore positions that are mostly off-screen (e.g. a monitor was unplugged).
        if (r.width >= 900 && r.height >= 560 && r.left > -r.width + 200 && r.top > -40) {
          await windowManager.setBounds(r);
        }
      }
      if (p.getBool(_kMax) == true) await windowManager.maximize();
    } catch (_) {}
  }

  void _scheduleSave() {
    if (inMini) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), () async {
      if (inMini) return;
      if (await windowManager.isMaximized() || await windowManager.isFullScreen()) return;
      final r = await windowManager.getBounds();
      (await SharedPreferences.getInstance())
          .setString(_kBounds, [r.left, r.top, r.width, r.height].map((v) => v.round()).join(','));
    });
  }

  Future<void> _saveMaximized(bool v) async {
    if (inMini) return;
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

  // ---------------- mini player ----------------

  Rect? _savedBounds;
  bool get inMini => _savedBounds != null;

  /// Shrinks the whole window to a small always-on-top video in the corner.
  Future<void> enterMini() async {
    if (!supported || inMini) return;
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
