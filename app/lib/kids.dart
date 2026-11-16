/// What a kids profile may see. Addons rarely give age ratings, so this goes
/// by genre: a title has to be marked Animation, Family, Kids or Children,
/// and not Horror, Thriller, Crime, War or adult. When an addon does give an
/// age rating (G, PG, TV-Y7...), that decides instead.
class KidsFilter {
  static const _kidsGenres = {'animation', 'family', 'kids', 'children', 'kids & family', 'anime'};
  static const _blocked = {
    'horror', 'thriller', 'crime', 'war', 'mystery', 'adult', 'erotic', 'ecchi', 'hentai', 'gore',
    'psychological', 'seinen', 'josei', 'mature', 'reality', 'talk', 'news', 'documentary',
  };
  static const _young = {'g', 'tv-y', 'tv-g', 'u', 'all', '0', 'e'};
  static const _older = {..._young, 'pg', 'tv-pg', 'tv-y7', 'tv-y7-fv', '6', '7', 'pg-8'};

  /// Age rating from the fields addons sometimes include.
  static String? certificationOf(Map<String, dynamic> m) {
    for (final k in ['certification', 'contentRating', 'mpaa', 'ageRating', 'rated']) {
      final v = m[k];
      if (v is String && v.trim().isNotEmpty) return v.trim();
    }
    return null;
  }

  static bool allows(List<String> genres, String? certification, {String level = 'young'}) {
    final cert = certification?.toLowerCase().replaceAll(' ', '');
    if (cert != null && cert.isNotEmpty) {
      return (level == 'older' ? _older : _young).contains(cert);
    }
    final g = genres.map((e) => e.toLowerCase().trim()).toSet();
    if (g.isEmpty) return false; // unknown: keep it out
    if (g.any(_blocked.contains)) return false;
    if (!g.any(_kidsGenres.contains)) return false;
    // Anime is only OK when it's also marked for families/kids for young kids.
    if (level != 'older' && g.contains('anime') && !g.any({'family', 'kids', 'children'}.contains)) {
      return false;
    }
    return true;
  }
}
