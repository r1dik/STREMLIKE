import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/profiles.dart';

void main() {
  test('a friend profile can be allowed uncached streams', () {
    final p = Profile.fromJson({'id': 3, 'name': 'Pal', 'is_friend': true, 'uncached': true});
    expect(p.isFriend, isTrue);
    expect(p.seesUncached, isTrue);
    final again = Profile.fromJson(p.toJson());
    expect(again.seesUncached, isTrue);
  });

  test('older servers leave friends on cached streams only', () {
    final p = Profile.fromJson({'id': 3, 'name': 'Pal', 'is_friend': true});
    expect(p.seesUncached, isFalse);
  });
}
