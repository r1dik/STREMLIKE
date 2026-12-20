import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/app_log.dart';

// Run with: flutter test unit_test   (from app/)

void main() {
  test('links keep only the site, so no keys are saved', () {
    expect(AppLog.hideLinks('Failed to open https://user:pw@cdn.example:8080/dl/SECRET/a%20b.mkv?token=T next'),
        'Failed to open https://cdn.example:8080/... next');
    expect(AppLog.hideLinks('uri=http://x.example/SECRET/manifest.json'), 'uri=http://x.example/...');
    expect(AppLog.hideLinks('https://x.example?key=SECRET'), 'https://x.example/...');
    expect(AppLog.hideLinks('package:stream_player/main.dart:10'), 'package:stream_player/main.dart:10');
  });

  test('lines are on disk at once, and the run before is in the report', () {
    final dir = Directory.systemTemp.createTempSync('applog');
    final logs = Directory('${dir.path}${Platform.pathSeparator}logs')..createSync();
    for (var i = 1; i <= 8; i++) {
      File('${logs.path}${Platform.pathSeparator}run-100000000000$i-1.log')
          .writeAsStringSync('Started run$i\n10:00:00  last step $i\n${i == 7 ? '10:00:01  App closed normally\n' : ''}');
    }
    AppLog.add('before the file');
    AppLog.openFile(dir.path);
    AppLog.add('opening https://x.example/SECRET');

    final files = logs.listSync().whereType<File>().toList()..sort((a, b) => a.path.compareTo(b.path));
    expect(files.length, 6);
    final now = files.last.readAsStringSync();
    expect(now, contains('before the file'));
    expect(now, contains('opening https://x.example/...'));
    expect(now, isNot(contains('SECRET')));

    final report = AppLog.text();
    expect(report, contains('last step 8'));
    expect(report, contains('Started run8, ended without closing normally'));
    expect(report, contains('Started run7, closed normally'));
    expect(report, isNot(contains('last step 6')));
  });
}
