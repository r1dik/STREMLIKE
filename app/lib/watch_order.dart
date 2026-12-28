import 'models.dart';

/// One title in an anime's watch order: a season, movie, OVA...
class OrderEntry {
  final int key;
  final String name;

  /// main, side, recap, short, spinoff, version or origin.
  final String role;

  /// "Season", "Movie", "OVA"...
  final String format;
  final String type;

  /// "2012-12-31", "2012-12", "2012", or null when it isn't known.
  final String? date;

  /// out, airing or upcoming.
  final String status;
  final int? episodes;
  final int? minutes;
  final String? poster;
  final List<String> genres;
  final List<String> notes;

  /// Why its place in story order isn't certain, if it isn't.
  final String? storyNote;

  /// A series of its own, with a watch order of its own.
  final bool ownOrder;

  /// Its ids to look up in your addons, best first.
  final List<String> ids;

  /// The show's IMDb page is only about this.
  final bool whole;

  /// Otherwise its first and last episode there, as (season, episode), when
  /// that's known for sure.
  final (int, int)? first, last;

  /// Episodes watched, out of [total] (if it's known).
  final int seen;
  final int? total;
  final bool done;

  /// False when you've watched some of the show, but it can't be told
  /// whether it was this.
  final bool known;

  OrderEntry.fromJson(Map<String, dynamic> m)
      : key = (m['key'] as num).toInt(),
        name = '${m['name'] ?? ''}',
        role = '${m['role'] ?? 'main'}',
        format = '${m['format'] ?? ''}',
        type = '${m['type'] ?? 'series'}',
        date = m['date'] as String?,
        status = '${m['status'] ?? 'out'}',
        episodes = (m['episodes'] as num?)?.toInt(),
        minutes = (m['minutes'] as num?)?.toInt(),
        poster = m['poster'] as String?,
        genres = _strings(m['genres']),
        notes = _strings(m['notes']),
        storyNote = m['story_note'] as String?,
        ownOrder = m['own_order'] == true,
        ids = _strings(m['ids']),
        whole = m['whole'] == true,
        first = _spot(m['first']),
        last = _spot(m['last']),
        seen = ((m['watched'] as Map?)?['seen'] as num?)?.toInt() ?? 0,
        total = ((m['watched'] as Map?)?['total'] as num?)?.toInt(),
        done = (m['watched'] as Map?)?['done'] == true,
        known = (m['watched'] as Map?)?['known'] != false;

  static List<String> _strings(dynamic l) => [for (final e in (l is List ? l : const [])) '$e'];
  static (int, int)? _spot(dynamic l) =>
      l is List && l.length == 2 ? ((l[0] as num).toInt(), (l[1] as num).toInt()) : null;

  bool get isMovie => type == 'movie';
  bool get isOut => status != 'upcoming';

  /// "Movie  ·  2020  ·  1 h 57 min", "Season  ·  2012  ·  12 episodes".
  String get facts => [
        format,
        if (date != null) date!.split('-').first,
        if (status == 'upcoming') 'Not out yet',
        if (status == 'airing') 'Airing now',
        if ((episodes ?? 1) > 1) '$episodes episodes' else if (minutes != null && isOut) _length(minutes!),
      ].join('  ·  ');

  static String _length(int m) => m < 60 ? '$m min' : m % 60 == 0 ? '${m ~/ 60} h' : '${m ~/ 60} h ${m % 60} min';

  /// Where you are with it, or null when there's nothing to say.
  String? get progress {
    if (done) return 'Watched';
    if (!known) return "Can't tell what you've watched of this one";
    if (seen == 0) return null;
    return total == null ? '$seen watched' : '$seen of $total watched';
  }

  /// Whether an episode on [metaId]'s page belongs to this entry. An IMDb
  /// page is the whole show; every other id is just this one.
  bool covers(String metaId, Episode v) {
    final at = (v.season ?? 1, v.episode ?? 0);
    if (at.$1 <= 0) return false;
    if (!metaId.startsWith('tt') || whole) return true;
    if (first == null) return false;
    int cmp((int, int) a, (int, int) b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2);
    return cmp(at, first!) >= 0 && (last == null || cmp(at, last!) <= 0);
  }

  /// The episode Play starts: one you're partway through, else the first
  /// you haven't watched, else the first. Null when none is out.
  Episode? nextEpisode(MetaDetail meta, Set<String> watched, Iterable<Map<String, dynamic>> progress) {
    final mine = [for (final v in meta.videos) if (covers(meta.id, v) && v.isReleased) v];
    final started = {for (final p in progress) '${p['video_id']}': '${p['updated_at'] ?? ''}'};
    final open = [for (final v in mine) if (started.containsKey(v.id) && !watched.contains(v.id)) v]
      ..sort((a, b) => started[b.id]!.compareTo(started[a.id]!));
    return open.firstOrNull ?? mine.where((v) => !watched.contains(v.id)).firstOrNull ?? mine.firstOrNull;
  }
}

/// An anime's whole series in order, as the server works it out from
/// AniList's links.
class WatchOrder {
  final String name;

  /// The title it was opened from.
  final int start;
  final List<OrderEntry> release;

  /// Only when it differs from the release order.
  final List<OrderEntry>? story;

  /// The links leave some of the story order open.
  final bool unsettled;

  /// The series is too big to show all of.
  final bool cut;

  /// recaps, shorts, spinoffs, versions, origins.
  final Map<String, List<OrderEntry>> sections;

  WatchOrder._(this.name, this.start, this.release, this.story, this.unsettled, this.cut, this.sections);

  factory WatchOrder.fromJson(Map<String, dynamic> m, {bool Function(OrderEntry)? show}) {
    final all = <int, OrderEntry>{};
    for (final e in (m['entries'] as List? ?? const [])) {
      final entry = OrderEntry.fromJson(Map<String, dynamic>.from(e as Map));
      if (show == null || show(entry)) all[entry.key] = entry;
    }
    List<OrderEntry> pick(dynamic keys) => [
          for (final k in (keys as List? ?? const []))
            if (all[(k as num).toInt()] case final e?) e
        ];
    return WatchOrder._(
      '${m['name'] ?? ''}',
      (m['start'] as num?)?.toInt() ?? 0,
      pick(m['release']),
      m['story'] == null ? null : pick(m['story']),
      m['unsettled'] == true,
      m['cut'] == true,
      {
        for (final e in (m['sections'] as Map? ?? const {}).entries)
          if (pick(e.value) case final l when l.isNotEmpty) '${e.key}': l,
      },
    );
  }

  static const sectionTitles = {
    'recaps': 'Recaps, fine to skip',
    'shorts': 'Shorts and extras',
    'spinoffs': 'Spin-offs',
    'versions': 'Other versions',
    'origins': 'Where it comes from',
  };

  /// The first one that's out and that you haven't finished.
  static OrderEntry? nextIn(List<OrderEntry> order) => order.where((e) => e.isOut && !e.done && e.known).firstOrNull;

  /// What the order shown means, in a line.
  String about({required bool byStory}) {
    if (byStory) {
      return 'The order things happen in. Titles made later can give away surprises from the ones made before them.'
          '${unsettled ? " Where AniList doesn't say what comes first, the title says so." : ''}';
    }
    if (story != null) return 'The order they came out. Best for a first watch.';
    return unsettled
        ? "The order they came out. AniList doesn't say how all of them fit into the story."
        : 'The order they came out, which is also the order of the story.';
  }
}
