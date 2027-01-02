import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/nav.dart';
import 'package:stream_player/tracker_client.dart';

// Run with: flutter test unit_test   (from app/)

void main() {
  test('the server gets each clock change, to the hour', () {
    // New York: summer time from 9 March 2025 07:00 UTC to 2 November 06:00 UTC.
    final on = DateTime.utc(2025, 3, 9, 7), off = DateTime.utc(2025, 11, 2, 6);
    int newYork(DateTime d) => d.isBefore(on) || !d.isBefore(off) ? -300 : -240;
    expect(TrackerClient.timeZone(from: DateTime.utc(2025), to: DateTime.utc(2025, 12, 20), offset: newYork),
        '0:-300,1741503600:-240,1762063200:-300');
    expect(TrackerClient.timeZone(from: DateTime.utc(2025), to: DateTime.utc(2026), offset: (_) => 540), '0:540');
  });

  test('Search on TV opens the Search tab', () {
    requestSearch('robots');
    expect(shellTab.value, 2); // 0 Home, 1 Browse, 2 Search
    expect(searchRequest.value, 'robots');
  });
}
