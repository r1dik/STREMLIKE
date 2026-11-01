import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Trakt: logs movies and episodes you finish to your Trakt history.
/// You create your own Trakt "app" (free) for the Client ID and Secret.
class Trakt {
  static const _base = 'https://api.trakt.tv';
  static const kClientId = 'traktClientId';
  static const kSecret = 'traktClientSecret';
  static const kAccess = 'traktAccess';
  static const kRefresh = 'traktRefresh';
  static const kExpires = 'traktExpires';
  static const kSync = 'traktSync';

  static Map<String, String> _headers(String clientId, [String? token]) => {
        'Content-Type': 'application/json',
        'trakt-api-version': '2',
        'trakt-api-key': clientId,
        if (token != null) 'Authorization': 'Bearer $token',
      };

  /// Step 1 of connecting: a short code you type on trakt.tv/activate.
  static Future<Map<String, dynamic>> deviceCode(String clientId) async {
    final r = await http
        .post(Uri.parse('$_base/oauth/device/code'),
            headers: _headers(clientId), body: jsonEncode({'client_id': clientId}))
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) {
      throw Exception('Trakt didn\'t accept the Client ID (${r.statusCode})');
    }
    return jsonDecode(r.body) as Map<String, dynamic>;
  }

  /// Step 2: waits until you approve on trakt.tv, then saves the login.
  static Future<void> waitForApproval({
    required String clientId,
    required String secret,
    required Map<String, dynamic> code,
    bool Function()? cancelled,
  }) async {
    var interval = (code['interval'] as num?)?.toInt() ?? 5;
    final deadline =
        DateTime.now().add(Duration(seconds: (code['expires_in'] as num?)?.toInt() ?? 600));
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(Duration(seconds: interval));
      if (cancelled?.call() == true) throw Exception('Cancelled');
      final r = await http
          .post(Uri.parse('$_base/oauth/device/token'),
              headers: _headers(clientId),
              body: jsonEncode({
                'code': code['device_code'],
                'client_id': clientId,
                'client_secret': secret,
              }))
          .timeout(const Duration(seconds: 15));
      switch (r.statusCode) {
        case 200:
          await _saveTokens(jsonDecode(r.body) as Map<String, dynamic>);
          return;
        case 400:
          continue; // not approved yet
        case 429:
          interval++;
        case 418:
          throw Exception('You declined on Trakt');
        case 410:
          throw Exception('The code expired; try again');
        default:
          throw Exception('Trakt answered ${r.statusCode} (check the Client Secret)');
      }
    }
    throw Exception('The code expired; try again');
  }

  static Future<void> _saveTokens(Map<String, dynamic> t) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(kAccess, '${t['access_token']}');
    await p.setString(kRefresh, '${t['refresh_token']}');
    final created = (t['created_at'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
    await p.setInt(kExpires, created + ((t['expires_in'] as num?)?.toInt() ?? 86400));
  }

  static Future<void> disconnect() async {
    final p = await SharedPreferences.getInstance();
    for (final k in [kAccess, kRefresh, kExpires]) {
      await p.remove(k);
    }
  }

  static Future<bool> isConnected() async {
    final p = await SharedPreferences.getInstance();
    return (p.getString(kAccess) ?? '').isNotEmpty;
  }

  /// A valid access token, refreshing it first when it's about to expire.
  static Future<(String clientId, String token)?> _session() async {
    final p = await SharedPreferences.getInstance();
    final clientId = p.getString(kClientId) ?? '';
    final secret = p.getString(kSecret) ?? '';
    var token = p.getString(kAccess) ?? '';
    if (clientId.isEmpty || token.isEmpty) return null;
    final expires = p.getInt(kExpires) ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (expires - now < 3600) {
      final r = await http
          .post(Uri.parse('$_base/oauth/token'),
              headers: _headers(clientId),
              body: jsonEncode({
                'refresh_token': p.getString(kRefresh),
                'client_id': clientId,
                'client_secret': secret,
                'redirect_uri': 'urn:ietf:wg:oauth:2.0:oob',
                'grant_type': 'refresh_token',
              }))
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return null;
      final t = jsonDecode(r.body) as Map<String, dynamic>;
      await _saveTokens(t);
      token = '${t['access_token']}';
    }
    return (clientId, token);
  }

  /// Adds a finished movie or episode to your Trakt history.
  /// Only IMDb ids are sent (anime with other ids goes to AniList instead).
  static Future<String?> markWatched({
    required String metaId,
    required String type,
    int? season,
    int? episode,
  }) async {
    final p = await SharedPreferences.getInstance();
    if (p.getBool(kSync) == false) return null;
    if (!metaId.startsWith('tt')) return null;
    final s = await _session();
    if (s == null) return null;
    final now = DateTime.now().toUtc().toIso8601String();
    final Map<String, dynamic> body;
    if (type == 'movie') {
      body = {
        'movies': [
          {'watched_at': now, 'ids': {'imdb': metaId}}
        ]
      };
    } else {
      if (season == null || episode == null) return null;
      body = {
        'shows': [
          {
            'ids': {'imdb': metaId},
            'seasons': [
              {
                'number': season,
                'episodes': [
                  {'number': episode, 'watched_at': now}
                ]
              }
            ]
          }
        ]
      };
    }
    final r = await http
        .post(Uri.parse('$_base/sync/history'), headers: _headers(s.$1, s.$2), body: jsonEncode(body))
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 201 && r.statusCode != 200) return null;
    final added = (jsonDecode(r.body) as Map)['added'] as Map?;
    final n = ((added?['movies'] as num?) ?? 0) + ((added?['episodes'] as num?) ?? 0);
    return n > 0 ? 'Logged on Trakt' : null;
  }
}
