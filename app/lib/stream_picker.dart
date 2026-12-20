import 'dart:io' show Platform;
import 'dart:ui' show PlatformDispatcher;

import 'fancy_text.dart';
import 'languages.dart';
import 'models.dart';

/// What we can tell about a stream from the text your addon shows
/// (AIOStreams puts resolution, codec, HDR, size and cache status there).
/// The Windows app has the full mpv engine (Dolby TrueHD and friends);
/// the Android one doesn't yet.
/// Android builds with the full mpv engine (FULL_MPV=1) can decode it too.
const _fullMpv = String.fromEnvironment('FULL_MPV') == '1';
final bool canPlayTrueHd = Platform.isWindows || (Platform.isAndroid && _fullMpv);

/// Debrid services as addons label their streams ("[RD⚡]", "[TB+]", ...).
const debridServices = {
  'tb': 'TorBox',
  'rd': 'Real-Debrid',
  'ad': 'AllDebrid',
  'pm': 'Premiumize',
  'dl': 'Debrid-Link',
  'ed': 'EasyDebrid',
  'oc': 'Offcloud',
};

final _servicePatterns = {
  'tb': RegExp(r'\[TB|\bTB\b|torbox', caseSensitive: false),
  'rd': RegExp(r'\[RD|\bRD\b|real[- ]?debrid', caseSensitive: false),
  'ad': RegExp(r'\[AD|\bAD\b|all[- ]?debrid', caseSensitive: false),
  'pm': RegExp(r'\[PM|\bPM\b|premiumize', caseSensitive: false),
  'dl': RegExp(r'\[DL|debrid[- ]?link', caseSensitive: false),
  'ed': RegExp(r'\[ED|easy[- ]?debrid', caseSensitive: false),
  'oc': RegExp(r'\[OC|offcloud', caseSensitive: false),
};

/// Which debrid service a stream comes through ("rd", "tb", ...), if it says.
String? streamService(StreamItem s) {
  final text = [s.name, s.title, s.description].whereType<String>().join(' ');
  for (final e in _servicePatterns.entries) {
    if (e.value.hasMatch(text)) return e.key;
  }
  return null;
}

class StreamInfo {
  final int? height; // 2160, 1080, ...
  final bool hevc, av1;
  final bool hdr, dolbyVision;
  final bool uncached;
  /// Dolby TrueHD audio: the player can't decode it, so it plays silent
  /// unless the file has another audio track.
  final bool trueHd;
  final double? sizeGb;
  /// Where the file came from: untouched disc copy, disc encode, web.
  final bool remux, bluray, webDl, webRip;
  final bool atmos;
  StreamInfo({
    this.trueHd = false,
    this.remux = false,
    this.bluray = false,
    this.webDl = false,
    this.webRip = false,
    this.atmos = false,
    this.height,
    this.hevc = false,
    this.av1 = false,
    this.hdr = false,
    this.dolbyVision = false,
    this.uncached = false,
    this.sizeGb,
  });

  /// Dolby Vision with no HDR10 fallback layer shows wrong (green/purple)
  /// colours on most PC screens.
  bool get dolbyVisionOnly => dolbyVision && !hdr;

  factory StreamInfo.parse(StreamItem s) {
    final t = plainText([s.name, s.title, s.description, s.filename]
            .whereType<String>()
            .join(' '))
        .toLowerCase();
    bool has(String pattern) => RegExp(pattern).hasMatch(t);

    int? height;
    if (has(r'2160p|\b4k\b|\buhd\b')) {
      height = 2160;
    } else if (has(r'1440p|\b2k\b')) {
      height = 1440;
    } else if (has(r'1080p|\bfhd\b')) {
      height = 1080;
    } else if (has(r'720p|\bhd\b')) {
      height = 720;
    } else if (has(r'576p|480p|\bsd\b')) {
      height = 480;
    }

    double? size;
    final m = RegExp(r'(\d+(?:[.,]\d+)?)\s*(gb|gib|mb|mib)\b').firstMatch(t);
    if (m != null) {
      final n = double.tryParse(m.group(1)!.replaceAll(',', '.'));
      if (n != null) size = m.group(2)!.startsWith('g') ? n : n / 1024;
    }

    return StreamInfo(
      height: height,
      hevc: has(r'hevc|x265|h\.?265'),
      av1: has(r'\bav1\b'),
      hdr: has(r'hdr'),
      dolbyVision: has(r'\bdv\b|dolby ?vision|\bdovi\b'),
      trueHd: has(r'true ?-?hd'),
      remux: has(r'remux'),
      bluray: has(r'blu-?ray|bdrip|brrip|\bbd(?:25|50|66|100)?\b'),
      webRip: has(r'web-?rip'),
      webDl: has(r'web-?dl|\bweb\b(?![ ._-]?rip)'),
      atmos: has(r'atmos'),
      // AIOStreams/StremThru mark uncached results with ⏳ or the word.
      uncached: t.contains('⏳') || has(r'uncached|not cached|\[download\]'),
      sizeGb: size,
    );
  }
}

