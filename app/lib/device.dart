import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// What kind of device this is, and the few things that need Android's own
/// code (MainActivity.kt): links, notifications, installing updates.
class Device {
  static const _ch = MethodChannel('streamplayer/device');

  static bool get android => Platform.isAndroid;
  static bool get windows => Platform.isWindows;

  /// Fire TV / Android TV: use the remote-friendly layout.
  static bool isTv = false;

  /// Android phone or tablet (touch).
  static bool get touch => touchForTests ?? (android && !isTv);

  /// Tests on a PC: lay the app out as on a phone.
  @visibleForTesting
  static bool? touchForTests;

  /// Folder for the app's own files (download list, trailer page...).
  static String supportDir = '';

  /// Where downloaded videos go by default.
  static String videosDir = '';

  /// Temporary files (update downloads).
  static String cacheDir = '';

  static String model = '';

  /// Called with the payload when a notification is tapped.
  static void Function(String payload)? onNotificationTap;

  /// Called when Android reports how an update install went.
  static void Function(String message)? onInstallResult;

  /// While looking for TVs to cast to: let Wi-Fi pass multicast to the app.
  static Future<void> multicast(bool on) async {
    if (!android) return;
    try {
      await _ch.invokeMethod('multicast', {'on': on});
    } catch (_) {}
  }

  /// Whether this device can turn speech into text for search.
  static Future<bool> canListen() async {
    if (!android) return false;
    try {
      return await _ch.invokeMethod<bool>('canListen') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Listens once and returns what was said (null if cancelled).
  static Future<String?> listen() async {
    try {
      return await _ch.invokeMethod<String>('listen');
    } catch (_) {
      return null;
    }
  }

  /// The app is showing as a small picture-in-picture window (phones).
  static final ValueNotifier<bool> inPip = ValueNotifier(false);

  /// Tell Android whether leaving the app should keep playing in a small window.
  static Future<void> setPipReady(bool ready) async {
    if (!touch) return;
    try {
      await _ch.invokeMethod('pipReady', {'ready': ready});
    } catch (_) {}
  }

  /// TV: ask the display to switch to a refresh rate that fits [fps]
  /// (24 Hz for most films). 0 puts the TV's own rate back a few seconds
  /// later. Returns the refresh rate in use, or null if it stayed as it was.
  static Future<double?> matchFrameRate(double fps) async {
    if (!android) return null;
    try {
      return await _ch.invokeMethod<double>('frameRate', {'fps': fps});
    } catch (_) {
      return null;
    }
  }

  static Future<void> init() async {
    final sep = Platform.pathSeparator;
    if (android) {
      try {
        final m = await _ch.invokeMapMethod<String, dynamic>('info');
        isTv = m?['tv'] == true;
        supportDir = '${m?['files'] ?? ''}';
        videosDir = '${m?['videos'] ?? ''}';
        cacheDir = '${m?['cache'] ?? ''}';
        model = '${m?['model'] ?? ''}';
      } catch (_) {}
      _ch.setMethodCallHandler((call) async {
        if (call.method == 'notificationTap') onNotificationTap?.call('${call.arguments}');
        if (call.method == 'installResult') onInstallResult?.call('${call.arguments}');
        if (call.method == 'pipChanged') inPip.value = call.arguments == true;
        return null;
      });
    }
    final env = Platform.environment;
    if (supportDir.isEmpty) {
      final base = env['APPDATA'] ?? env['HOME'] ?? Directory.systemTemp.path;
      supportDir = '$base${sep}StreamPlayer';
    }
    if (videosDir.isEmpty) {
      final home = env['USERPROFILE'] ?? env['HOME'] ?? supportDir;
      videosDir = '$home${sep}Videos${sep}Stream Player';
    }
    if (cacheDir.isEmpty) cacheDir = Directory.systemTemp.path;
  }

  /// A notification that was tapped to open the app (Android).
  static Future<String?> takeLaunchPayload() async {
    if (!android) return null;
    try {
      return await _ch.invokeMethod<String>('takeLaunchPayload');
    } catch (_) {
      return null;
    }
  }

  static Future<void> openUrl(String url) async {
    if (windows) {
      await Process.run('rundll32', ['url.dll,FileProtocolHandler', url]);
    } else if (android) {
      try {
        await _ch.invokeMethod('openUrl', {'url': url});
      } catch (_) {}
    }
  }

  /// Ask for permission to show notifications (Android 13+ asks once).
  static Future<void> askNotifications() async {
    if (!android) return;
    try {
      await _ch.invokeMethod('askNotifications');
    } catch (_) {}
  }

  static Future<void> notify(int id, String title, String body, {String? payload}) async {
    if (!android) return;
    try {
      await _ch.invokeMethod('notify', {'id': id, 'title': title, 'body': body, 'payload': payload});
    } catch (_) {}
  }

  /// New-episode alerts while the app is closed (Android checks your server
  /// every few hours).
  static Future<void> backgroundAlerts(
      {required bool enabled,
      required String url,
      required String token,
      required int profile,
      String? profileKey}) async {
    if (!android) return;
    try {
      await _ch.invokeMethod('backgroundAlerts', {
        'enabled': enabled,
        'url': url,
        'token': token,
        'profile': profile,
        'key': profileKey ?? '',
      });
    } catch (_) {}
  }

  /// Whether this app may install updates (Android "install unknown apps").
  static Future<bool> canInstallApks() async {
    try {
      return await _ch.invokeMethod<bool>('canInstall') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> openInstallSettings() async {
    try {
      await _ch.invokeMethod('openInstallSettings');
    } catch (_) {}
  }

  /// Hands the APK to Android's installer; Android asks to confirm.
  static Future<void> installApk(String path) => _ch.invokeMethod('installApk', {'path': path});
}
