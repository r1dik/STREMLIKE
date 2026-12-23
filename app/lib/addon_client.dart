import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';

class ManifestLoadResult {
  final List<Manifest> manifests;
  final Map<String, String> errors; // url -> message
  ManifestLoadResult(this.manifests, this.errors);
}

class AddonStreams {
  final Manifest addon;
  final List<StreamItem> streams;
  final String? error;
  AddonStreams(this.addon, this.streams, [this.error]);
}

/// Talks to Stremio addons over HTTP.
class AddonClient {
  final http.Client _http = http.Client();
  static const _timeout = Duration(seconds: 25);

  static String normalizeUrl(String url) {
    var u = url.trim();
    if (u.startsWith('stremio://')) u = 'https://${u.substring(10)}';
    if (!u.startsWith('http')) u = 'https://$u';
    if (!u.endsWith('/manifest.json')) {
      u = '${u.replaceFirst(RegExp(r'/+$'), '')}/manifest.json';
    }
    return u;
  }

  /// When set (and returning non-null), addon requests go through your
  /// server, which caches them. Falls back to asking the addon directly.
  Future<Map<String, dynamic>?> Function(String url)? viaServer;

  /// This device can't reach the addons itself (not on your home network
  /// or Tailscale): only ever ask the server, don't wait on the addon.
  bool Function()? serverOnly;

  /// Hides titles from every row, search and list (kids profiles).
  bool Function(MetaPreview item)? itemFilter;

  // Title details, catalogs and manifests are kept in memory for a while, and
  // identical requests made at the same time share one answer: pages,
  // rows and the player often ask for the same title within seconds.
  static final _kept = <String, (DateTime, Future<Map<String, dynamic>>)>{};
  static const _keepFor = Duration(minutes: 10);
  static const _keepMax = 500;

  /// Drop what's kept (after changing addons or profiles).
  static void forgetKept() => _kept.clear();

  Future<Map<String, dynamic>> _getJson(String url) {
    if (url.contains('/stream/') || url.contains('/subtitles/')) return _fetchJson(url);
    final now = DateTime.now();
    final hit = _kept[url];
    if (hit != null && now.difference(hit.$1) < _keepFor) return hit.$2;
    if (_kept.length >= _keepMax) {
      final oldest = _kept.entries.toList()..sort((a, b) => a.value.$1.compareTo(b.value.$1));
      for (final e in oldest.take(_keepMax ~/ 5)) {
        _kept.remove(e.key);
      }
    }
    final f = _fetchJson(url);
    _kept[url] = (now, f);
    f.then((_) {}, onError: (_) {
      _kept.remove(url);
    });
    return f;
  }

  Future<Map<String, dynamic>> _fetchJson(String url) async {
    final proxy = viaServer;
    String? serverSaid;
    if (proxy != null && !url.contains('/stream/')) {
      try {
        final r = await proxy(url);
        if (r != null) return r;
      } catch (e) {
        // server down or addon not synced yet: ask the addon directly
        serverSaid = '$e'.replaceFirst('Exception: ', '');
        if (serverOnly?.call() == true) throw Exception('Server: $serverSaid');
      }
    }
    final http.Response res;
    try {
      res = await _http.get(Uri.parse(url)).timeout(_timeout);
    } catch (e) {
      throw Exception(serverSaid != null ? 'Server: $serverSaid' : '$e');
    }
    if (res.statusCode != 200) {
      throw Exception(serverSaid != null
          ? 'Server: $serverSaid (this device got HTTP ${res.statusCode} too)'
          : 'HTTP ${res.statusCode}');
    }
    return jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
  }

  Future<ManifestLoadResult> loadManifests(List<String> urls) async {
    final errors = <String, String>{};
    final results = await Future.wait(urls.map((url) async {
      try {
        return Manifest.fromJson(url, await _getJson(url));
      } catch (e) {
        errors[url] = '$e';
        return null;
      }
    }));
    return ManifestLoadResult(results.whereType<Manifest>().toList(), errors);
  }

  String _resourceUrl(Manifest m, String resource, String type, String id,
      [Map<String, String> extra = const {}]) {
    final buf = StringBuffer('${m.baseUrl}/$resource/$type/${Uri.encodeComponent(id)}');
    if (extra.isNotEmpty) {
      buf.write('/');
      buf.write(extra.entries
          .map((e) => '${e.key}=${Uri.encodeComponent(e.value)}')
          .join('&'));
    }
    buf.write('.json');
    return buf.toString();
  }

  Future<List<MetaPreview>> catalog(Manifest m, CatalogDecl c,
      {String? search, int skip = 0, String? genre, Map<String, String>? more}) async {
    final extra = <String, String>{...?more};
    if (search != null) extra['search'] = search;
    if (genre != null) extra['genre'] = genre;
    if (skip > 0) extra['skip'] = '$skip';
    final j = await _getJson(_resourceUrl(m, 'catalog', c.type, c.id, extra));
    final items = (j['metas'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(MetaPreview.fromJson);
    final keep = itemFilter;
    return (keep == null ? items : items.where(keep)).toList();
  }

  /// First addon (in your list order) that returns meta for this id wins.
  Future<MetaDetail?> meta(List<Manifest> addons, String type, String id) async {
    for (final m in addons.where((m) => m.supports('meta', type, id))) {
      try {
        final j = await _getJson(_resourceUrl(m, 'meta', type, id));
        if (j['meta'] is Map<String, dynamic>) {
          return MetaDetail.fromJson(j['meta'] as Map<String, dynamic>);
        }
      } catch (_) {
        // try the next addon
      }
    }
    return null;
  }

  /// The raw meta object (for types like `person` with their own fields).
  Future<Map<String, dynamic>?> rawMeta(List<Manifest> addons, String type, String id) async {
    for (final m in addons.where((m) => m.supports('meta', type, id))) {
      try {
        final j = await _getJson(_resourceUrl(m, 'meta', type, id));
        if (j['meta'] is Map<String, dynamic>) return j['meta'] as Map<String, dynamic>;
      } catch (_) {}
    }
    return null;
  }

  /// One future per stream addon, so the UI can show results as they arrive.
  List<Future<AddonStreams>> streams(List<Manifest> addons, String type, String videoId) {
    return addons.where((m) => m.supports('stream', type, videoId)).map((m) async {
      try {
        final j = await _getJson(_resourceUrl(m, 'stream', type, videoId));
        final list = (j['streams'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map((s) => StreamItem.fromJson(m.name, s))
            .toList();
        return AddonStreams(m, list);
      } catch (e) {
        return AddonStreams(m, const [], '$e');
      }
    }).toList();
  }

  Future<List<SubtitleItem>> subtitles(
      List<Manifest> addons, String type, String videoId, {String? filename}) async {
    final futures = addons
        .where((m) => m.supports('subtitles', type, videoId))
        .map((m) async {
      try {
        final extra = filename == null ? <String, String>{} : {'filename': filename};
        final j = await _getJson(_resourceUrl(m, 'subtitles', type, videoId, extra));
        return (j['subtitles'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .where((s) => s['url'] is String)
            .map((s) => SubtitleItem('${s['id'] ?? s['url']}', s['url'] as String,
                '${s['lang'] ?? 'unknown'}'))
            .toList();
      } catch (_) {
        return <SubtitleItem>[];
      }
    });
    return (await Future.wait(futures)).expand((e) => e).toList();
  }
}
