import 'addon_client.dart';
import 'models.dart';
import 'settings.dart';
import 'stream_picker.dart';

/// Streams for one video: per addon (in your Settings order) and ranked
/// best first.
class FoundStreams {
  final List<AddonStreams> byAddon;
  final List<StreamItem> ranked;
  /// Picked by your server rather than this device.
  final bool fromServer;
  FoundStreams(this.byAddon, this.ranked, this.fromServer);
}

/// Finds and ranks streams. Uses your server when it can (same picks on
/// every device), and this device's addons when the server can't be reached.
Future<FoundStreams> findStreams(AppState app,
    {required String type, required String videoId, required String metaId, ReleaseMemory? prefer}) async {
  await app.refreshFriendProfileIfStale();
  if (app.usingServerBrain) {
    try {
      final f = _withoutHidden(app, await _fromServer(app, type, videoId, metaId, prefer));
      return FoundStreams(f.byAddon, demoteBadReleases(app.badReleases, f.ranked), f.fromServer);
    } catch (_) {
      // fall through to this device
    }
  }
  final results = await Future.wait(app.addons.streams(app.manifests, type, videoId));
  final ordered = _hideServices(app, sortByAddonOrder(app, results));
  final ranked = rankStreams(ordered.expand((r) => r.streams).toList(), app.pickPrefsFor(metaId),
      prefer: prefer ?? app.releaseFor(metaId));
  return FoundStreams(ordered, demoteBadReleases(app.badReleases, ranked), false);
}

/// Leave out streams from debrid services you hid, or whose account ran
/// out, and on a friend's profile streams that aren't cached (they'd make
/// the debrid account download them), unless the main profile allowed them.
bool _keep(AppState app, Set<String> hidden, StreamItem s) =>
    !hidden.contains(streamService(s)) && !(app.cachedOnly && StreamInfo.parse(s).uncached);

List<AddonStreams> _hideServices(AppState app, List<AddonStreams> groups) {
  final hidden = app.streamServicesHidden;
  if (hidden.isEmpty && !app.cachedOnly) return groups;
  return [
    for (final g in groups) AddonStreams(g.addon, g.streams.where((s) => _keep(app, hidden, s)).toList(), g.error),
  ];
}

FoundStreams _withoutHidden(AppState app, FoundStreams f) {
  final hidden = app.streamServicesHidden;
  if (hidden.isEmpty && !app.cachedOnly) return f;
  return FoundStreams(
      _hideServices(app, f.byAddon), f.ranked.where((s) => _keep(app, hidden, s)).toList(), f.fromServer);
}

/// Results in the order your addons are listed in Settings.
List<AddonStreams> sortByAddonOrder(AppState app, List<AddonStreams> results) {
  int rank(AddonStreams r) {
    final i = app.manifests.indexWhere((m) => m.transportUrl == r.addon.transportUrl);
    return i < 0 ? 999 : i;
  }

  return [...results]..sort((a, b) => rank(a).compareTo(rank(b)));
}

Future<FoundStreams> _fromServer(
    AppState app, String type, String videoId, String metaId, ReleaseMemory? prefer) async {
  // Make sure the server has your latest languages and choices first.
  await app.pushSettings();
  final j = await app.tracker!.brainStreams(
    type,
    videoId,
    metaId: metaId,
    maxHeight: app.pickPrefs.effectiveMaxHeight,
    trueHdOk: canPlayTrueHd,
    preferBinge: prefer?.bingeGroup,
    preferGroup: prefer?.group,
    preferHeight: prefer?.height,
  );
  final groups = <AddonStreams>[];
  for (final g in (j['addons'] as List? ?? const [])) {
    final m = g as Map;
    final name = '${m['addon'] ?? 'Addon'}';
    final manifest = app.manifests.where((x) => x.name == name).firstOrNull ??
        Manifest(
          transportUrl: 'server:$name',
          id: name,
          name: name,
          types: const [],
          idPrefixes: null,
          resources: const [],
          catalogs: const [],
        );
    final streams = [
      for (final s in (m['streams'] as List? ?? const []))
        if (s is Map) StreamItem.fromJson(name, Map<String, dynamic>.from(s)),
    ];
    groups.add(AddonStreams(manifest, streams, m['error'] as String?));
  }
  final ranked = <StreamItem>[];
  for (final p in (j['ranked'] as List? ?? const [])) {
    final pair = p as List;
    final gi = (pair[0] as num).toInt(), si = (pair[1] as num).toInt();
    if (gi < groups.length && si < groups[gi].streams.length) ranked.add(groups[gi].streams[si]);
  }
  return FoundStreams(groups, ranked, true);
}
