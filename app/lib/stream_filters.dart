import 'languages.dart';
import 'models.dart';
import 'stream_picker.dart';

/// Filter chips above a title's stream list ("4K 3", "Remux 2", ...).
///
/// Chips in the same group widen the list (4K or 1080p), chips in different
/// groups narrow it (4K and Atmos). Each chip's count is how many streams
/// you'd see if you tapped it, keeping the other groups' picks.
enum FilterGroup { resolution, source, hdr, audio, language, subs, cache }

class StreamFilter {
  /// Stable id, saved per show ("4k", "remux", "lang:eng", ...).
  final String id;
  final String label;
  final FilterGroup group;
  final bool Function(StreamFacts f) test;
  const StreamFilter(this.id, this.label, this.group, this.test);
}

/// What the chips look at, read once per stream.
class StreamFacts {
  final StreamInfo info;
  final StreamLanguages langs;
  StreamFacts(this.info, this.langs);
  factory StreamFacts.of(StreamItem s) => StreamFacts(StreamInfo.parse(s), StreamLanguages.parse(s));

  /// One source per stream, so "BluRay REMUX" counts as Remux only.
  String? get source => info.remux
      ? 'remux'
      : info.bluray
          ? 'bluray'
          : info.webRip
              ? 'webrip'
              : info.webDl
                  ? 'webdl'
                  : null;
}

String _langName(String code) => languageByCode(code)?.name.split(' (').first ?? code.toUpperCase();

/// Every chip that could show, in display order. [audioLang] and [subLang]
/// are the show's language picks ('' = English for the chip).
List<StreamFilter> allStreamFilters({String audioLang = '', String subLang = ''}) {
  final audio = audioLang.isEmpty ? 'eng' : audioLang;
  final subs = subLang.isEmpty || subLang == 'off' ? audio : subLang;
  return [
    StreamFilter('4k', '4K', FilterGroup.resolution, (f) => (f.info.height ?? 0) >= 2160),
    StreamFilter('1440p', '1440p', FilterGroup.resolution, (f) => f.info.height == 1440),
    StreamFilter('1080p', '1080p', FilterGroup.resolution, (f) => f.info.height == 1080),
    StreamFilter('720p', '720p', FilterGroup.resolution, (f) => f.info.height == 720),
    StreamFilter('sd', 'SD', FilterGroup.resolution, (f) => f.info.height != null && f.info.height! < 720),
    StreamFilter('remux', 'Remux', FilterGroup.source, (f) => f.source == 'remux'),
    StreamFilter('bluray', 'BluRay', FilterGroup.source, (f) => f.source == 'bluray'),
    StreamFilter('webdl', 'WEB-DL', FilterGroup.source, (f) => f.source == 'webdl'),
    StreamFilter('webrip', 'WEBRip', FilterGroup.source, (f) => f.source == 'webrip'),
    StreamFilter('dv', 'Dolby Vision', FilterGroup.hdr, (f) => f.info.dolbyVision),
    StreamFilter('hdr', 'HDR', FilterGroup.hdr, (f) => f.info.hdr),
    StreamFilter('atmos', 'Atmos', FilterGroup.audio, (f) => f.info.atmos),
    StreamFilter('lang:$audio', '${_langName(audio)} audio', FilterGroup.language,
        (f) => f.langs.audioScore(audio) == 2),
    StreamFilter('subs:$subs', '${_langName(subs)} subs', FilterGroup.subs,
        (f) => f.langs.subScore(subs) == 2),
    StreamFilter('instant', 'Instant', FilterGroup.cache, (f) => !f.info.uncached),
  ];
}

class FilterChipData {
  final StreamFilter filter;
  final int count;
  final bool selected;
  FilterChipData(this.filter, this.count, this.selected);
}

/// The chip row and the filtered list for one set of streams.
class StreamFilterState {
  final List<StreamItem> streams;
  final List<StreamFilter> filters;
  final Map<StreamItem, StreamFacts> _facts;

  StreamFilterState(this.streams, this.filters)
      : _facts = {for (final s in streams) s: StreamFacts.of(s)};

  bool _passes(StreamItem s, Set<String> selected, {FilterGroup? except}) {
    final f = _facts[s]!;
    final byGroup = <FilterGroup, List<StreamFilter>>{};
    for (final c in filters) {
      if (selected.contains(c.id) && c.group != except) (byGroup[c.group] ??= []).add(c);
    }
    return byGroup.values.every((group) => group.any((c) => c.test(f)));
  }

  /// Streams that match [selected] (all of them when nothing is picked).
  List<StreamItem> apply(Set<String> selected) =>
      streams.where((s) => _passes(s, selected)).toList();

  bool matches(StreamItem s, Set<String> selected) =>
      _facts.containsKey(s) ? _passes(s, selected) : true;

  /// Chips worth showing: ones that split the list (some streams but not
  /// all), plus any you've picked. Counts follow the other groups' picks.
  List<FilterChipData> chips(Set<String> selected) {
    final out = <FilterChipData>[];
    for (final c in filters) {
      final all = streams.where((s) => c.test(_facts[s]!)).length;
      final on = selected.contains(c.id);
      if (!on && (all == 0 || all == streams.length)) continue;
      final count = streams.where((s) => c.test(_facts[s]!) && _passes(s, selected, except: c.group)).length;
      out.add(FilterChipData(c, count, on));
    }
    return out;
  }

  /// Saved picks that still mean something for this list. Picks that would
  /// leave nothing to choose from are dropped, so a new episode never opens
  /// to an empty list.
  Set<String> usable(Iterable<String> saved) {
    final ids = filters.map((c) => c.id).toSet();
    final picks = saved.where(ids.contains).where((id) {
      final c = filters.firstWhere((c) => c.id == id);
      return streams.any((s) => c.test(_facts[s]!));
    }).toSet();
    return apply(picks).isEmpty ? <String>{} : picks;
  }
}
