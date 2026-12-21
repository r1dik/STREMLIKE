import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/trailer.dart';

void main() {
  test('a trailer that failed is left alone for a few hours', () {
    final t = DateTime(2026, 1, 1, 12);
    expect(TrailerFailures.recent('a', now: t), isFalse);
    TrailerFailures.add('a', now: t);
    expect(TrailerFailures.recent('a', now: t.add(const Duration(hours: 5))), isTrue);
    expect(TrailerFailures.recent('b', now: t), isFalse);
    expect(TrailerFailures.recent('a', now: t.add(const Duration(hours: 6))), isFalse);
  });
}
