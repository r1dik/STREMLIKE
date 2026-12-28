import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stream_player/device.dart';
import 'package:stream_player/screens/watch_order_screen.dart';
import 'package:stream_player/settings.dart';
import 'package:stream_player/theme.dart';
import 'watch_order_test.dart' as data;

void main() {
  for (final (name, size, story) in const [('phone', Size(360, 740), false), ('tv', Size(960, 540), true), ('pc', Size(1400, 860), false)]) {
    testWidgets('picture $name', (t) async {
      SharedPreferences.setMockInitialValues({});
      await t.runAsync(() async {
      final fonts = jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
      for (final f in fonts) {
        final l = FontLoader(f['family'] as String);
        for (final a in f['fonts'] as List) { l.addFont(rootBundle.load(a['asset'] as String)); }
        await l.load();
      }
      });
      Device.isTv = name == 'tv';
      t.view.physicalSize = size; t.view.devicePixelRatio = 1;
      final key = GlobalKey();
      await t.pumpWidget(RepaintBoundary(key: key, child: ChangeNotifierProvider.value(value: AppState(), child: MaterialApp(debugShowCheckedModeBanner: false,
        theme: buildTheme(), home: WatchOrderScreen(type: 'series', id: 'mal:2', name: 'Ghosts Again', load: () async => data.ghosts())))));
      await t.pump(); await t.pump(const Duration(milliseconds: 400));
      if (story) { await t.tap(find.text('Story order')); await t.pump(const Duration(milliseconds: 400)); }
      await t.runAsync(() async {
        final img = await (key.currentContext!.findRenderObject() as RenderRepaintBoundary).toImage();
        final png = await img.toByteData(format: ui.ImageByteFormat.png);
        File('/tmp/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
      Device.isTv = false;
    });
  }
}
