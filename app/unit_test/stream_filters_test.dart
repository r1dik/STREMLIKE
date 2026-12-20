import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/models.dart';
import 'package:stream_player/stream_filters.dart';
import 'package:stream_player/stream_picker.dart';

// Run with: flutter test unit_test   (from app/)

StreamItem st(String name, String description) =>
    StreamItem(addonName: 'AIOStreams', name: name, description: description, url: 'https://x/$name');

void main() {
  // Like the Dune: Part Two list Bryan sent: 7 versions.
  final remux4k = st('[TB⚡] 4K', '🎥 BluRay REMUX 🎞️ HEVC DV HDR10 🎧 TrueHD Atmos 7.1 📦 76.5 GB 🇬🇧');
  final web4k = st('[TB⚡] 4K', '🎥 WEB-DL 🎞️ HEVC DV 🎧 DDP Atmos 5.1 📦 28.2 GB 🇬🇧');
  final remux1080 = st('[TB⚡] 1080p', '🎥 BluRay REMUX 🎞️ AVC 🎧 TrueHD Atmos 📦 37.5 GB 🇬🇧');
  final web1080 = st('[TB⚡] 1080p', '🎥 WEB-DL 🎞️ AVC 🎧 DDP Atmos 📦 10.5 GB 🇬🇧 🇫🇷');
  final bluray1080 = st('[TB⚡] 1080p', '🎥 BluRay 🎞️ x265 🎧 DTS 📦 8.1 GB 🇫🇷');
  final rip720 = st('[TB⏳] 720p', '🎥 WEBRip 🎞️ x264 📦 1.4 GB');
  final hdr4k = st('[TB⚡] 4K', '🎥 BluRay 🎞️ HEVC HDR10 📦 20 GB');
  final all = [remux4k, web4k, remux1080, web1080, bluray1080, rip720, hdr4k];

  StreamFilterState state([List<StreamItem>? streams]) =>
      StreamFilterState(streams ?? all, allStreamFilters());

  Map<String, int> counts(StreamFilterState f, Set<String> picked) =>
      {for (final c in f.chips(picked)) c.filter.id: c.count};

  test('reads source and Atmos from the stream text', () {
    final r = StreamInfo.parse(remux4k);
    expect(r.remux, isTrue);
    expect(r.atmos, isTrue);
    expect(StreamFacts.of(remux4k).source, 'remux'); // not BluRay too
    expect(StreamFacts.of(web4k).source, 'webdl');
    expect(StreamFacts.of(bluray1080).source, 'bluray');
    expect(StreamFacts.of(rip720).source, 'webrip');
    expect(StreamInfo.parse(bluray1080).atmos, isFalse);
  });

  test('chips with counts, only ones that split the list', () {
    final c = counts(state(), {});
    expect(c['4k'], 3);
    expect(c['1080p'], 3);
    expect(c['720p'], 1);
    expect(c['remux'], 2);
    expect(c['bluray'], 2);
    expect(c['webdl'], 2);
    expect(c['webrip'], 1);
    expect(c['dv'], 2);
    expect(c['hdr'], 2);
    expect(c['atmos'], 4);
    expect(c['lang:eng'], 4);
    expect(c['instant'], 6);
    expect(c.containsKey('sd'), isFalse); // nothing in SD
    expect(c.containsKey('1440p'), isFalse);
  });

  test('a chip that matches every stream is left out', () {
    final c = counts(state([remux1080, web1080]), {});
    expect(c.containsKey('1080p'), isFalse);
    expect(c.containsKey('atmos'), isFalse);
    expect(c['remux'], 1);
  });

  test('same group widens, different groups narrow', () {
    final f = state();
    expect(f.apply({'4k'}), [remux4k, web4k, hdr4k]);
    expect(f.apply({'4k', '1080p'}).length, 6);
    expect(f.apply({'4k', 'atmos'}), [remux4k, web4k]);
    expect(f.apply({'remux', 'atmos'}), [remux4k, remux1080]);
    expect(f.apply({}), all);
  });

  test('counts follow the other groups picks', () {
    final c = counts(state(), {'4k'});
    expect(c['4k'], 3); // own group ignores itself
    expect(c['1080p'], 3); // tapping it would add the 1080p ones
    expect(c['remux'], 1);
    expect(c['atmos'], 2);
    expect(c['webrip'], 0);
  });

  test('saved picks: unknown or empty-result picks are dropped', () {
    final f = state();
    expect(f.usable(['4k', 'gone']), {'4k'});
    expect(f.usable(['sd']), isEmpty); // nothing is SD in this list
    expect(f.usable(['webrip', 'dv']), isEmpty); // together they leave nothing
  });

  test('language chips follow the show\'s language', () {
    final f = StreamFilterState(all, allStreamFilters(audioLang: 'fre'));
    final c = counts(f, {});
    expect(c['lang:fre'], 2);
    expect(c['subs:fre'], isNull); // no stream lists French subs
    expect(f.chips({}).firstWhere((c) => c.filter.id == 'lang:fre').filter.label, 'French audio');
  });
}
