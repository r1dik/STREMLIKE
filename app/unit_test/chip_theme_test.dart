import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/theme.dart';

// Run with: flutter test unit_test   (from app/)

Color labelColor(WidgetTester t, String text) {
  final rich = t.widget<RichText>(find.descendant(of: find.byType(FilterChip), matching: find.byType(RichText))
      .evaluate()
      .map((e) => e.widget as RichText)
      .where((r) => r.text.toPlainText().contains(text))
      .map((r) => find.byWidget(r))
      .first);
  return rich.text.style!.color!;
}

void main() {
  // Picked chips used to show cream text on their cream fill (build 162).
  testWidgets('picked chips get dark text, others cream', (t) async {
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: Scaffold(
        body: Row(children: [
          FilterChip(label: const Text('4K'), selected: true, onSelected: (_) {}),
          FilterChip(label: const Text('Remux'), selected: false, onSelected: (_) {}),
        ]),
      ),
    ));
    expect(labelColor(t, '4K'), Sp.ink);
    expect(labelColor(t, 'Remux'), Sp.cream);
  });
}
