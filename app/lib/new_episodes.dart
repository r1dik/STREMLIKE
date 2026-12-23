import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:local_notifier/local_notifier.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'desktop.dart';
import 'device.dart';
import 'models.dart';
import 'screens/streams_screen.dart';
import 'settings.dart';
import 'widgets/poster.dart';

class NewEpisode {
  final MetaDetail meta;
  final Episode episode;
  final DateTime released;
  NewEpisode(this.meta, this.episode, this.released);
}

/// Shows you follow: in your library, in Continue Watching, or in Next Up.
Future<Map<String, String>> followedShows(AppState app) async {
  final t = app.tracker;
  if (t == null) return {};
  final lists = await Future.wait([
    t.library().catchError((_) => <Map<String, dynamic>>[]),
    t.nextUp().catchError((_) => <Map<String, dynamic>>[]),
    t.continueWatching().catchError((_) => <Map<String, dynamic>>[]),
  ]);
  final ids = <String, String>{};
  for (final list in lists) {
    for (final e in list) {
      final type = '${e['type'] ?? 'series'}';
      if (type != 'movie') ids['${e['meta_id']}'] = type;
    }
  }
  return ids;
}

/// Episodes of shows you follow that came out in the last [days] days and
/// you haven't watched yet, newest first.
Future<List<NewEpisode>> findNewEpisodes(AppState app, {int days = 14}) async {
  final t = app.tracker;
  if (t == null) return [];
  // The server works it out in one request (and caches the show details),
  // instead of this device asking for every followed show one by one.
  if (app.trackerFeatures.contains('alerts')) {
    try {
      final list = await t.newEpisodes(days: days);
      return [
        for (final e in list)
          if (DateTime.tryParse('${e['released']}')?.toLocal() case final r?)
            NewEpisode(
              MetaDetail(
                id: '${e['meta_id']}',
                type: '${e['type'] ?? 'series'}',
                name: '${e['name'] ?? ''}',
                poster: e['poster'] as String?,
              ),
              Episode('${e['video_id']}', '${e['title'] ?? ''}', (e['season'] as num?)?.toInt(),
                  (e['episode'] as num?)?.toInt(), '${e['released']}', null, null),
              r,
            ),
      ];
    } catch (_) {
      // fall back to working it out here
    }
  }
  final now = DateTime.now();
  final since = now.subtract(Duration(days: days));
  final shows = await followedShows(app);
  final found = await Future.wait(shows.entries.map((e) async {
    try {
      final results = await Future.wait([
        app.addons.meta(app.manifests, e.value, e.key),
        t.watched(e.key),
      ]);
      final meta = results[0] as MetaDetail?;
      final watched = results[1] as Set<String>;
      if (meta == null) return <NewEpisode>[];
      return [
        for (final v in meta.videos)
          if ((v.season ?? 1) > 0 && !watched.contains(v.id))
            if (DateTime.tryParse(v.released ?? '')?.toLocal() case final r?)
              if (r.isAfter(since) && r.isBefore(now)) NewEpisode(meta, v, r),
      ];
    } catch (_) {
      return <NewEpisode>[];
    }
  }));
  return found.expand((e) => e).toList()..sort((a, b) => b.released.compareTo(a.released));
}

/// Windows notifications for new episodes while the app is open.
class NewEpisodeNotifier {
  static const _kSeen = 'notifiedEpisodes';
  static const _kInit = 'notifiedInit';
  final AppState app;
  final GlobalKey<NavigatorState> navigator;
  Timer? _timer;
  bool _ready = false;

  NewEpisodeNotifier(this.app, this.navigator);

