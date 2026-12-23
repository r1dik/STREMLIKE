import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_notifier/local_notifier.dart';

/// Real local web servers standing in for your server and for a video host,
/// so the app's own code runs end to end.

/// Lets tests talk to local servers, and quiets Windows notifications.
void useLocalServers() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  binding.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel('local_notifier'), (_) async => true);
  // As the app does on start (Windows).
  setUpAll(() => localNotifier.setup(appName: 'Stream Player', shortcutPolicy: ShortcutPolicy.requireCreate));
}

/// Waits (real time) until [ok].
Future<void> until(bool Function() ok, {Duration max = const Duration(seconds: 15), String what = 'it'}) async {
  final end = DateTime.now().add(max);
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('Waited ${max.inSeconds} s for $what');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// Different bytes for each [seed], so mixed-up files are noticed.
Uint8List fakeVideo(int size, int seed) {
  final b = Uint8List(size);
  for (var i = 0; i < size; i++) {
    b[i] = (i * 31 + seed * 97 + (i >> 8)) & 0xff;
  }
  return b;
}

/// Serves files with resume (Range) support, like a debrid service.
class VideoServer {
  late final HttpServer _s;
  final Map<String, Uint8List> files = {};

  /// Close the connection after this many bytes, once per path.
  final Map<String, int> dropAfter = {};

  /// Wait this long between pieces.
  Duration slow = Duration.zero;
  /// Go silent (without closing) after this many bytes, once per path.
  final Map<String, int> hangAfter = {};
  final List<String> asked = []; // "path range"

  Future<void> start() async {
    _s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _s.listen((r) => _answer(r).catchError((_) {}));
  }

  String url(String path) => 'http://127.0.0.1:${_s.port}$path';
  Future<void> stop() => _s.close(force: true);

  Future<void> _answer(HttpRequest r) async {
    final res = r.response;
    final path = r.uri.path;
    final range = r.headers.value('range');
    asked.add('$path ${range ?? ''}'.trim());
    final data = files[path];
    if (data == null) {
      res.statusCode = 404;
      return res.close();
    }
    var from = 0;
    if (range != null) {
      from = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
      if (from >= data.length) {
        res.statusCode = 416;
        res.headers.set('content-range', 'bytes */${data.length}');
        return res.close();
      }
      res.statusCode = 206;
      res.headers.set('content-range', 'bytes $from-${data.length - 1}/${data.length}');
    }
    final drop = dropAfter.remove(path), hang = hangAfter.remove(path);
    res.contentLength = data.length - from;
    res.bufferOutput = false;
    const piece = 256 * 1024;
    var sent = 0;
    for (var at = from; at < data.length; at += piece) {
      if (drop != null && sent >= drop) {
        // Fewer bytes than promised: the connection breaks off.
        await res.close().catchError((_) {});
        return;
      }
      if (hang != null && sent >= hang) return Completer<void>().future;
      final end = at + piece > data.length ? data.length : at + piece;
      res.add(Uint8List.sublistView(data, at, end));
      await res.flush();
      sent += end - at;
      if (slow > Duration.zero) await Future<void>.delayed(slow);
    }
    await res.close();
  }
}

/// Your server, as far as the app's settings, profiles and history need it.
/// Settings merge the way the real one does (tracker/app/main.py).
class FakeTracker {
  late final HttpServer _s;
  final Map<int, Map<String, dynamic>> settings = {}; // profile -> {data, updated_at}
  final Map<int, List<Map<String, dynamic>>> library = {};
  final List<Map<String, dynamic>> saved = []; // PUT /progress bodies
  final List<String> asked = [];
  int history = 0;
  double watchedAt = 0.9;

  /// Hold answers for a path (key: "METHOD /path").
  final Map<String, Future<void>> hold = {};
  final List<Map<String, dynamic>> profiles = [
    {'id': 1, 'name': 'Main'},
    {'id': 2, 'name': 'Second'},
  ];
  int _clock = 0;
  String _now() => DateTime.utc(2026, 1, 1).add(Duration(seconds: ++_clock)).toIso8601String();

  String get url => 'http://127.0.0.1:${_s.port}';

  Future<void> start() async {
    _s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _s.listen((r) => _answer(r).catchError((Object e) async {
          r.response.statusCode = 500;
          await r.response.close();
        }));
  }

  Future<void> stop() => _s.close(force: true);

  /// Another device saves [changes] for [profile].
  void otherDevice(int profile, Map<String, dynamic> changes) {
    final cur = settings[profile];
    settings[profile] = {
      'data': {...?(cur?['data'] as Map<String, dynamic>?), ...changes},
      'updated_at': _now(),
    };
  }

  Future<void> _answer(HttpRequest r) async {
    final p = int.parse(r.headers.value('x-profile') ?? '1');
    final path = r.uri.path;
    asked.add('$p ${r.method} $path');
    final body = r.method == 'GET' ? '' : await utf8.decodeStream(r);
    final wait = hold['${r.method} $path'];
    Object? out;
    Object? j = body.isEmpty ? null : jsonDecode(body);
    // A change held back hasn't happened yet; a held answer was worked out
    // when the question arrived.
    if (r.method != 'GET' && wait != null) await wait;
    if (path == '/health') {
      out = {'ok': true, 'features': ['profiles', 'settings-merge']};
    } else if (path == '/users') {
      out = profiles;
    } else if (path == '/settings/app' && r.method == 'GET') {
      out = settings[p];
    } else if (path == '/settings/app' && r.method == 'PUT') {
      final m = j as Map<String, dynamic>;
      final data = Map<String, dynamic>.from(m['data'] as Map);
      final cur = settings[p];
      final base = m['base'], was = m['was'] as Map?;
      if (cur != null && base != null && was != null && cur['updated_at'] != base) {
        final merged = Map<String, dynamic>.from(cur['data'] as Map);
        for (final k in was.keys) {
          data.containsKey(k) ? merged['$k'] = data[k] : merged.remove(k);
        }
        settings[p] = {'data': merged, 'updated_at': _now()};
        out = {'updated_at': settings[p]!['updated_at'], 'current': merged};
      } else {
        settings[p] = {'data': data, 'updated_at': _now()};
        out = {'updated_at': settings[p]!['updated_at']};
      }
    } else if (path == '/library' && r.method == 'GET') {
      out = library[p] ?? [];
    } else if (path.startsWith('/library/') && r.method == 'PUT') {
      final m = j as Map<String, dynamic>;
      (library[p] ??= []).add({'meta_id': path.split('/').last, ...m});
      out = m;
    } else if (path == '/progress' && r.method == 'PUT') {
      final m = j as Map<String, dynamic>;
      saved.add(m);
      final watched = (m['position'] as num) / (m['duration'] as num) >= watchedAt;
      if (watched) history++;
      out = {'status': watched ? 'watched' : 'saved'};
    } else if (path == '/continue-watching' || path == '/history' || path == '/next-up' || path == '/watched') {
      out = const <Object>[];
    }
    final answer = out == null ? null : jsonEncode(out);
    if (r.method == 'GET' && wait != null) await wait;
    if (answer == null) {
      r.response.statusCode = 404;
    } else {
      r.response.headers.contentType = ContentType.json;
      r.response.write(answer);
    }
    await r.response.close();
  }
}
