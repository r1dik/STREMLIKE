import 'dart:ui' show PlatformDispatcher;

import 'models.dart';

/// What we can tell about a stream from the text your addon shows
/// (AIOStreams puts resolution, codec, HDR, size and cache status there).
class StreamInfo {
  final int? height; // 2160, 1080, ...
  final bool hevc, av1;
  final bool hdr, dolbyVision;
  final bool uncached;
  final double? sizeGb;
  StreamInfo({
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
    final t = [s.name, s.title, s.description, s.filename]
        .whereType<String>()
        .join(' ')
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
      // AIOStreams/StremThru mark uncached results with ⏳ or the word.
      uncached: t.contains('⏳') || has(r'uncached|not cached|\[download\]'),
      sizeGb: size,
    );
  }
}

class PickPrefs {
  final int maxHeight; // 0 = match this screen
  final bool avoidDolbyVisionOnly;
  final bool skipUncached;
  const PickPrefs({
    required this.maxHeight,
    required this.avoidDolbyVisionOnly,
    required this.skipUncached,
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

/// Picks the best stream for this device.
///
/// Your addon's own order is kept as the main ranking (AIOStreams already
/// sorts by your settings); we only skip streams this device shouldn't play:
/// above the screen's resolution, Dolby Vision without HDR, or uncached.
/// If every stream gets skipped, the first playable one is used.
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

StreamItem? pickBestStream(List<StreamItem> streams, PickPrefs prefs, {ReleaseMemory? prefer}) =>
    rankStreams(streams, prefs, prefer: prefer).firstOrNull;

/// Every playable stream, best first: streams that suit this device (in your
/// addon's order), then ones only over the resolution cap, then the rest.
/// The player falls back down this list when a stream won't play.
List<StreamItem> rankStreams(List<StreamItem> streams, PickPrefs prefs,
    {ReleaseMemory? prefer}) {
  final playable = streams.where((s) => s.playable).toList();
  final maxH = prefs.effectiveMaxHeight;
  int tier(StreamItem s) {
    final i = StreamInfo.parse(s);
    if (prefs.skipUncached && i.uncached) return 3;
    if (prefs.avoidDolbyVisionOnly && i.dolbyVisionOnly) return 2;
    if (i.height != null && i.height! > maxH) return 1;
    return 0;
  }

  final tiers = {for (final s in playable) s: tier(s)};
  final aff = {for (final s in playable) s: prefer?.affinity(s) ?? 0};
  // Inside each tier: same release as last time first, then addon order.
  return [
    for (var t = 0; t <= 3; t++)
      for (var a = 3; a >= 0; a--) ...playable.where((s) => tiers[s] == t && aff[s] == a),
  ];
}

/// Short human summary, e.g. "1080p · HEVC · HDR · 4.2 GB".
String describeStream(StreamItem s) {
  final i = StreamInfo.parse(s);
  return [
    if (i.height != null) i.height == 2160 ? '4K' : '${i.height}p',
    if (i.av1) 'AV1' else if (i.hevc) 'HEVC',
    if (i.dolbyVision && i.hdr) 'DV + HDR' else if (i.dolbyVision) 'Dolby Vision' else if (i.hdr) 'HDR',
    if (i.sizeGb != null) '${i.sizeGb!.toStringAsFixed(1)} GB',
  ].join(' · ');
}