  Future<void> start() async {
    if (Platform.isAndroid) {
      // Tapping an alert opens that episode.
      Device.onNotificationTap = _openPayload;
      await Device.askNotifications();
      final launched = await Device.takeLaunchPayload();
      if (launched != null) Timer(const Duration(milliseconds: 800), () => _openPayload(launched));
      // Android checks in the background (even with the app closed) through
      // your server; keep it pointed at the right server and profile.
      _syncBackground();
      app.addListener(_syncBackground);
      return;
    } else if (Platform.isWindows) {
      try {
        await localNotifier.setup(appName: 'Stream Player', shortcutPolicy: ShortcutPolicy.requireCreate);
        _ready = true;
      } catch (_) {
        return;
      }
    } else {
      return;
    }
    Timer(const Duration(seconds: 20), check);
    _timer = Timer.periodic(const Duration(minutes: 30), (_) => check());
  }

  void dispose() {
    _timer?.cancel();
    app.removeListener(_syncBackground);
  }

  String? _bgKey;

  void _syncBackground() {
    final on = app.notifyNewEpisodes && app.tracker != null && app.trackerFeatures.contains('alerts');
    final pk = app.profileKeys[app.profileId];
    final key = '$on|${app.trackerUrl}|${app.trackerToken}|${app.profileId}|$pk';
    if (key == _bgKey) return;
    _bgKey = key;
    Device.backgroundAlerts(
        enabled: on, url: app.trackerUrl, token: app.trackerToken, profile: app.profileId, profileKey: pk);
  }

  /// payload: "ep|type|metaId|videoId"
  void _openPayload(String payload) {
    final p = payload.split('|');
    if (p.length != 4 || p[0] != 'ep') return;
    navigator.currentState?.push(MaterialPageRoute(
        builder: (_) => StreamsScreen(type: p[1], metaId: p[2], videoId: p[3])));
  }

  Future<void> check() async {
    if (!_ready || !app.notifyNewEpisodes || app.tracker == null) return;
    final List<NewEpisode> eps;
    try {
      eps = await findNewEpisodes(app, days: 3);
    } catch (_) {
      return;
    }
    final p = await SharedPreferences.getInstance();
    final seen = (p.getStringList(_kSeen) ?? []).toSet();
    final fresh = eps.where((e) => !seen.contains(e.episode.id)).toList();
    seen.addAll(fresh.map((e) => e.episode.id));
    // Newest last, so it's the oldest that are forgotten.
    await p.setStringList(_kSeen, seen.skip(seen.length > 500 ? seen.length - 500 : 0).toList());

    // First run: remember what's already out without announcing it all.
    if (p.getBool(_kInit) != true) {
      await p.setBool(_kInit, true);
      return;
    }
    if (fresh.isEmpty) return;

    if (Platform.isAndroid) {
      if (fresh.length > 3) {
        final names = fresh.map((e) => e.meta.name).toSet().take(4).join(', ');
        await Device.notify(1000, '${fresh.length} new episodes', '$names${fresh.length > 4 ? '...' : ''}');
        return;
      }
      for (final e in fresh) {
        await Device.notify(
          e.episode.id.hashCode & 0x7fffffff,
          '${e.meta.name} - new episode',
          '${episodeLabel(e.episode.season, e.episode.episode)}  ${e.episode.title}'.trim(),
          payload: 'ep|${e.meta.type}|${e.meta.id}|${e.episode.id}',
        );
      }
      return;
    }

    if (fresh.length > 3) {
      final names = fresh.map((e) => e.meta.name).toSet().take(4).join(', ');
      final n = LocalNotification(
          title: '${fresh.length} new episodes', body: '$names${fresh.length > 4 ? '...' : ''}');
      n.onClick = Desktop.instance.show;
      n.show();
      return;
    }
    for (final e in fresh) {
      final n = LocalNotification(
        title: '${e.meta.name} - new episode',
        body: '${episodeLabel(e.episode.season, e.episode.episode)}  ${e.episode.title}'.trim(),
      );
      n.onClick = () {
        Desktop.instance.show();
        navigator.currentState?.push(MaterialPageRoute(
          builder: (_) =>
              StreamsScreen(type: e.meta.type, metaId: e.meta.id, videoId: e.episode.id)));
      };
      n.show();
    }
  }
}
