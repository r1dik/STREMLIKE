import 'dart:io';
import 'dart:ui' show Size;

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
        MenuItem.separator(),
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

  Future<void> quit() async {
    await windowManager.setPreventClose(false);
    await trayManager.destroy();
    await windowManager.destroy();
    exit(0);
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
      case 'quit':
        quit();
    }
  }
}
