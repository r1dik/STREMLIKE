/// One of your own lists: titles you picked, or a category that can fill
/// itself. Kept on the server, per profile.
class UserList {
  final int id;
  final String name;

  /// The category it was made from ("heist shows"), or empty.
  final String query;

  /// Takes in new matches by itself, once a day.
  final bool auto;

  /// Shown as a row on Home.
  final bool pinned;
  final int count;
  final List<String> posters;

  /// Changes whenever titles are added or taken off.
  final String version;

  /// Whether the title you asked about is on it.
  final bool has;

  UserList.fromJson(Map<String, dynamic> m)
      : id = (m['id'] as num).toInt(),
        name = '${m['name'] ?? ''}',
        query = '${m['query'] ?? ''}',
        auto = m['auto'] == true,
        pinned = m['pinned'] == true,
        count = (m['count'] as num?)?.toInt() ?? 0,
        posters = [for (final p in (m['posters'] as List? ?? const [])) '$p'],
        version = '${m['updated_at'] ?? ''}',
        has = m['has'] == true;

  /// Its row on Home (in your saved row order).
  String get homeKey => 'list:$id';
}

/// "time travel anime" -> "Time travel anime", as the list's first name.
String listNameFor(String category) {
  final t = category.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (t.isEmpty) return '';
  final name = t[0].toUpperCase() + t.substring(1);
  return name.length > 80 ? name.substring(0, 80).trim() : name;
}

/// Takes one from each group in turn, so a mixed list isn't all movies first.
List<T> takeTurns<T>(List<List<T>> groups) {
  final out = <T>[];
  final longest = groups.fold<int>(0, (n, g) => g.length > n ? g.length : n);
  for (var i = 0; i < longest; i++) {
    for (final g in groups) {
      if (i < g.length) out.add(g[i]);
    }
  }
  return out;
}

/// Where a newly pinned list goes: under what you're in the middle of
/// (Continue Watching, New Episodes, Next Up), above the catalogs.
List<String> orderWithPinned(List<String> rows, String key) {
  final order = rows.where((k) => k != key).toList();
  var at = 0;
  for (final (i, k) in order.indexed) {
    if (const {'continue', 'new', 'nextup'}.contains(k) || k.startsWith('list:')) at = i + 1;
  }
  return order..insert(at, key);
}
