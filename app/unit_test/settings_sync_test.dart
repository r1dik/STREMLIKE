import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/settings_sync.dart';

// Run with: flutter test unit_test   (from app/)

void main() {
  const oldList = '["https://streams.example/manifest.json","https://meta.example/old/manifest.json"]';

  test('nothing changed since the last sync sends nothing', () {
    final snap = {'addonUrls': oldList, 'subSize': 40.0, 'autoNext': true};
    expect(SettingsSync.changedSince(snap, Map.of(snap)), isEmpty);
  });

  test('only the settings changed here are sent, with their old values', () {
    final snap = {'addonUrls': oldList, 'subSize': 40.0, 'audioLang': 'jpn'};
    final now = {'addonUrls': oldList, 'subSize': 48.0, 'tmdbKey': 'k'};
    expect(SettingsSync.changedSince(snap, now), {'subSize': 40.0, 'audioLang': 'jpn', 'tmdbKey': null});
  });

  test('lists compare by value', () {
    expect(
        SettingsSync.changedSince({
          'hiddenTitles': ['a', 'b']
        }, {
          'hiddenTitles': ['a', 'b']
        }),
        isEmpty);
    expect(
        SettingsSync.changedSince({
          'hiddenTitles': ['a', 'b']
        }, {
          'hiddenTitles': ['b', 'a']
        }),
        {
          'hiddenTitles': ['a', 'b']
        });
  });

  test('snapshot text is read back, broken text is ignored', () {
    expect(SettingsSync.readSnapshot('{"subSize":40}'), {'subSize': 40});
    expect(SettingsSync.readSnapshot(null), isNull);
    expect(SettingsSync.readSnapshot('not json'), isNull);
    expect(SettingsSync.readSnapshot('[1]'), isNull);
  });
}