/// Flag emojis AIOStreams and other addons use for audio languages.
const _flags = <String, String>{
  '🇬🇧': 'eng', '🇺🇸': 'eng', '🇯🇵': 'jpn', '🇪🇸': 'spa', '🇲🇽': 'spa-la',
  '🇫🇷': 'fre', '🇩🇪': 'ger', '🇮🇹': 'ita', '🇵🇹': 'por', '🇧🇷': 'por-br',
  '🇷🇺': 'rus', '🇰🇷': 'kor', '🇨🇳': 'chi', '🇹🇼': 'chi', '🇮🇳': 'hin',
  '🇸🇦': 'ara', '🇵🇱': 'pol', '🇳🇱': 'dut', '🇹🇷': 'tur', '🇸🇪': 'swe',
  '🇹🇭': 'tha', '🇻🇳': 'vie', '🇮🇩': 'ind',
};

/// Languages a stream says it has, read from the addon's text and file name.
class StreamLanguages {
  /// Audio languages (codes from languages.dart). Empty = not stated.
  final Set<String> audio;
  /// "Multi" releases: several audio tracks, not all listed.
  final bool multiAudio;
  /// Subtitle languages mentioned ("Eng Sub", "English Subtitles", ...).
  final Set<String> subs;
  final bool multiSubs;
  StreamLanguages(this.audio, this.multiAudio, this.subs, this.multiSubs);

  factory StreamLanguages.parse(StreamItem s) {
    final raw = plainText([s.name, s.title, s.description, s.filename].whereType<String>().join(' \n '));
    final lower = raw.toLowerCase();
    final audio = <String>{};
    final subs = <String>{};

    // Language lists from formatters: "✓ JA · EN · SUB (EN)", "✓ EN · DUB".
    for (final line in raw.split('\n')) {
      final l = languageLine(line);
      if (l == null) continue;
      audio.addAll(l.audio);
      subs.addAll(l.subs);
    }

    for (final l in languages) {
      final words = [
        ...l.names.where((n) => RegExp(r'^[a-z ]+$').hasMatch(n)),
        // Upper-case 3-letter codes only ("ENG", "JPN"), to avoid matching words.
        ...l.codes.where((c) => c.length == 3).map((c) => c.toUpperCase()),
      ];
      for (final w in words) {
        final isCode = w == w.toUpperCase();
        final esc = RegExp.escape(w);
        // "English Subs", "ENG-Sub", "EngSub" are subtitles, not audio.
        final sub = isCode
            ? RegExp('(?<![A-Za-z])$esc[ ._-]?[Ss][Uu][Bb]')
            : RegExp('(?<![a-z])$esc[ ._-]?(sub|subs|subbed|subtitles?)(?![a-z])');
        final word = RegExp(isCode ? '(?<![A-Za-z])$esc(?![A-Za-z])' : '(?<![a-z])$esc(?![a-z])');
        final hay = isCode ? raw : lower;
        if (sub.hasMatch(hay)) {
          subs.add(l.code);
          // Also listed on its own elsewhere (e.g. "English | ENG Subs")?
          if (word.allMatches(hay).length > sub.allMatches(hay).length) audio.add(l.code);
        } else if (word.hasMatch(hay)) {
          audio.add(l.code);
        }
      }
      // Non-latin names ("日本語") anywhere.
      for (final n in l.names.where((n) => !RegExp(r'^[a-z ]+$').hasMatch(n))) {
        if (lower.contains(n)) audio.add(l.code);
      }
    }
    _flags.forEach((flag, code) {
      if (raw.contains(flag)) audio.add(code);
    });
    if (RegExp(r'(?<![a-z])esubs?(?![a-z])').hasMatch(lower)) subs.add('eng');

    final multiSubs = RegExp(r'multi(?:ple)?[ ._-]?sub').hasMatch(lower);
    final multiAudio = RegExp(r'multi[ ._-]?audio').hasMatch(lower) ||
        RegExp(r'(?<![a-z])multi(?![ ._-]?subs?)(?![a-z])').hasMatch(lower);

    // Anime shorthand when nothing more specific is given.
    // "Dual Audio" anime releases have English + Japanese even when only a
    // Japanese flag is shown; "Dub" means an English dub.
    if (RegExp(r'dual[ ._-]?audio').hasMatch(lower)) audio.addAll(['eng', 'jpn']);
    if (RegExp(r'(?<![a-z])(dub|dubs|dubbed|english dub)(?![a-z])').hasMatch(lower) &&
        !audio.any((x) => x != 'eng' && x != 'jpn')) {
      audio.add('eng');
    }
    if (subs.isEmpty && RegExp(r'(?<![a-z])(sub|subbed)(?![a-z])').hasMatch(lower)) subs.add('eng');

    return StreamLanguages(audio, multiAudio, subs, multiSubs);
  }

