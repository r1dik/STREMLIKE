import 'dart:convert';

import 'package:http/http.dart' as http;

/// Client for the self-hosted media tracker (see /tracker in this repo).
class TrackerClient {
  final String baseUrl;
  final String token;
  static final http.Client _http = http.Client();
  static const _timeout = Duration(seconds: 10);

  TrackerClient(this.baseUrl, this.token);

  Map<String, String> get _headers => {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      };

  Uri _u(String path, [Map<String, String>? q]) =>
      Uri.parse('$baseUrl$path').replace(queryParameters: q);

  dynamic _decode(http.Response r) {
    if (r.statusCode == 404) return null;
    if (r.statusCode >= 400) {
      throw Exception('Tracker error ${r.statusCode}: ${r.body}');
    }
    return jsonDecode(utf8.decode(r.bodyBytes));
  }

  Future<dynamic> _get(String path, [Map<String, String>? q]) async =>
      _decode(await _http.get(_u(path, q), headers: _headers).timeout(_timeout));

  Future<dynamic> _put(String path, Object body) async => _decode(await _http
      .put(_u(path), headers: _headers, body: jsonEncode(body))
      .timeout(_timeout));

  Future<dynamic> _post(String path, Object body) async => _decode(await _http
      .post(_u(path), headers: _headers, body: jsonEncode(body))
      .timeout(_timeout));

  Future<dynamic> _patch(String path, Object body) async => _decode(await _http
      .patch(_u(path), headers: _headers, body: jsonEncode(body))
      .timeout(_timeout));

  Future<dynamic> _delete(String path) async =>
      _decode(await _http.delete(_u(path), headers: _headers).timeout(_timeout));

  /// Throws with a readable message if the URL or token is wrong.
  Future<void> test() async {
    await _get('/continue-watching', {'limit': '1'});
  }

  Future<List<Map<String, dynamic>>> continueWatching() async =>
      List<Map<String, dynamic>>.from(await _get('/continue-watching') as List? ?? []);

  Future<List<Map<String, dynamic>>> history({int limit = 500}) async =>
      List<Map<String, dynamic>>.from(await _get('/history', {'limit': '$limit'}) as List? ?? []);

  Future<List<Map<String, dynamic>>> continueWatchingAll() async =>
      List<Map<String, dynamic>>.from(await _get('/continue-watching', {'limit': '100'}) as List? ?? []);

  Future<List<Map<String, dynamic>>> nextUp() async =>
      List<Map<String, dynamic>>.from(await _get('/next-up') as List? ?? []);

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

  /// Returns the server's timestamp for the save.
  Future<String?> putSettings(String name, Map<String, dynamic> data) async {
    final r = await _put('/settings/$name', {'data': data});
    if (r == null) throw Exception('404'); // tracker too old for settings sync
    return (r as Map)['updated_at']?.toString();
  }

  // ---------------- people ----------------

  Future<Map<String, dynamic>> me() async {
    final r = await _get('/me');
    if (r == null) throw Exception('This tracker doesn\'t support profiles yet - update it');
    return Map<String, dynamic>.from(r as Map);
  }

  Future<Map<String, dynamic>> renameMe(String name) async =>
      Map<String, dynamic>.from(await _patch('/me', {'name': name}) as Map);

  Future<List<Map<String, dynamic>>> users() async =>
      List<Map<String, dynamic>>.from(await _get('/users') as List? ?? []);

  /// Includes the new login's `token` (only returned this once).
  Future<Map<String, dynamic>> createUser(String name) async =>
      Map<String, dynamic>.from(await _post('/users', {'name': name}) as Map);

  Future<Map<String, dynamic>> resetToken(int id) async =>
      Map<String, dynamic>.from(await _post('/users/$id/token', {}) as Map);

  Future<void> renameUser(int id, String name) => _patch('/users/$id', {'name': name});

  Future<void> deleteUser(int id) => _delete('/users/$id');

  Future<List<Map<String, dynamic>>> library() async =>
      List<Map<String, dynamic>>.from(await _get('/library') as List? ?? []);

  Future<void> addToLibrary(String metaId, String type, String? title, String? poster) =>
      _put('/library/${Uri.encodeComponent(metaId)}',
          {'type': type, 'title': title, 'poster': poster});

  Future<void> removeFromLibrary(String metaId) =>
      _delete('/library/${Uri.encodeComponent(metaId)}');

  Future<Map<String, dynamic>> skips(String metaId, int? season) async =>
      Map<String, dynamic>.from(await _get('/skips/${Uri.encodeComponent(metaId)}',
              season == null ? null : {'season': '$season'}) as Map? ??
          {});

  Future<void> saveSkip(String metaId,
          {required String kind, int? season, required double start, double? end}) =>
      _put('/skips/${Uri.encodeComponent(metaId)}',
          {'kind': kind, 'season': season, 'start': start, 'end': end});
}
