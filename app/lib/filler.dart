import 'models.dart';
import 'settings.dart';

/// Filler episodes for an anime, from Anime Filler List through your server.
/// Episode numbers there count from the start of the whole show.
class FillerInfo {
  final String show;
  final Set<int> filler;
  final Set<int> mixed;
  const FillerInfo(this.show, this.filler, this.mixed);

  /// The episode's number counted from the start of the show (seasons in a
  /// row, specials left out).
  static int? absoluteNumber(MetaDetail meta, Episode e) {
    if ((e.season ?? 1) <= 0) return null;
    final regular = meta.videos.where((v) => (v.season ?? 1) > 0).toList()
      ..sort((a, b) {
        final s = (a.season ?? 1).compareTo(b.season ?? 1);
        return s != 0 ? s : (a.episode ?? 0).compareTo(b.episode ?? 0);
      });
    final i = regular.indexWhere((v) => v.id == e.id);
    return i < 0 ? null : i + 1;
  }

  /// 'filler', 'mixed' or null.
  String? kindOf(MetaDetail meta, Episode e) {
    final n = absoluteNumber(meta, e);
    if (n == null) return null;
    if (filler.contains(n)) return 'filler';
    if (mixed.contains(n)) return 'mixed';
    return null;
  }

  bool isFiller(MetaDetail meta, Episode e) => kindOf(meta, e) == 'filler';
}

class Fillers {
  static final Map<String, Future<FillerInfo?>> _cache = {};

  /// Worth asking about: anime, or a show tagged animation.
  static bool _looksAnime(MetaDetail m) =>
      m.type != 'movie' &&
      (m.id.startsWith('kitsu:') ||
          m.id.startsWith('mal:') ||
          m.id.startsWith('anilist:') ||
          m.genres.any((g) => const {'anime', 'animation'}.contains(g.toLowerCase())));

  /// Filler info for this show, or null (not anime, not listed, no server).
  static Future<FillerInfo?> of(AppState app, MetaDetail? meta) {
    final t = app.tracker;
    if (meta == null || t == null || !app.trackerFeatures.contains('filler') || !_looksAnime(meta)) {
      return Future.value(null);
    }
    return _cache.putIfAbsent(meta.id, () async {
      try {
        final r = await t.filler([meta.name]);
        if (r['show'] == null) return null;
        Set<int> nums(String k) => {for (final n in (r[k] as List? ?? const [])) (n as num).toInt()};
        final info = FillerInfo('${r['show']}', nums('filler'), nums('mixed'));
        return info.filler.isEmpty && info.mixed.isEmpty ? null : info;
      } catch (_) {
        _cache.remove(meta.id); // try again next time
        return null;
      }
    });
  }

  /// The next episode after [season]/[episode], skipping filler when that's on.
  static Future<Episode?> nextAfter(AppState app, MetaDetail meta, int season, int episode) async {
    var next = meta.nextAfter(season, episode);
    if (next == null || !app.skipFiller) return next;
    final info = await of(app, meta);
    if (info == null) return next;
    while (next != null && info.isFiller(meta, next)) {
      next = meta.nextAfter(next.season ?? season, next.episode ?? 0);
    }
    return next;
  }
}
