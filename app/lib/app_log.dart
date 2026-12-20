import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';

/// The last few hundred things the app logged (errors, playback problems,
/// debug messages), for problem reports.
///
/// Also written to a file as it happens, one file per run, so the log is
/// still there after a crash that closes the app (the video engine and
/// graphics driver can do that without any error reaching the app).
class AppLog {
  static const _max = 600;
  static const _keepRuns = 6;
  static const _maxFileBytes = 2 * 1024 * 1024;
  static const _closed = 'App closed normally';
  static final List<String> _lines = [];

  static RandomAccessFile? _file;
  static int _written = 0;

  /// The end of the runs before this one, newest first.
  static List<String> _earlier = const [];

  /// Links can hold debrid and addon keys: keep only the site's name.
  static final _link = RegExp(r'''\b(https?|stremio)://(?:[^/\s@?#]*@)?([^/\s?#"'<>]+)[^\s"'<>]*''', caseSensitive: false);

  static String hideLinks(String s) =>
      s.replaceAllMapped(_link, (m) => '${m[1]}://${m[2]}/...');

  static void add(String message) {
    final t = DateTime.now();
    final stamp = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:'
        '${t.second.toString().padLeft(2, '0')}';
    for (final line in hideLinks(message).split('\n')) {
      _lines.add('$stamp  $line');
      _write('$stamp  $line');
    }
    if (_lines.length > _max) _lines.removeRange(0, _lines.length - _max);
  }

  // Written straight away (not buffered in the app), or a crash would lose
  // the lines that matter most. Never throws: logging mustn't break the app.
  static void _write(String line) {
    final f = _file;
    if (f == null || _written > _maxFileBytes) return;
    try {
      final bytes = utf8.encode('$line\n');
      f.writeFromSync(bytes);
      _written += bytes.length;
    } catch (_) {
      _file = null;
    }
  }

  /// Start this run's log file in [supportDir]/logs, and read the end of the
  /// runs before it.
  static void openFile(String supportDir) {
    final sep = Platform.pathSeparator;
    try {
      final dir = Directory('$supportDir${sep}logs')..createSync(recursive: true);
      // Named by start time, so sorting by name is sorting by age.
      final old = dir
          .listSync()
          .whereType<File>()
          .where((f) => RegExp(r'run-\d+-\d+\.log$').hasMatch(f.path))
          .toList()
        ..sort((a, b) => b.path.compareTo(a.path));
      _earlier = [for (final f in old.take(2)) _tail(f)];
      for (final f in old.skip(_keepRuns - 1)) {
        try {
          f.deleteSync();
        } catch (_) {}
      }
      final now = DateTime.now();
      _file = File('${dir.path}${sep}run-${now.millisecondsSinceEpoch}-$pid.log')
          .openSync(mode: FileMode.write);
      _written = 0;
      _write('Started $now');
      for (final l in _lines) {
        _write(l);
      }
    } catch (e) {
      add('Log file: couldn\'t start it ($e)');
    }
  }

  static String _tail(File f) {
    try {
      final all = const LineSplitter().convert(utf8.decode(f.readAsBytesSync(), allowMalformed: true));
      if (all.isEmpty) return '';
      final clean = all.last.endsWith(_closed);
      final end = all.length > 250 ? all.sublist(all.length - 250) : all;
      return '--- Earlier run: ${all.first}, '
          '${clean ? 'closed normally' : 'ended without closing normally (crashed, was force-closed, or is still open)'} ---\n'
          '${end.join('\n')}';
    } catch (_) {
      return '';
    }
  }

  /// The app is quitting on purpose.
  static void closing() => add(_closed);

  static String _end(String s, int max) => s.length > max ? s.substring(s.length - max) : s;

  /// This run's log, then the end of the last two runs. Kept under the
  /// server's size limit for a report (400,000 characters).
  static String text() => [
        _end(_lines.join('\n'), 180000),
        for (final e in _earlier)
          if (e.isNotEmpty) _end(e, 90000),
      ].join('\n\n');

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