  static bool _same(String a, String b) => a.split('-').first == b.split('-').first;

  /// 2 = has your language, 1 = not stated / multi, 0 = only other languages.
  int audioScore(String pref) {
    if (pref.isEmpty) return 1;
    if (audio.any((a) => a == pref)) return 2;
    if (audio.any((a) => _same(a, pref))) return 2;
    if (audio.isEmpty || multiAudio) return 1;
    return 0;
  }

  int subScore(String pref) {
    if (pref.isEmpty || pref == 'off') return 1;
    if (subs.any((x) => _same(x, pref))) return 2;
    if (multiSubs) return 2;
    return 1;
  }
}

class PickPrefs {
  final int maxHeight; // 0 = match this screen
  final bool avoidDolbyVisionOnly;
  final bool skipUncached;
  final String audioLang; // '' = no preference
  final String subtitleLang; // '', 'off' or a language
  const PickPrefs({
    required this.maxHeight,
    required this.avoidDolbyVisionOnly,
    required this.skipUncached,
    this.audioLang = '',
    this.subtitleLang = '',
  });

  /// The tallest resolution worth playing on this device's screen.
  int get effectiveMaxHeight {
    if (maxHeight > 0) return maxHeight;
    var tallest = 0.0;
    for (final d in PlatformDispatcher.instance.displays) {
      final longSide = d.size.width > d.size.height ? d.size.width : d.size.height;
      if (longSide > tallest) tallest = longSide;
    }
    if (tallest == 0) return 1080;
    if (tallest >= 3200) return 2160; // 4K screen
    if (tallest >= 2400) return 1440;
    if (tallest >= 1800) return 1080;
    return 720;
  }
}

/// The release you last watched a show with, so later episodes can stick
/// to the same group, quality and source.
class ReleaseMemory {
  final String? bingeGroup;
  final String? group; // e.g. "SubsPlease", "NTb"
  final int? height;
  ReleaseMemory({this.bingeGroup, this.group, this.height});

  factory ReleaseMemory.of(StreamItem s) => ReleaseMemory(
      bingeGroup: s.bingeGroup, group: releaseGroupOf(s), height: StreamInfo.parse(s).height);

  Map<String, dynamic> toJson() => {'b': bingeGroup, 'g': group, 'h': height};
  factory ReleaseMemory.fromJson(Map<String, dynamic> j) =>
      ReleaseMemory(bingeGroup: j['b'] as String?, group: j['g'] as String?, height: j['h'] as int?);

  /// 3 = same source (bingeGroup), 2 = same group and quality, 1 = same group.
  int affinity(StreamItem s) {
    if (bingeGroup != null && s.bingeGroup == bingeGroup) return 3;
    final g = releaseGroupOf(s);
    if (group == null || g == null || g.toLowerCase() != group!.toLowerCase()) return 0;
    return StreamInfo.parse(s).height == height ? 2 : 1;
  }
}

