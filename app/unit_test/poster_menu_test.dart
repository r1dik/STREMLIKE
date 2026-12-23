import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stream_player/settings.dart';
import 'package:stream_player/widgets/media_menu.dart';
import 'package:stream_player/widgets/poster.dart';

// Run with: flutter test unit_test   (from app/)

void main() {
  testWidgets('holding a poster opens its menu, every time', (t) async {
    SharedPreferences.setMockInitialValues({});
    final app = AppState();
    await t.pumpWidget(ChangeNotifierProvider.value(
      value: app,
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ListView(scrollDirection: Axis.horizontal, children: [
              PosterCard(
                title: 'Movie',
                width: 120,
                onTap: () {},
                onMenu: (p) => showMediaMenu(context, p, const MediaRef(type: 'movie', metaId: 'tt1', name: 'Movie')),
              ),
            ]),
          ),
        ),
      ),
    ));
    for (var i = 0; i < 3; i++) {
      final finger = await t.startGesture(t.getCenter(find.byType(PosterCard)));
      await t.pump(const Duration(milliseconds: 700));
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('View details'), findsOneWidget, reason: 'press ${i + 1}');
      await finger.up();
      await t.pumpAndSettle();
      await t.tapAt(const Offset(700, 500)); // close it
      await t.pumpAndSettle();
      expect(find.text('View details'), findsNothing);
    }
  });
}
