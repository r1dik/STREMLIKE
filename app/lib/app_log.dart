import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';

/// The last few hundred things the app logged (errors, playback problems,
/// debug messages), for problem reports. Kept in memory only.
class AppLog {
  static const _max = 600;
  static final List<String> _lines = [];

  static void add(String message) {
    final t = DateTime.now();
    final stamp = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:'
        '${t.second.toString().padLeft(2, '0')}';
    for (final line in message.split('\n')) {
      _lines.add('$stamp  $line');
    }
    if (_lines.length > _max) _lines.removeRange(0, _lines.length - _max);
  }

  static String text() => _lines.join('\n');

  /// Catch errors and debug output from the whole app.
  static void install() {
    final print = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) add(message);
      print(message, wrapWidth: wrapWidth);
    };
    final flutterError = FlutterError.onError;
    FlutterError.onError = (details) {
      add('ERROR ${details.exceptionAsString()}\n'
          '${details.stack?.toString().split('\n').take(12).join('\n') ?? ''}');
      flutterError?.call(details);
    };
    final platformError = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (error, stack) {
      add('ERROR $error\n${stack.toString().split('\n').take(12).join('\n')}');
      return platformError?.call(error, stack) ?? false;
    };
    add('App started on ${Platform.operatingSystem} ${Platform.operatingSystemVersion}');
  }
}
