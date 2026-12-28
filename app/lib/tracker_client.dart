import 'dart:convert';

import 'package:http/http.dart' as http;

/// Client for the self-hosted media tracker (see /tracker in this repo).
class TrackerClient {
  final String baseUrl;
  final String token;
  static final http.Client _http = http.Client();
  static const _timeout = Duration(seconds: 10);

  /// Which profile's history/library/settings to use (1 = main).
  final int profileId;

  /// Unlock key for a profile with a PIN.
  final String? profileKey;

  TrackerClient(this.baseUrl, this.token, {this.profileId = 1, this.profileKey});

  Map<String, String> get _headers => {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
        if (profileId != 1) 'X-Profile': '$profileId',
        if (profileKey != null && profileKey!.isNotEmpty) 'X-Profile-Key': profileKey!,
      };

  Uri _u(String path, [Map<String, String>? q]) =>
      Uri.parse('$baseUrl$path').replace(queryParameters: q);

  dynamic _decode(http.Response r) {
    if (r.statusCode == 404) return null;
    if (r.statusCode >= 400) {
      throw Exception(_detail(r));
    }
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  // Several pages (and rows on Home) ask for the same lists at nearly the
  // same moment: share one answer for a few seconds instead of asking the
  // server again. Anything that changes data clears it.
  static const _sharedPaths = ['/continue-watching', '/library', '/next-up', '/history', '/watched', '/progress'];
  static final _recent = <String, (DateTime, Future<dynamic>)>{};
  static const _shareFor = Duration(seconds: 15);

  Future<dynamic> _fetch(String path, [Map<String, String>? q]) async =>
      _decode(await _http.get(_u(path, q), headers: _headers).timeout(_timeout));

  Future<dynamic> _get(String path, [Map<String, String>? q]) {
    if (!_sharedPaths.any((p) => path == p || path.startsWith('$p/'))) return _fetch(path, q);
    final key = '$profileId|${_u(path, q)}';
    final hit = _recent[key];
    final now = DateTime.now();
    if (hit != null && now.difference(hit.$1) < _shareFor) return hit.$2;
    if (_recent.length > 300) _recent.clear();
    final f = _fetch(path, q);
    _recent[key] = (now, f);
    f.then((_) {}, onError: (_) {
      _recent.remove(key);
    });
    return f;
  }

  /// Something changed on the server: shared answers are out of date.
  static void forgetRecent() => _recent.clear();

  /// A change: shared answers are out of date from before it's sent until
  /// it's saved (a page may ask in between).
  Future<dynamic> _change(Future<dynamic> Function() send) async {
    forgetRecent();
    try {
      return await send();
    } finally {
      forgetRecent();
    }
  }

  Future<dynamic> _put(String path, Object body) =>
      _change(() async => _decode(await _http.put(_u(path), headers: _headers, body: jsonEncode(body)).timeout(_timeout)));

  Future<dynamic> _post(String path, Object body) =>
      _change(() async => _decode(await _http.post(_u(path), headers: _headers, body: jsonEncode(body)).timeout(_timeout)));

  Future<dynamic> _patch(String path, Object body) =>
      _change(() async => _decode(await _http.patch(_u(path), headers: _headers, body: jsonEncode(body)).timeout(_timeout)));

  Future<dynamic> _delete(String path) =>
      _change(() async => _decode(await _http.delete(_u(path), headers: _headers).timeout(_timeout)));

  /// Throws with a readable message if the URL or token is wrong.
  Future<void> test() async {
    await _get('/continue-watching', {'limit': '1'});
  }

  Future<List<Map<String, dynamic>>> continueWatching() async =>
      List<Map<String, dynamic>>.from(await _get('/continue-watching') as List? ?? []);

  Future<List<Map<String, dynamic>>> history({int limit = 500}) async =>
      List<Map<String, dynamic>>.from(await _get('/history', {'limit': '$limit'}) as List? ?? []);

  /// Every title watched, with the last time (older servers: the last 500
  /// things watched).
  Future<List<Map<String, dynamic>>> lastWatchedTitles() async =>
      List<Map<String, dynamic>>.from(await _get('/history', {'limit': '500', 'latest': 'true'}) as List? ?? []);

  Future<List<Map<String, dynamic>>> continueWatchingAll() async =>
      List<Map<String, dynamic>>.from(await _get('/continue-watching', {'limit': '100'}) as List? ?? []);

  Future<List<Map<String, dynamic>>> nextUp({int limit = 20}) async =>
      List<Map<String, dynamic>>.from(await _get('/next-up', {'limit': '$limit'}) as List? ?? []);

  Future<Map<String, dynamic>?> progress(String videoId) async =>
      await _get('/progress/${Uri.encodeComponent(videoId)}') as Map<String, dynamic>?;

  /// Progress for every started-but-unfinished video of a title.
  /// Older trackers lack this endpoint, so fall back to Continue Watching
  /// (which only knows the most recent one).
  Future<List<Map<String, dynamic>>> progressFor(String metaId) async {
    try {
      final r = await _get('/progress', {'meta_id': metaId});
      if (r is List) return List<Map<String, dynamic>>.from(r);
    } catch (_) {}
    return (await continueWatching()).where((p) => p['meta_id'] == metaId).toList();
  }

  /// Returns "saved" or "watched".
  Future<String?> saveProgress({
    required String videoId,
    required String type,
    required String metaId,
    int? season,
    int? episode,
    required double position,
    required double duration,
    String? title,
    String? poster,
  }) async {
    final r = await _put('/progress', {
      'video_id': videoId,
      'type': type,
      'meta_id': metaId,
      'season': season,
      'episode': episode,
      'position': position,
      'duration': duration,
      'title': title,
      'poster': poster,
    });
    return (r as Map?)?['status'] as String?;
  }

  Future<void> clearProgress(String videoId) =>
      _delete('/progress/${Uri.encodeComponent(videoId)}');

  Future<Set<String>> watched(String metaId) async {
    final r = await _get('/watched/${Uri.encodeComponent(metaId)}') as Map?;
    return Set<String>.from(r?['watched'] as List? ?? []);
  }

  Future<void> markWatched({
    required String videoId,
    required String type,
    required String metaId,
    int? season,
    int? episode,
    String? title,
    String? poster,
  }) =>
      _post('/history', {
        'video_id': videoId,
        'type': type,
        'meta_id': metaId,
        'season': season,
        'episode': episode,
        'title': title,
        'poster': poster,
      });

  Future<void> markUnwatched(String videoId) =>
      _delete('/watched/${Uri.encodeComponent(videoId)}');

  /// {data, updated_at} or null when nothing is saved yet.
  Future<Map<String, dynamic>?> getSettings(String name) async =>
      await _get('/settings/$name') as Map<String, dynamic>?;

  /// Returns the server's timestamp for the save, any settings this
  /// profile has to take from the main profile (its shared addon list), and
  /// [current]: the merged settings when another device had saved newer ones
  /// than [base] (the server applied only the changes in [was]).
  Future<({String? at, Map<String, dynamic> shared, Map<String, dynamic>? current})> putSettings(
      String name, Map<String, dynamic> data,
      {String? base, Map<String, dynamic>? was}) async {
    final r = await _put('/settings/$name', {
      'data': data,
      if (base != null) 'base': base,
      if (was != null) 'was': was,
    });
    if (r == null) throw Exception('404'); // tracker too old for settings sync
    final m = r as Map;
    final shared = m['shared'];
    final current = m['current'];
    return (
      at: m['updated_at']?.toString(),
      shared: shared is Map ? Map<String, dynamic>.from(shared) : const <String, dynamic>{},
      current: current is Map ? Map<String, dynamic>.from(current) : null,
    );
  }

  /// What this tracker can do, e.g. ['profiles', 'brain'].
  Future<List<String>> features() async {
    final r = await _get('/health');
    return r is Map && r['features'] is List ? [for (final f in r['features'] as List) '$f'] : const [];
  }

  /// Streams found and ranked by the server with this profile's settings.
  Future<Map<String, dynamic>> brainStreams(String type, String videoId,
      {String? metaId, required int maxHeight, String? preferBinge, String? preferGroup, int? preferHeight,
      bool trueHdOk = false}) async {
    final r = await _http
        .get(
            _u('/brain/streams', {
              'type': type,
              'id': videoId,
              if (metaId != null) 'meta_id': metaId,
              'max_height': '$maxHeight',
              if (preferBinge != null) 'prefer_binge': preferBinge,
              if (preferGroup != null) 'prefer_group': preferGroup,
              if (preferHeight != null) 'prefer_height': '$preferHeight',
              if (trueHdOk) 'truehd': 'true',
            }),
            headers: _headers)
        // Addons can take up to 25s each; they're asked in parallel.
        .timeout(const Duration(seconds: 40));
    final j = _decode(r);
    if (j is! Map) throw Exception('Server has no stream finder');
    return Map<String, dynamic>.from(j);
  }

  /// Unwatched episodes of followed shows from the last [days] days, worked
  /// out on the server in one go (newest first).
  Future<List<Map<String, dynamic>>> newEpisodes({int days = 14}) async {
    final r = await _http
        .get(_u('/alerts/new-episodes', {'days': '$days'}), headers: _headers)
        .timeout(const Duration(seconds: 60));
    if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
    final j = jsonDecode(utf8.decode(r.bodyBytes));
    return [for (final e in (j is List ? j : const [])) Map<String, dynamic>.from(e as Map)];
  }

  /// Episodes of followed shows released between [start] and [end].
  Future<List<Map<String, dynamic>>> episodesAiring(DateTime start, DateTime end) async {
    final r = await _http
        .get(_u('/episodes/airing', {'start': start.toUtc().toIso8601String(), 'end': end.toUtc().toIso8601String()}),
            headers: _headers)
        .timeout(const Duration(seconds: 60));
    if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
    final j = jsonDecode(utf8.decode(r.bodyBytes));
    return [for (final e in (j is List ? j : const [])) Map<String, dynamic>.from(e as Map)];
  }

  /// An addon URL fetched (and cached) by the server.
  Future<Map<String, dynamic>?> addonViaServer(String url) async {
    final r = await _http
        .get(_u('/brain/addon', {'url': url}), headers: _headers)
        .timeout(const Duration(seconds: 30));
    if (r.statusCode == 404 && !r.body.contains('detail')) return null; // older server
    if (r.statusCode != 200) throw Exception(_detail(r));
    final j = jsonDecode(utf8.decode(r.bodyBytes));
    return j is Map<String, dynamic> ? j : null;
  }

  /// The newest server backup, or null if this tracker doesn't make them.
  Future<Map<String, dynamic>?> backupStatus() async {
    final r = await _get('/backups/status');
    return r is Map ? Map<String, dynamic>.from(r) : null;
  }

  /// Completed (kept, out of the main list) or back to watching.
  Future<void> setLibraryStatus(String metaId, String status) =>
      _patch('/library/${Uri.encodeComponent(metaId)}', {'status': status});

  /// Ask the server to look for new seasons of completed shows now.
  Future<List<Map<String, dynamic>>> recheckLibrary() async {
    final r = await _post('/library/recheck', const {});
    final list = r is Map ? r['changes'] : null;
    return [for (final c in (list as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
  }

  /// This device's time zone for the server: "since:minutes,..." with one
  /// entry per clock change (unix seconds, minutes from UTC), so an evening
  /// counts for the day it was here.
  static String timeZone({DateTime? from, DateTime? to, int Function(DateTime)? offset}) {
    final minutes = offset ?? (d) => d.toLocal().timeZoneOffset.inMinutes;
    var at = from ?? DateTime.utc(2024);
    final end = to ?? DateTime.now().toUtc();
    var now = minutes(at);
    final out = ['0:$now'];
    while (at.isBefore(end)) {
      final next = at.add(const Duration(days: 7));
      final then = minutes(next);
      if (then != now) {
        // The hour it changed.
        var h = at;
        while (minutes(h) == now) {
          h = h.add(const Duration(hours: 1));
        }
        out.add('${h.millisecondsSinceEpoch ~/ 1000}:$then');
        now = then;
      }
      at = next;
    }
    return out.join(',');
  }

  /// Watching stats (all time, or one year).
  Future<Map<String, dynamic>> stats({int? year}) async {
    final r = await _get('/stats', {if (year != null) 'year': '$year', 'tz': timeZone()});
    if (r is! Map) throw Exception('Your tracker doesn\'t have stats yet - it updates itself soon');
    return Map<String, dynamic>.from(r);
  }

  /// Network details for waking the server (Wake-on-LAN).
  Future<Map<String, dynamic>?> serverInfo() async {
    final r = await _get('/server-info');
    return r is Map ? Map<String, dynamic>.from(r) : null;
  }

  // ---------------- Play on TV ----------------

  /// Check in; returns commands waiting for this device, and when the
  /// shared addon list last changed (null on older trackers).
  Future<({List<Map<String, dynamic>> commands, String? addonsAt})> remoteHello({
    required String deviceId,
    required String name,
    required String kind,
    required bool receives,
    Map<String, dynamic>? state,
  }) async {
    final r = await _post('/remote/hello', {
      'device_id': deviceId,
      'name': name,
      'kind': kind,
      'receives': receives,
      if (state != null) 'state': state,
    });
    final list = r is Map ? r['commands'] : null;
    return (
      commands: [for (final c in (list as List? ?? const [])) Map<String, dynamic>.from(c as Map)],
      addonsAt: r is Map ? r['addons_at']?.toString() : null,
    );
  }

  Future<List<Map<String, dynamic>>> remoteDevices({String? exclude}) async {
    final r = await _get('/remote/devices', {if (exclude != null) 'exclude': exclude});
    return [for (final d in (r as List? ?? const [])) Map<String, dynamic>.from(d as Map)];
  }

  Future<void> remoteCommand(String deviceId, Map<String, dynamic> cmd) async {
    final r = await _post('/remote/devices/${Uri.encodeComponent(deviceId)}/command', cmd);
    if (r == null) throw Exception('That device isn\'t online any more');
  }

  // ---------------- profiles ----------------

  Future<Map<String, dynamic>> me() async {
    final r = await _get('/me');
    if (r == null) throw Exception('That profile was removed');
    return Map<String, dynamic>.from(r as Map);
  }

  Future<List<Map<String, dynamic>>> profiles() async =>
      List<Map<String, dynamic>>.from(await _get('/users') as List? ?? []);

  Future<Map<String, dynamic>> createProfile(String name) async =>
      Map<String, dynamic>.from(await _post('/users', {'name': name}) as Map);

  Future<void> renameProfile(int id, String name) => _patch('/users/$id', {'name': name});

  /// Kids profile on/off and level. Turning it off may need the main
  /// profile's PIN.
  Future<void> setKids(int id, {required bool kids, String? level, String? mainPin}) => _patch('/users/$id', {
        'kids': kids,
        if (level != null) 'kids_level': level,
        if (mainPin != null) 'main_pin': mainPin,
      });

  /// Set (pin) or remove (pin null) a profile's PIN. Returns the new key.
  Future<String?> setPin(int id, String? pin, {String? currentPin}) async {
    final r = await _http
        .put(_u('/users/$id/pin'),
            headers: _headers, body: jsonEncode({'pin': pin, if (currentPin != null) 'current_pin': currentPin}))
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) throw Exception(_detail(r));
    return (jsonDecode(r.body) as Map)['key'] as String?;
  }

  /// Check a profile's PIN; returns the key to keep on this device.
  Future<String> unlock(int id, String pin) async {
    final r = await _http
        .post(_u('/users/$id/unlock'), headers: _headers, body: jsonEncode({'pin': pin}))
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) throw Exception(_detail(r));
    return '${(jsonDecode(r.body) as Map)['key'] ?? ''}';
  }

  static String _detail(http.Response r) {
    try {
      return '${(jsonDecode(r.body) as Map)['detail']}';
    } catch (_) {
      return 'Server returned ${r.statusCode}';
    }
  }

  Future<void> deleteProfile(int id) => _delete('/users/$id');

  /// A new one-time invite code for a profile ({code, expires_at, profile}).
  Future<Map<String, dynamic>> inviteProfile(int id) async =>
      Map<String, dynamic>.from(await _post('/users/$id/invite', {}) as Map);

  /// A friend's profile (out of "Who's watching?") or one of the home's.
  Future<void> setFriend(int id, bool friend) => _patch('/users/$id', {'friend': friend});

  /// Lets a friend's profile see uncached streams (main profile only).
  Future<void> setFriendUncached(int id, bool on) => _patch('/users/$id', {'uncached': on});

  /// Saves the public (Tailscale Funnel) address friends use; "" clears it.
  Future<String> setPublicUrl(String url) async {
    final r = await _put('/server/public-url', {'url': url});
    return r is Map ? '${r['public_url'] ?? ''}' : '';
  }

  /// Signs out a friend's devices; their profile stays.
  Future<void> removeFriendAccess(int id) => _delete('/users/$id/access');

  /// Trades an invite code for a friend key ({token, profile}). No login.
  static Future<Map<String, dynamic>> join(String baseUrl, String code) async {
    final r = await _http
        .post(Uri.parse('$baseUrl/join'),
            headers: {'Content-Type': 'application/json'}, body: jsonEncode({'code': code}))
        .timeout(const Duration(seconds: 15));
    if (r.statusCode == 404 && !r.body.contains('detail')) {
      throw Exception('That server doesn\'t take invites yet. Ask your friend to update it');
    }
    if (r.statusCode != 200) throw Exception(_detail(r));
    return Map<String, dynamic>.from(jsonDecode(r.body) as Map);
  }

  Future<List<Map<String, dynamic>>> library() async =>
      List<Map<String, dynamic>>.from(await _get('/library') as List? ?? []);

  Future<void> addToLibrary(String metaId, String type, String? title, String? poster) =>
      _put('/library/${Uri.encodeComponent(metaId)}',
          {'type': type, 'title': title, 'poster': poster});

  Future<void> removeFromLibrary(String metaId) =>
      _delete('/library/${Uri.encodeComponent(metaId)}');

  Future<Map<String, dynamic>> skips(String metaId, int? season, {int? episode}) async =>
      Map<String, dynamic>.from(await _get('/skips/${Uri.encodeComponent(metaId)}', {
            if (season != null) 'season': '$season',
            if (season != null && episode != null) 'episode': '$episode',
          }) as Map? ??
          {});

  /// With [episode] the time is for that one episode only.
  Future<void> saveSkip(String metaId,
          {required String kind, int? season, int? episode, required double start, double? end}) =>
      _put('/skips/${Uri.encodeComponent(metaId)}', {
        'kind': kind,
        'season': season,
        if (season != null && episode != null) 'episode': episode,
        'start': start,
        'end': end,
      });

  /// IMDb / Rotten Tomatoes scores: {metaId: {"imdb": "7.8", "rt": 91}}.
  /// Also returns the ids the server is still looking up (ask again soon),
  /// and why lookups are paused, if they are (e.g. daily limits used up).
  Future<(Map<String, dynamic>, List<String>, String?)> ratings(List<String> ids) async {
    final j = await _get('/ratings', {'ids': ids.join(',')});
    final m = j is Map ? j : const {};
    return (
      Map<String, dynamic>.from(m['ratings'] as Map? ?? {}),
      [for (final x in (m['pending'] as List? ?? const [])) '$x'],
      m['problem'] as String?,
    );
  }

  /// "Update now": where the server's update is up to.
  Future<Map<String, dynamic>> updateStatus() async =>
      Map<String, dynamic>.from(await _get('/server/update') as Map? ?? {});

  /// Ask the server to check GitHub and install a new version now.
  Future<Map<String, dynamic>> updateNow() async =>
      Map<String, dynamic>.from(await _post('/server/update', const {}) as Map? ?? {});

  /// Browse page tabs (Anime + streaming services).
  Future<List<Map<String, dynamic>>> browseTabs() async {
    final j = await _get('/browse');
    return List<Map<String, dynamic>>.from((j is Map ? j['tabs'] : null) as List? ?? const []);
  }

  /// One Browse row: ({items}, more).
  Future<(List<Map<String, dynamic>>, bool)> browseRow(String tab, String row, {int page = 1}) async {
    final j = await _get('/browse/$tab/$row', {'page': '$page'});
    final m = j is Map ? j : const {};
    return (List<Map<String, dynamic>>.from(m['items'] as List? ?? const []), m['more'] == true);
  }

  /// Search movies and shows (TMDB) and anime (AniList) through the server:
  /// {"movies": [...], "shows": [...], "anime": [...], "problem": ...}.
  Future<Map<String, dynamic>> search(String query) async =>
      Map<String, dynamic>.from(await _get('/search', {'q': query}) as Map? ?? {});

  // ---------------- your own lists ----------------

  /// Titles for a typed category ("time travel anime"): {"movies", "shows",
  /// "anime": [browse items], "matched", "missed": [words], "problem"}.
  Future<Map<String, dynamic>> findCategory(String text) async {
    final j = _decode(await _http
        .get(_u('/categories', {'q': text}), headers: _headers)
        // New titles have their ids looked up one by one the first time.
        .timeout(const Duration(seconds: 60)));
    if (j is! Map) throw Exception('Update your server to make lists');
    return Map<String, dynamic>.from(j);
  }

  /// This profile's lists. With [has], each says whether that title is on it.
  Future<List<Map<String, dynamic>>> lists({String? has}) async {
    final j = await _get('/lists', {if (has != null) 'has': has});
    return [for (final e in (j as List? ?? const [])) Map<String, dynamic>.from(e as Map)];
  }

  /// One list with its titles ("items"); null if it was deleted.
  Future<Map<String, dynamic>?> list(int id) async {
    final j = await _get('/lists/$id');
    return j is Map ? Map<String, dynamic>.from(j) : null;
  }

  Future<Map<String, dynamic>> createList(Map<String, dynamic> body) async {
    final j = await _post('/lists', body);
    if (j is! Map) throw Exception('Update your server to make lists');
    return Map<String, dynamic>.from(j);
  }

  Future<void> updateList(int id, {String? name, bool? auto, bool? pinned}) => _patch('/lists/$id', {
        if (name != null) 'name': name,
        if (auto != null) 'auto': auto,
        if (pinned != null) 'pinned': pinned,
      });

  Future<void> deleteList(int id) => _delete('/lists/$id');

  Future<void> addToList(int id, Map<String, dynamic> item) async {
    if (await _post('/lists/$id/items', {'items': [item]}) == null) throw Exception('That list was deleted');
  }

  Future<void> removeFromList(int id, String metaId) => _delete('/lists/$id/items/${Uri.encodeComponent(metaId)}');

  /// Look for new matches now; how many were added.
  Future<int> checkList(int id) async {
    final j = _decode(await _http
        .post(_u('/lists/$id/check'), headers: _headers, body: '{}')
        .timeout(const Duration(seconds: 60)));
    return ((j is Map ? j['added'] : null) as num?)?.toInt() ?? 0;
  }

  // ---------------- TV channels ----------------

  static String get _tz => '${DateTime.now().timeZoneOffset.inMinutes}';

  /// Your channels, each with its schedule for the next day.
  Future<List<Map<String, dynamic>>> channels() async {
    final j = _decode(await _http
        .get(_u('/channels', {'tz': _tz}), headers: _headers)
        .timeout(const Duration(seconds: 30)));
    return [for (final c in ((j is Map ? j['channels'] : null) as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
  }

  /// One channel with its schedule and shows; null if it was deleted.
  Future<Map<String, dynamic>?> channel(int id) async {
    final j = await _get('/channels/$id', {'tz': _tz});
    return j is Map ? Map<String, dynamic>.from(j) : null;
  }

  /// A new channel from [preset] ("toonami"), one of your lists, or a typed
  /// category.
  Future<Map<String, dynamic>> createChannel(String name, {String preset = '', int? listId, String query = ''}) async {
    final j = _decode(await _http
        .post(_u('/channels'),
            headers: _headers,
            body: jsonEncode({
              'name': name,
              'preset': preset,
              if (listId != null) 'list_id': listId,
              'query': query,
              'tz': DateTime.now().timeZoneOffset.inMinutes,
            }))
        // A category is looked up first.
        .timeout(const Duration(seconds: 60)));
    if (j is! Map) throw Exception('Update your server to make channels');
    return Map<String, dynamic>.from(j);
  }

  Future<void> updateChannel(int id, {String? name, bool? myAudio}) => _patch('/channels/$id', {
        if (name != null) 'name': name,
        if (myAudio != null) 'my_audio': myAudio,
      });

  Future<void> deleteChannel(int id) => _delete('/channels/$id');

  /// Take a show off a channel, or put it back.
  Future<void> setChannelShow(int id, int showId, {required bool on}) =>
      on ? _post('/channels/$id/shows/$showId', const {}) : _delete('/channels/$id/shows/$showId');

  /// What to play on a channel now (see [Tuned]).
  Future<Map<String, dynamic>> tuneChannel(int id,
      {required int maxHeight, required bool trueHdOk, int? after, int? failed}) async {
    final r = await _http
        .get(
            _u('/channels/$id/tune', {
              'max_height': '$maxHeight',
              if (trueHdOk) 'truehd': 'true',
              if (after != null) 'after': '$after',
              if (failed != null) 'failed': '$failed',
            }),
            headers: _headers)
        // It may have to try a few shows before one has something to play.
        .timeout(const Duration(seconds: 100));
    final j = _decode(r);
    if (j is! Map) throw Exception('That channel was deleted');
    return Map<String, dynamic>.from(j);
  }

  /// How long a programme really is, so the guide stays right.
  Future<void> channelLength(int id, int slotId, double seconds) =>
      _post('/channels/$id/slots/$slotId/length', {'seconds': seconds});

  /// Whether a title is an anime with more to put in order (other seasons,
  /// movies, OVAs).
  Future<bool> hasWatchOrder(String id, String type, {String? imdb}) async {
    final j = _decode(await _http
        .get(_u('/watch-order/check', {'id': id, 'type': type, if (imdb != null) 'imdb': imdb}), headers: _headers)
        .timeout(const Duration(seconds: 30)));
    return j is Map && j['available'] == true;
  }

  /// An anime's whole series in order (see watch_order.dart); null when it
  /// isn't an anime AniList lists.
  Future<Map<String, dynamic>?> watchOrder(String id, String type, {String? imdb}) async {
    final j = _decode(await _http
        .get(_u('/watch-order', {'id': id, 'type': type, if (imdb != null) 'imdb': imdb}), headers: _headers)
        // A long series is looked up season by season the first time.
        .timeout(const Duration(seconds: 90)));
    return j is Map && j['found'] == true ? Map<String, dynamic>.from(j) : null;
  }

  /// Filler episodes for an anime by title: {"show", "filler": [...], "mixed": [...]}.
  Future<Map<String, dynamic>> filler(List<String> names) async =>
      Map<String, dynamic>.from(await _get('/filler', {'names': names.join('|')}) as Map? ?? {});

  /// "Because you watched" rows: [{"source": {"id", "name"}, "items": [browse items]}].
  Future<List<Map<String, dynamic>>> because() async {
    final j = await _get('/because');
    return [for (final r in ((j is Map ? j['rows'] : null) as List? ?? const [])) Map<String, dynamic>.from(r as Map)];
  }

  /// TorBox's progress on downloading an uncached stream (matched by info
  /// hash, file name, or a guess). Null when the server can't say.
  Future<Map<String, dynamic>?> debridProgress({String? hash, String? file, String? name}) async {
    final j = await _get('/debrid/progress', {
      if (hash != null && hash.isNotEmpty) 'hash': hash,
      if (file != null && file.isNotEmpty) 'file': file.length > 400 ? file.substring(0, 400) : file,
      if (name != null && name.isNotEmpty) 'name': name.length > 400 ? name.substring(0, 400) : name,
    });
    return j is Map ? Map<String, dynamic>.from(j) : null;
  }

  /// Have the server start TorBox's download of an uncached stream (the next
  /// episode), so it's ready when you get there. {status: downloading |
  /// ready | failed | unknown, reason?, already?}.
  Future<Map<String, dynamic>> readyNext(String url, {Map<String, String> headers = const {}}) async {
    final r = await _http
        .post(_u('/debrid/ready-next'),
            headers: _headers, body: jsonEncode({'url': url, if (headers.isNotEmpty) 'headers': headers}))
        // The addon may take a while to hand the torrent to TorBox.
        .timeout(const Duration(seconds: 90));
    final j = _decode(r);
    return j is Map ? Map<String, dynamic>.from(j) : const {};
  }

  /// Debrid accounts: [{service, ok, plan, expires, days_left, expired, warn, error}].
  Future<List<Map<String, dynamic>>> debrid() async {
    final j = await _get('/debrid');
    return [for (final a in ((j is Map ? j['accounts'] : null) as List? ?? const [])) Map<String, dynamic>.from(a as Map)];
  }

  /// Send a problem report (this device's log; the server adds its own).
  Future<int?> sendReport({required String device, required String note, required String log, required String app}) async {
    final r = await _post('/reports', {'device': device, 'note': note, 'log': log, 'app_version': app});
    return r is Map ? (r['id'] as num?)?.toInt() : null;
  }
}
