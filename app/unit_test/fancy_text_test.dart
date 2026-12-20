import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/fancy_text.dart';
import 'package:stream_player/models.dart';
import 'package:stream_player/stream_filters.dart';
import 'package:stream_player/stream_picker.dart';

// Run with: flutter test unit_test   (from app/)

StreamItem st(String name, String description) =>
    StreamItem(addonName: 'SELection', name: name, description: description, url: 'https://x/$name');

// Zoids: Chaotic Century S01E01 as Bryan's AIOStreams (SEL template) shows it,
// languages in small capitals (Dec 20, build 165 showed no English chips).
final zoids = [
  st('1080ᴘ ⚡\n(Bluray)', '☁ Zoids Chaotic Centur... S01·E01\n▣ AVC ♬ AAC ♯ 2.0\n'
      '◈ 987 MB / 60.3 GB · 5.51 ᴹᵇᵖˢ\n🛡 [TB] Library · Deka-Z\n✓ ᴊᴀ · ᴇɴ · sᴜʙ (ᴇɴ)'),
  st('720ᴘ ⚡\n(Bluray)', '☁ Zoids E01\n▣ AVC ✧ 10bit ♬ AAC ♯ 2.0\n◈ 284 MB / 17.7 GB · 1.59 ᴹᵇᵖˢ · 1d\n'
      '🛡 [TB] CometTorz · SFEO-Raws'),
  st('720ᴘ ⚡\n(Bluray)', '✎ Zoids Chaotic Centur... E01\n▣ HEVC ✧ 10bit ♬ AAC ♯ 2.0\n'
      '🛡 [TB] CometTorz · Shiniori-Raws\n✓ ᴊᴀ\n» ᴀɴɪᴍᴇ ʀᴀᴡs ⁻¹⁰⁰⁰⁰'),
  st('480ᴘ ⚡\n(Dvdrip)', '✎ Zoids Chaotic Centur... S01·E01\n▣ HEVC ♬ DD · FLAC ♯ 2.0\n'
      '🛡 [TB] CometTorz · A&C\n✓ ᴊᴀ · ᴇɴ · sᴜʙ (ᴇɴ)'),
  st('480ᴘ ⚡\n(Dvdrip)', '✎ Zoids Chaotic Centur... E01\n▣ AVC ♬ AAC\n🛡 [TB] CometTorz\n'
      '✓ ᴇɴ · ᴍᴜʟᴛɪ\n» ᴅᴜʙs ᴏɴʟʏ'),
  st('360ᴘ ⚡', '✎ Zoids E01\n♯ 2.0\n🛡 [TB] CometTorz · ass\n✓ ᴇɴ · ᴅᴜʙ\n» ᴅᴜʙs ᴏɴʟʏ'),
];

void main() {
  test('small capitals, superscripts and maths letters become plain text', () {
    expect(plainText('✓ ᴊᴀ · ᴇɴ · sᴜʙ (ᴇɴ)'), '✓ JA · EN · SUB (EN)');
    expect(plainText('sᴜʙ (ᴇɴ · ᴇɴᶠᵒʳᶜᵉᵈ · ᴇɴᵈᵘᵇ)'), 'SUB (EN · EN forced · EN dub)');
    expect(plainText('🎥 ʙʟᴜʀᴀʏ ʀᴇᴍᴜx'), '🎥 BLURAY REMUX');
    expect(plainText('𝟭𝟬𝟴𝟬𝗽 𝗛𝗗𝗥'), '1080p HDR');
    expect(plainText('Deka-Z · Erai-raws 1080p'), 'Deka-Z · Erai-raws 1080p');
  });

  test('language lines: codes before SUB are audio, inside SUB are subtitles', () {
    final a = languageLine('✓ JA · EN · SUB (EN · EN forced · EN dub)')!;
    expect(a.audio, {'jpn', 'eng'});
    expect(a.subs, {'eng'});
    expect(languageLine('✓ EN · DUB')!.audio, {'eng'});
    expect(languageLine('✓ JA')!.audio, {'jpn'});
    expect(languageLine('IT'), isNull); // a title, not Italian
    expect(languageLine('🛡 [TB] CometTorz · A&C'), isNull);
    expect(languageLine('» DUBS ONLY'), isNull);
  });

  test('Zoids streams read English audio and subtitles', () {
    final l = zoids.map(StreamLanguages.parse).toList();
    expect(l[0].audio, {'jpn', 'eng'});
    expect(l[0].subs, {'eng'});
    expect(l[1].audio, isEmpty);
    expect(l[2].audio, {'jpn'});
    expect(l[3].audio, containsAll(['jpn', 'eng']));
    expect(l[4].audio, {'eng'});
    expect(l[4].multiAudio, isTrue);
    expect(l[5].audio, {'eng'});
    expect(StreamInfo.parse(zoids[0]).height, 1080);
  });

  test('Zoids list shows English audio and English subs chips', () {
    final f = StreamFilterState(zoids, allStreamFilters());
    final c = {for (final x in f.chips({})) x.filter.id: x.count};
    expect(c['lang:eng'], 4);
    expect(c['subs:eng'], 2);
  });

  test('small-capital source and HDR words count for chips', () {
    final i = StreamInfo.parse(st('2160ᴘ', '🎥 ʙʟᴜʀᴀʏ ʀᴇᴍᴜx\n📺 ᴅᴠ · ʜᴅʀ10\n🎧 ᴛʀᴜᴇʜᴅ ᴀᴛᴍᴏs'));
    expect(i.height, 2160);
    expect(i.remux, isTrue);
    expect(i.dolbyVision, isTrue);
    expect(i.hdr, isTrue);
    expect(i.atmos, isTrue);
  });
}
