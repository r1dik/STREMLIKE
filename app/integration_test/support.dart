import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stream_player/addon_client.dart';
import 'package:stream_player/app_log.dart';
import 'package:stream_player/desktop.dart';
import 'package:stream_player/device.dart';
import 'package:stream_player/main.dart' show StreamPlayerApp, navigatorKey;
import 'package:stream_player/screens/player_screen.dart';
import 'package:stream_player/screens/streams_screen.dart';
import 'package:stream_player/settings.dart';
import 'package:stream_player/tracker_client.dart';

// The real app against a real server (tracker/) and a pretend addon with
// small test videos (see the workflow that starts them).

final serverUrl = Platform.environment['SERVER'] ?? 'http://127.0.0.1:8099';
const addonUrl = 'http://127.0.0.1:7001';
const token = 'test-token-0123456789abcdef';

late IntegrationTestWidgetsFlutterBinding binding;
late AppState app;
int profile = 1;
int _n = 0;

void Function(String)? step;
Future<void> setUpAll_() async {
  binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  HttpOverrides.global = null;
  SharedPreferences.setMockInitialValues({});
  MediaKit.ensureInitialized();
  await Device.init();
  AppLog.openFile(Device.supportDir);
  await Desktop.instance.init(const []);
  await api('PUT', '/settings/app', body: {
    'data': {'addonUrls': jsonEncode(['$addonUrl/manifest.json'])}
  }, as: 1);
}

Future<dynamic> api(String method, String path, {Object? body, int? as, String? base, Map<String, String> more = const {}}) async {
  final c = HttpClient();
  try {
    final r = await c.openUrl(method, Uri.parse('${base ?? serverUrl}$path'));
    r.headers.set('Authorization', 'Bearer $token');
    r.headers.set('Content-Type', 'application/json');
    r.headers.set('X-Profile', '${as ?? profile}');
    more.forEach(r.headers.set);
    if (body != null) r.add(utf8.encode(jsonEncode(body)));
    final res = await r.close();
    final text = await utf8.decodeStream(res);
    if (res.statusCode >= 400) throw Exception('$method $path: ${res.statusCode} $text');
    return text.isEmpty || text == 'ok' ? null : jsonDecode(text);
  } finally {
    c.close(force: true);
  }
}

Future<List<String>> addonLog() async => List<String>.from(await api('GET', '/_log', base: addonUrl) as List);

/// Opens the app on a new profile. [settings]: this profile's saved settings.
Future<void> startApp(WidgetTester t,
    {Map<String, dynamic> settings = const {}, Map<String, Object> device = const {}, bool tv = false, bool phone = false,
    int? as, Future<void> Function()? before}) async {
  Device.isTv = tv;
  Device.touchForTests = phone ? true : null;
  final size = phone ? const Size(400, 840) : (tv ? const Size(960, 540) : null);
  await binding.setSurfaceSize(size);
  if (size != null) {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
  } else {
    t.view.reset();
  }
  if (as == null) {
    final u = await api('POST', '/users', body: {'name': '${Platform.environment['WHO'] ?? 'Test'}${++_n}'}, as: 1) as Map;
    profile = u['id'] as int;
    await api('PUT', '/settings/app', body: {
      'data': {'notifyNewEpisodes': false, ...settings}
    });
  } else {
    profile = as;
  }
  await before?.call();
  TrackerClient.forgetRecent();
  AddonClient.forgetKept();
  SharedPreferences.setMockInitialValues({
    'trackerUrl': serverUrl,
    'trackerToken': token,
    'profileId': profile,
    'askWhoOnStart': false,
    'autoCheckUpdates': false,
    'tabIndex': 0,
    'upscaleWhen': 'off',
    if (!const bool.fromEnvironment('HW', defaultValue: true)) 'hardwareDecoding': false,
    ...device,
  });
  app = AppState();
  await app.load();
  for (var i = 0; i < 60 && (app.manifests.isEmpty || !app.trackerFeatures.contains('brain')); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  expect(app.manifests, hasLength(1), reason: 'addons come from the main profile: ${app.syncStatus} ${app.addonErrors}');
  await t.pumpWidget(ChangeNotifierProvider.value(value: app, child: StreamPlayerApp(key: UniqueKey())));
  await wait(t, 1);
}

/// Closes everything, so players stop before the next test.
Future<void> stopApp(WidgetTester t) async {
  if (Desktop.instance.inMini) await Desktop.instance.exitMini();
  await Desktop.instance.setAppFullScreen(false);
  await t.pumpWidget(const SizedBox());
  await wait(t, 1.5);
  t.view.reset();
  await binding.setSurfaceSize(null);
  Device.isTv = false;
  Device.touchForTests = null;
}

Future<void> wait(WidgetTester t, double seconds) => t.pump(Duration(milliseconds: (seconds * 1000).round()));

Future<void> waitFor(WidgetTester t, bool Function() ok, String what, {int max = 30}) async {
  final end = DateTime.now().add(Duration(seconds: max));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) {
      await shot('stuck-${what.replaceAll(RegExp(r'\W+'), '-')}');
      debugPrint('STUCK on $what. Texts: ${texts(t).take(60).join(' | ')}');
      debugPrint('LOG ${AppLog.text().split('\n').reversed.take(25).toList().reversed.join('\n')}');
      fail('Waited $max s for $what');
    }
    await t.pump(const Duration(milliseconds: 100));
  }
}