/// Release group from the file name: "[SubsPlease] Show - 05.mkv" or
/// "Show.S01E05.1080p.WEB.x265-NTb.mkv".
String? releaseGroupOf(StreamItem s) {
  for (final text in [s.filename, s.title, s.description]) {
    if (text == null) continue;
    final line = text.split('\n').first.trim();
    final anime = RegExp(r'^\[([^\]]{2,30})\]').firstMatch(line);
    if (anime != null) return anime.group(1)!.trim();
    final scene = RegExp(r'-([A-Za-z0-9]{2,15})(?:\.(?:mkv|mp4|avi|m4v|webm|ts))?$').firstMatch(line);
    if (scene != null) return scene.group(1);
  }
  return null;
}

/// What "skip this release" remembers: the release group, or the file itself.
String? badReleaseKey(StreamItem s) {
  final g = releaseGroupOf(s);
  if (g != null) return 'group:${g.toLowerCase()}';
  if (s.infoHash != null) return 'hash:${s.infoHash!.toLowerCase()}';
  if (s.filename != null) return 'file:${s.filename!.toLowerCase()}';
  return null;
}

/// Releases this device can't show properly go last.
List<StreamItem> demoteBadReleases(Set<String> bad, List<StreamItem> streams) {
  if (bad.isEmpty) return streams;
  bool isBad(StreamItem s) => bad.contains(badReleaseKey(s));
  return [...streams.where((s) => !isBad(s)), ...streams.where(isBad)];
}

StreamItem? pickBestStream(List<StreamItem> streams, PickPrefs prefs, {ReleaseMemory? prefer}) =>
    rankStreams(streams, prefs, prefer: prefer).firstOrNull;

/// Every playable stream, best first. The player falls back down this list
/// when a stream won't play.
///
/// 1. Streams that suit this device and are in (or may be in) your audio
///    language, then ones only over the resolution cap, then Dolby
///    Vision-only, then ones clearly in another language, uncached last.
/// 2. Within each group: your audio language stated, same release as last
///    time, your subtitle language stated, then your addon's own order.
List<StreamItem> rankStreams(List<StreamItem> streams, PickPrefs prefs,
    {ReleaseMemory? prefer}) {
  final playable = streams.where((s) => s.playable).toList();
  final maxH = prefs.effectiveMaxHeight;

  final keys = <StreamItem, List<int>>{};
  for (var i = 0; i < playable.length; i++) {
    final s = playable[i];
    final info = StreamInfo.parse(s);
    final lang = StreamLanguages.parse(s);
    final audio = lang.audioScore(prefs.audioLang);
    int group;
    if (prefs.skipUncached && info.uncached) {
      group = 9;
    } else if (audio == 0) {
      group = 5; // playable, but in another language
    } else if (prefs.avoidDolbyVisionOnly && info.dolbyVisionOnly) {
      group = 2;
    } else if (info.trueHd && !canPlayTrueHd) {
      group = 2; // this device would play it with no sound

    } else if (info.height != null && info.height! > maxH) {
      group = 1;
    } else {
      group = 0;
    }
    keys[s] = [
      group,
      -audio,
      -(prefer?.affinity(s) ?? 0),
      -lang.subScore(prefs.subtitleLang),
      i, // addon order
    ];
  }
  int cmp(List<int> a, List<int> b) {
    for (var i = 0; i < a.length; i++) {
      final c = a[i].compareTo(b[i]);
      if (c != 0) return c;
    }
    return 0;
  }

  return playable..sort((a, b) => cmp(keys[a]!, keys[b]!));
}

/// Short human summary, e.g. "1080p · HEVC · HDR · 4.2 GB".
String describeStream(StreamItem s) {
  final i = StreamInfo.parse(s);
  final l = StreamLanguages.parse(s);
  String names(Set<String> codes) =>
      codes.map((c) => languageByCode(c)?.name.split(' (').first ?? c).toSet().join(' + ');
  return [
    if (i.height != null) i.height == 2160 ? '4K' : '${i.height}p',
    if (i.av1) 'AV1' else if (i.hevc) 'HEVC',
    if (i.dolbyVision && i.hdr) 'DV + HDR' else if (i.dolbyVision) 'Dolby Vision' else if (i.hdr) 'HDR',
    if (i.sizeGb != null) '${i.sizeGb!.toStringAsFixed(1)} GB',
    if (l.audio.isNotEmpty) '${names(l.audio)}${l.multiAudio ? ' + more' : ''} audio'
    else if (l.multiAudio) 'Multi audio',
    if (l.subs.isNotEmpty) '${names(l.subs)} subs' else if (l.multiSubs) 'Multi subs',
  ].join(' · ');
}