Iterable<String> texts(WidgetTester t) => t
    .widgetList<Text>(find.byType(Text))
    .map((w) => w.data ?? w.textSpan?.toPlainText() ?? '')
    .where((s) => s.trim().isNotEmpty);

bool shows(String text) => find.textContaining(text).evaluate().isNotEmpty;
Future<void> waitText(WidgetTester t, String text, {int max = 30}) => waitFor(t, () => shows(text), '"$text"', max: max);
Future<void> waitGone(WidgetTester t, String text, {int max = 30}) =>
    waitFor(t, () => !shows(text), '"$text" to go', max: max);

Finder _text(String text) {
  final exact = find.text(text);
  return exact.evaluate().isNotEmpty ? exact : find.textContaining(text);
}

/// Scrolls the page until [text] is there (rows further down aren't built yet).
Future<void> scrollTo(WidgetTester t, String text) async {
  final size = t.view.physicalSize / t.view.devicePixelRatio;
  for (var i = 0; i < 12 && !shows(text); i++) {
    await t.dragFrom(Offset(size.width * 0.6, size.height * 0.7), Offset(0, -size.height * 0.4));
    await wait(t, 0.4);
  }
  await waitText(t, text);
  await t.ensureVisible(_text(text).first);
  await wait(t, 0.4);
}

Future<void> tapText(WidgetTester t, String text) async {
  await waitText(t, text);
  await wait(t, 0.4); // slides and fades in
  await t.tap(_text(text).last, warnIfMissed: false);
  await wait(t, 0.4);
}

/// A key as a keyboard (PC) or a remote (Fire TV) sends it.
Future<void> key(WidgetTester t, LogicalKeyboardKey k, {int times = 1, double then = 0.3}) async {
  for (var i = 0; i < times; i++) {
    if (k == LogicalKeyboardKey.goBack) {
      // Android: a Back nobody handled as a key closes the page.
      final used = await t.sendKeyEvent(k, platform: 'android', physicalKey: PhysicalKeyboardKey.escape);
      if (!used) await t.binding.handlePopRoute();
    } else {
      await t.sendKeyEvent(k, platform: Device.isTv ? 'android' : 'windows');
    }
    await wait(t, 0.08);
  }
  await wait(t, then);
}

/// What the remote is on.
String focusedText(WidgetTester t) {
  final f = FocusManager.instance.primaryFocus;
  final c = f?.context;
  if (c == null || f is FocusScopeNode) return '(nothing)';
  final out = <String>[];
  void visit(Element e) {
    final w = e.widget;
    if (w is Text) out.add(w.data ?? w.textSpan?.toPlainText() ?? '');
    if (w is Icon && out.isEmpty) out.add('icon ${w.icon?.codePoint}');
    e.visitChildren(visit);
  }

  (c as Element).visitChildren(visit);
  return out.isEmpty ? '${f?.debugLabel ?? f}' : out.take(4).join(' / ');
}

PlayerScreen? get playerPage =>
    find.byType(PlayerScreen, skipOffstage: false).evaluate().map((e) => e.widget as PlayerScreen).lastOrNull;

Player player(WidgetTester t) =>
    (t.state(find.byType(PlayerScreen, skipOffstage: false).last) as dynamic).player as Player;
double pos(WidgetTester t) => player(t).state.position.inMilliseconds / 1000;

Future<void> seekTo(WidgetTester t, double s) async {
  await player(t).seek(Duration(milliseconds: (s * 1000).round()));
  await wait(t, 0.6);
}

/// Opens an episode or movie the way a click on it does, and waits for the
/// video itself.
Future<void> play(WidgetTester t, String videoId, {String type = 'series', bool started = true}) async {
  final parts = videoId.split(':');
  final meta = type == 'movie' ? videoId : (parts.first == 'kitsu' ? '${parts[0]}:${parts[1]}' : parts.first);
  navigatorKey.currentState!.push(MaterialPageRoute<void>(
      builder: (_) => StreamsScreen(type: type, metaId: meta, videoId: videoId)));
  if (!started) return;
  await playing(t, videoId);
}

Future<void> playing(WidgetTester t, String videoId, {int max = 45}) async {
  await waitFor(t, () => playerPage?.args.videoId == videoId, 'the player for $videoId', max: max);
  await waitFor(t, () => player(t).state.duration.inSeconds > 60 && pos(t) > 1.2, '$videoId to play', max: max);
}

Future<List<Map<String, dynamic>>> history([String? metaId]) async => List<Map<String, dynamic>>.from(
    await api('GET', '/history${metaId == null ? '' : '?meta_id=$metaId'}') as List);

/// A picture of the app, kept with the test run.
Future<void> shot(String name) async {
  try {
    final view = RendererBinding.instance.renderViews.first;
    final layer = view.debugLayer! as OffsetLayer;
    final img = await layer.toImage(Offset.zero & (view.configuration.logicalConstraints.biggest * view.configuration.devicePixelRatio));
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    final dir = Directory(const String.fromEnvironment('SHOTS', defaultValue: 'shots'))..createSync(recursive: true);
    File('${dir.path}/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
  } catch (e) {
    debugPrint('No picture for $name: $e');
  }
}
