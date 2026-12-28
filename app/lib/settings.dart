import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'addon_client.dart';
import 'downloads.dart';
import 'models.dart';
import 'kids.dart';
import 'lists.dart';
import 'profiles.dart';
import 'settings_sync.dart';
import 'stream_finder.dart';
import 'stream_picker.dart';
import 'tracker_client.dart';

/// App-wide state: settings, installed addons and the tracker connection.
class AppState extends ChangeNotifier {
  static const _kTrackerUrl = 'trackerUrl';
  static const _kTrackerToken = 'trackerToken';
  static const _kAddons = 'addonUrls';
  static const _kAutoSkipIntro = 'autoSkipIntro';
  static const _kAutoNext = 'autoNextEpisode';
  static const _kGithubToken = 'githubToken';
  static const _kAudioLang = 'audioLang';
  static const _kSubLang = 'subtitleLang';
  static const _kAutoPlay = 'autoPlayBest';
  static const _kVolume = 'volume';
  static const _kReleases = 'releaseMemory';
  static const _kStreamFilters = 'streamFilters';
  static const _kSubSize = 'subFontSize';
  static const _kHomeOrder = 'homeOrder';
  static const _kHomeHidden = 'homeHidden';
  static const _kAniToken = 'anilistToken';
  static const _kNotifyNew = 'notifyNewEpisodes';
  static const _kDlFolder = 'downloadFolder';
  static const _kAniClient = 'anilistClientId';
  static const _kAniSync = 'anilistSync';
  static const _kSubBottom = 'subBottom';
  static const _kSubBg = 'subBackground';
  static const _kNormalize = 'normalizeAudio';
  static const _kMaxHeight = 'maxHeight';
  static const _kAvoidDv = 'avoidDvOnly';
  static const _kSkipUncached = 'skipUncached';
  static const _kAutoUpdate = 'autoCheckUpdates';
  static const _kSyncOn = 'syncSettings';
  static const _kSyncAt = 'syncLastAt';
  /// The synced settings as they were at the last sync (JSON), to tell which
  /// ones this device changed since.
  static const _kSyncData = 'syncLastData';

  /// Settings that follow you between devices through your tracker.
  /// Device-specific ones (tracker login, volume, download folder, quality
  /// cap, update token) stay local.
  static const syncedKeys = [
    _kAddons, _kAutoSkipIntro, _kAutoNext, _kAudioLang, _kSubLang, _kAutoPlay,
    _kReleases, _kSubSize, _kSubBottom, _kSubBg, _kHomeOrder, _kHomeHidden,
    _kAniToken, _kAniClient, _kAniSync, _kNotifyNew, _kNormalize, _kAvoidDv,
    _kSkipUncached, 'skipdbShare', 'skipdbKey', 'tmdbKey', 'bgTrailers', 'showLangs', 'hiddenTitles', 'catchupDeclined',
    'recentSearches', 'subsOnlyForeign', 'omdbKey', 'mdblistKey', 'posterRatings', 'seekBarColor', 'skipFiller', 'torboxKey', 'realdebridKey', 'hiddenDebrid', 'newEpsCleared',
    'stillWatchingAfter', 'readyNextOnTorbox',
  ];

  String trackerUrl = '';
  String trackerToken = '';
  List<String> addonUrls = [];
  bool autoSkipIntro = false;
  bool autoNextEpisode = true;
  String githubToken = '';
  bool autoCheckUpdates = true;
  /// Language code from languages.dart, or '' to keep the file's default.
  String audioLang = '';
  /// Language code, 'off', or '' to keep the file's default.
  String subtitleLang = '';
  bool autoPlayBest = true;
  double volume = 70; // 0..100, remembered between videos
  bool normalizeAudio = false;
  /// Subtitles only when the audio isn't in your language.
  bool subsOnlyForeign = true;
  Map<String, ReleaseMemory> releases = {};
  /// Stream list filter chips picked per title, this device only.
  Map<String, List<String>> streamFilters = {};
  double subFontSize = 32; // at 1080p; scales with the window
  double subBottom = 24; // distance from the bottom edge
  bool subBackground = true;
  List<String> homeOrder = [];
  Set<String> homeHidden = {};
  String anilistToken = '';
  String anilistClientId = '';
  bool anilistSync = true;
  bool notifyNewEpisodes = true;
  int maxHeight = 0; // 0 = match screen
  bool avoidDvOnly = true;
  bool skipUncached = true;
  bool syncSettings = true;
  /// Let the tracker find and pick streams (needs a tracker that has it).
  bool serverBrain = true;
  /// Features the connected tracker reported.
  List<String> trackerFeatures = const [];
  /// True when stream finding will happen on the server right now.
  bool get usingServerBrain =>
      (serverBrain || mustUseServer) && syncSettings && tracker != null && trackerFeatures.contains('brain') &&
      pendingRemoteSettings == null;

  /// This device can't reach the addons itself (a friend's, or one using
  /// the server's public address): everything goes through the server.
  bool get mustUseServer => isFriendLogin || trackerUrl.startsWith('https://');
  /// Settings found on your server the first time this device connects;
  /// the app asks whether to use them or keep this device's.
  Map<String, dynamic>? pendingRemoteSettings;
  String syncStatus = '';

  late final AddonClient addons = AddonClient()
    ..viaServer = (url) async {
      // Through the server whenever it can (it caches, and the addons may
      // only be reachable from home); straight to the addon otherwise.
      if (tracker == null || !trackerFeatures.contains('addon-proxy') || pendingRemoteSettings != null) return null;
      return tracker?.addonViaServer(url);
    }
    ..serverOnly = (() => mustUseServer)
    ..itemFilter = (item) =>
        !kidsMode || KidsFilter.allows(item.genres, item.certification, level: activeProfile?.kidsLevel ?? 'young');
  final DownloadManager downloads = DownloadManager();
  List<Manifest> manifests = [];
  Map<String, String> addonErrors = {};
  bool loading = true;

  TrackerClient? get tracker => trackerUrl.isEmpty || trackerToken.isEmpty
      ? null
      : TrackerClient(trackerUrl, trackerToken, profileId: profileId, profileKey: profileKeys[profileId]);

  /// Unlock keys for PIN profiles on this device (profile id -> key).
  Map<int, String> profileKeys = {};

  bool isUnlocked(Profile p) => !p.hasPin || (profileKeys[p.id]?.isNotEmpty ?? false);

  Future<void> saveProfileKey(int id, String? key) async {
    if (key == null || key.isEmpty) {
      profileKeys.remove(id);
    } else {
      profileKeys[id] = key;
    }
    (await SharedPreferences.getInstance())
        .setString('profileKeys', jsonEncode(profileKeys.map((k, v) => MapEntry('$k', v))));
    final active = activeProfile;
    lockedOut = active != null && !isUnlocked(active);
    notifyListeners();
  }

  /// Remembered while the server is up, so the app can wake it later.
  String wakeMac = '', wakeBroadcast = '', wakeLanIp = '';

  Future<void> _rememberWakeInfo(TrackerClient t) async {
    try {
      final i = await t.serverInfo();
      if (i == null || '${i['mac'] ?? ''}'.isEmpty) return;
      wakeMac = '${i['mac']}';
      wakeBroadcast = '${i['broadcast'] ?? ''}';
      wakeLanIp = '${i['lan_ip'] ?? ''}';
      final p = await SharedPreferences.getInstance();
      await p.setString('wakeMac', wakeMac);
      await p.setString('wakeBroadcast', wakeBroadcast);
      await p.setString('wakeLanIp', wakeLanIp);
    } catch (_) {}
  }

  /// The profile on this device has a PIN this device hasn't unlocked.
  bool lockedOut = false;

  /// Kids profile active: only family-friendly titles show.
  bool get kidsMode => activeProfile?.kids == true;

  bool get isConfigured => addonUrls.isNotEmpty;

  /// Bumped whenever watch progress / library changes, so screens refresh.
  int historyVersion = 0;
  void bumpHistory() {
    historyVersion++;
    notifyListeners();
    refreshBadges();
    refreshLists();
  }

  Future<void> load() async {
    await _loadPrefs();
    final p = await SharedPreferences.getInstance();
    await downloads.load(p.getString(_kDlFolder) ?? '');
    await reloadAddons();
    pullSettings();
    refreshBadges();
    refreshLists();
    refreshProfiles();
  }

  Future<void> _loadPrefs() async {
    final p = await SharedPreferences.getInstance();
    syncSettings = p.getBool(_kSyncOn) ?? true;
    serverBrain = p.getBool('serverBrain') ?? true;
    trackerFeatures = p.getStringList('trackerFeatures') ?? const [];
    wakeMac = p.getString('wakeMac') ?? '';
    wakeBroadcast = p.getString('wakeBroadcast') ?? '';
    wakeLanIp = p.getString('wakeLanIp') ?? '';
    profileId = p.getInt('profileId') ?? 1;
    try {
      profileKeys = (jsonDecode(p.getString('profileKeys') ?? '{}') as Map)
          .map((k, v) => MapEntry(int.parse('$k'), '$v'));
    } catch (_) {
      profileKeys = {};
    }
    try {
      profiles = (jsonDecode(p.getString('profileList') ?? '[]') as List)
          .map((e) => Profile.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (_) {}
    askWhoOnStart = p.getBool('askWhoOnStart') ?? true;
    _recent = p.getStringList('recentSearches') ?? [];
    try {
      showLangs = (jsonDecode(p.getString('showLangs') ?? '{}') as Map).map(
          (k, v) => MapEntry('$k', Map<String, String>.from(v as Map)));
    } catch (_) {}
    try {
      hiddenTitles = Map<String, String>.from(jsonDecode(p.getString('hiddenTitles') ?? '{}') as Map);
    } catch (_) {}
    catchupDeclined = (p.getStringList('catchupDeclined') ?? []).toSet();
    // 'tabIndex' since Browse became the 2nd tab; older saved tabs move along one.
    final oldTab = p.getInt('lastTab') ?? 0;
    lastTab = p.getInt('tabIndex') ?? (oldTab >= 1 ? oldTab + 1 : oldTab);
    tmdbKey = p.getString('tmdbKey') ?? '';
    bgTrailers = p.getBool('bgTrailers') ?? false;
    omdbKey = p.getString('omdbKey') ?? '';
    mdblistKey = p.getString('mdblistKey') ?? '';
    posterRatings = p.getBool('posterRatings') ?? true;
    trackerUrl = p.getString(_kTrackerUrl) ?? '';
    trackerToken = p.getString(_kTrackerToken) ?? '';
    addonUrls = List<String>.from(
        jsonDecode(p.getString(_kAddons) ?? '[]') as List<dynamic>);
    autoSkipIntro = p.getBool(_kAutoSkipIntro) ?? false;
    seekBarColor = p.getInt('seekBarColor') ?? seekBarColors.first;
    skipFiller = p.getBool('skipFiller') ?? false;
    stillWatchingAfter = p.getInt('stillWatchingAfter') ?? 2;
    readyNextOnTorbox = p.getBool('readyNextOnTorbox') ?? true;
    torboxKey = p.getString('torboxKey') ?? '';
    realdebridKey = p.getString('realdebridKey') ?? '';
    try {
      newEpsCleared = {
        for (final e in (jsonDecode(p.getString('newEpsCleared') ?? '{}') as Map).entries)
          if (DateTime.tryParse('${e.value}') case final d?) '${e.key}': d,
      };
    } catch (_) {
      newEpsCleared = {};
    }
    try {
      hiddenDebrid = {for (final x in jsonDecode(p.getString('hiddenDebrid') ?? '[]') as List) '$x'};
    } catch (_) {
      hiddenDebrid = {};
    }
    autoNextEpisode = p.getBool(_kAutoNext) ?? true;
    githubToken = p.getString(_kGithubToken) ?? '';
    autoCheckUpdates = p.getBool(_kAutoUpdate) ?? true;
    audioLang = p.getString(_kAudioLang) ?? '';
    subtitleLang = p.getString(_kSubLang) ?? '';
    autoPlayBest = p.getBool(_kAutoPlay) ?? true;
    badReleases = (p.getStringList('badReleases') ?? const []).toSet();
    normalizeAudio = p.getBool(_kNormalize) ?? false;
    subsOnlyForeign = p.getBool('subsOnlyForeign') ?? true;
    homeOrder = p.getStringList(_kHomeOrder) ?? [];
    homeHidden = (p.getStringList(_kHomeHidden) ?? []).toSet();
    anilistToken = p.getString(_kAniToken) ?? '';
    anilistClientId = p.getString(_kAniClient) ?? '';
    anilistSync = p.getBool(_kAniSync) ?? true;
    notifyNewEpisodes = p.getBool(_kNotifyNew) ?? true;
    subFontSize = p.getDouble(_kSubSize) ?? 32;
    subBottom = p.getDouble(_kSubBottom) ?? 24;
    subBackground = p.getBool(_kSubBg) ?? true;
    try {
      final r = jsonDecode(p.getString(_kReleases) ?? '{}') as Map<String, dynamic>;
      releases = r.map((k, v) => MapEntry(k, ReleaseMemory.fromJson(v as Map<String, dynamic>)));
    } catch (_) {}
    try {
      final f = jsonDecode(p.getString(_kStreamFilters) ?? '{}') as Map<String, dynamic>;
      streamFilters = f.map((k, v) => MapEntry(k, (v as List).cast<String>()));
    } catch (_) {}
    _loadProfileDeviceSettings(p);
    avoidDvOnly = p.getBool(_kAvoidDv) ?? true;
    skipUncached = p.getBool(_kSkipUncached) ?? true;
  }

  Timer? _addonRetry;
  int _addonRetries = 0;

  Future<void> reloadAddons() async {
    loading = true;
    notifyListeners();
    final result = await addons.loadManifests(addonUrls);
    manifests = result.manifests;
    addonErrors = result.errors;
    loading = false;
    notifyListeners();
    // An addon that was down for a moment (restarting, busy) is tried again
    // by itself: after 30 s, then less and less often (up to every 5 min).
    _addonRetry?.cancel();
    if (addonErrors.isEmpty) {
      _addonRetries = 0;
    } else {
      final wait = Duration(seconds: (30 * (1 << _addonRetries.clamp(0, 3))).clamp(30, 300));
      _addonRetries++;
      _addonRetry = Timer(wait, reloadAddons);
    }
  }

  Future<void> saveTracker(String url, String token) async {
    trackerUrl = url.trim().replaceFirst(RegExp(r'/+$'), '');
    trackerToken = token.trim();
    final p = await SharedPreferences.getInstance();
    await p.setString(_kTrackerUrl, trackerUrl);
    await p.setString(_kTrackerToken, trackerToken);
    notifyListeners();
    pullSettings();
    refreshProfiles();
  }

  Future<void> setAddons(List<String> urls) async {
    AddonClient.forgetKept();
    addonUrls = urls;
    final p = await SharedPreferences.getInstance();
    await p.setString(_kAddons, jsonEncode(addonUrls));
    await reloadAddons();
  }

  Future<void> addAddon(String url) async {
    if (addonsFromMainProfile) return; // only the main profile changes addons
    final normalized = AddonClient.normalizeUrl(url);
    if (addonUrls.contains(normalized)) return;
    await setAddons([...addonUrls, normalized]);
  }

  Future<void> removeAddon(String url) async {
    if (addonsFromMainProfile) return;
    await setAddons(addonUrls.where((u) => u != url).toList());
  }

  Future<void> moveAddon(int from, int to) async {
    if (addonsFromMainProfile) return;
    final list = [...addonUrls];
    final item = list.removeAt(from);
    list.insert(to, item);
    await setAddons(list);
  }

  Future<void> setAutoSkipIntro(bool v) async {
    autoSkipIntro = v;
    (await SharedPreferences.getInstance()).setBool(_kAutoSkipIntro, v);
    notifyListeners();
  }

  Future<void> setAutoNextEpisode(bool v) async {
    autoNextEpisode = v;
    (await SharedPreferences.getInstance()).setBool(_kAutoNext, v);
    notifyListeners();
  }

  Future<void> setGithubToken(String v) async {
    githubToken = v.trim();
    (await SharedPreferences.getInstance()).setString(_kGithubToken, githubToken);
    notifyListeners();
  }

  Future<void> setAutoCheckUpdates(bool v) async {
    autoCheckUpdates = v;
    (await SharedPreferences.getInstance()).setBool(_kAutoUpdate, v);
    notifyListeners();
  }

  Future<void> setAudioLang(String v) async {
    audioLang = v;
    (await SharedPreferences.getInstance()).setString(_kAudioLang, v);
    notifyListeners();
  }

  Future<void> setSubsOnlyForeign(bool v) async {
    subsOnlyForeign = v;
    (await SharedPreferences.getInstance()).setBool('subsOnlyForeign', v);
    notifyListeners();
  }

  Future<void> setSubtitleLang(String v) async {
    subtitleLang = v;
    (await SharedPreferences.getInstance()).setString(_kSubLang, v);
    notifyListeners();
  }

  PickPrefs get pickPrefs => PickPrefs(
        maxHeight: maxHeight,
        avoidDolbyVisionOnly: avoidDvOnly,
        skipUncached: skipUncached,
        audioLang: audioLang,
        subtitleLang: subtitleLang,
      );

  // ---------------- Per-profile settings kept on this device ----------------
  // These fit one device (a TV and a laptop want different ones), so they
  // don't sync, but each profile has its own. A profile that never changed
  // one starts from what this device used before.

  static const _profileDeviceKeys = [
    _kVolume, _kMaxHeight, 'hardwareDecoding', 'matchFrameRate', 'upscaleMode', 'upscaleWhen', 'librarySort',
  ];

  String _pk(String key) => '$key@p$profileId';

  Object? _profileValue(SharedPreferences p, String key) => p.get(_pk(key)) ?? p.get(key);

  void _loadProfileDeviceSettings(SharedPreferences p) {
    T? v<T>(String k) => _profileValue(p, k) is T ? _profileValue(p, k) as T : null;
    volume = v<double>(_kVolume) ?? 70;
    maxHeight = v<int>(_kMaxHeight) ?? 0;
    hardwareDecoding = v<bool>('hardwareDecoding') ?? true;
    matchFrameRate = v<bool>('matchFrameRate') ?? true;
    upscaleMode = v<String>('upscaleMode') ?? 'A';
    upscaleWhen = v<String>('upscaleWhen') ?? 'anime';
    librarySort = v<String>('librarySort') ?? 'added';
  }

  Future<void> _saveForProfile(String key, Object value) async {
    assert(_profileDeviceKeys.contains(key));
    final p = await SharedPreferences.getInstance();
    switch (value) {
      case final bool b:
        await p.setBool(_pk(key), b);
      case final int i:
        await p.setInt(_pk(key), i);
      case final double d:
        await p.setDouble(_pk(key), d);
      default:
        await p.setString(_pk(key), '$value');
    }
  }

  Future<void> setStreamPrefs({bool? autoPlay, int? maxH, bool? avoidDv, bool? skipUnc}) async {
    final p = await SharedPreferences.getInstance();
    if (autoPlay != null) await p.setBool(_kAutoPlay, autoPlayBest = autoPlay);
    if (maxH != null) await _saveForProfile(_kMaxHeight, maxHeight = maxH);
    if (avoidDv != null) await p.setBool(_kAvoidDv, avoidDvOnly = avoidDv);
    if (skipUnc != null) await p.setBool(_kSkipUncached, skipUncached = skipUnc);
    notifyListeners();
  }

  /// Saved quietly (no rebuild) since it changes while dragging the slider.
  Future<void> saveVolume(double v) async {
    volume = v;
    await _saveForProfile(_kVolume, v);
  }

  Future<void> setNormalizeAudio(bool v) async {
    normalizeAudio = v;
    (await SharedPreferences.getInstance()).setBool(_kNormalize, v);
    notifyListeners();
  }

  ReleaseMemory? releaseFor(String metaId) => releases[metaId];

  List<String> streamFiltersFor(String metaId) => streamFilters[metaId] ?? const [];

  /// Remembers the stream list chips for a title (newest 300 titles kept).
  Future<void> setStreamFilters(String metaId, Set<String> ids) async {
    streamFilters.remove(metaId);
    if (ids.isNotEmpty) streamFilters[metaId] = ids.toList();
    while (streamFilters.length > 300) {
      streamFilters.remove(streamFilters.keys.first);
    }
    final p = await SharedPreferences.getInstance();
    await p.setString(_kStreamFilters, jsonEncode(streamFilters));
  }

  /// Called once a stream has actually started playing for a show.
  Future<void> rememberRelease(String metaId, StreamItem s) async {
    releases[metaId] = ReleaseMemory.of(s);
    final p = await SharedPreferences.getInstance();
    await p.setString(_kReleases, jsonEncode(releases.map((k, v) => MapEntry(k, v.toJson()))));
  }

  /// Saved without rebuilding the app (the player updates itself).
  Future<void> saveSubtitleStyle({double? size, double? bottom, bool? background}) async {
    final p = await SharedPreferences.getInstance();
    if (size != null) await p.setDouble(_kSubSize, subFontSize = size);
    if (bottom != null) await p.setDouble(_kSubBottom, subBottom = bottom);
    if (background != null) await p.setBool(_kSubBg, subBackground = background);
  }

  Future<void> setHomeLayout(List<String> order, Set<String> hidden) async {
    homeOrder = order;
    homeHidden = hidden;
    final p = await SharedPreferences.getInstance();
    await p.setStringList(_kHomeOrder, order);
    await p.setStringList(_kHomeHidden, hidden.toList());
    notifyListeners();
  }

  Future<void> setNotifyNewEpisodes(bool v) async {
    notifyNewEpisodes = v;
    (await SharedPreferences.getInstance()).setBool(_kNotifyNew, v);
    notifyListeners();
  }

  Future<void> setAnilistToken(String v) async {
    anilistToken = v.trim();
    (await SharedPreferences.getInstance()).setString(_kAniToken, anilistToken);
    notifyListeners();
  }

  Future<void> setDownloadFolder(String path) async {
    final v = path.trim();
    (await SharedPreferences.getInstance()).setString(_kDlFolder, v);
    downloads.folder = v.isEmpty ? DownloadManager.defaultFolder : v;
    notifyListeners();
  }

  /// Queue a movie or episode for download with the best stream.
  Future<String> download(MetaDetail meta, {Episode? episode}) => downloads.add(
        addons: addons,
        manifests: manifests,
        prefs: pickPrefsFor(meta.id),
        prefer: releaseFor(meta.id),
        type: meta.type,
        meta: meta,
        episode: episode,
        rankedStreams: usingServerBrain
            ? () async => (await findStreams(this,
                    type: meta.type, videoId: episode?.id ?? meta.id, metaId: meta.id))
                .ranked
            : null,
      );

  Future<void> setAnilistClientId(String v) async {
    anilistClientId = v.trim();
    (await SharedPreferences.getInstance()).setString(_kAniClient, anilistClientId);
    notifyListeners();
  }

  Future<void> setAnilistSync(bool v) async {
    anilistSync = v;
    (await SharedPreferences.getInstance()).setBool(_kAniSync, v);
    notifyListeners();
  }

  // ---------------- settings sync ----------------

  bool _applyingRemote = false;
  String? _lastPushed;
  Timer? _pushTimer;
  /// Settings aren't sent before this run has checked the server once, so a
  /// device that was away doesn't send its old copy first.
  bool _pulled = false;
  bool _pulling = false;
  bool _pushWaiting = false;

  Future<void> _saveSnapshot(Map<String, dynamic> data) async =>
      (await SharedPreferences.getInstance()).setString(_kSyncData, jsonEncode(data));

  @override
  void notifyListeners() {
    super.notifyListeners();
    _schedulePush();
  }

  Future<Map<String, dynamic>> exportSettings() async {
    final p = await SharedPreferences.getInstance();
    return {for (final k in syncedKeys) if (p.get(k) != null) k: p.get(k)};
  }

  void _schedulePush() {
    if (_applyingRemote || !syncSettings || tracker == null || pendingRemoteSettings != null) return;
    if (!_pulled) {
      _pushWaiting = true;
      if (!_pulling) pullSettings();
      return;
    }
    _pushTimer?.cancel();
    _pushTimer = Timer(const Duration(seconds: 3), pushSettings);
  }

  /// Upload this device's settings (skipped when nothing changed).
  Future<void> pushSettings({bool force = false}) async {
    final t = tracker;
    if (t == null) return;
    final who = profileId;
    final data = await exportSettings();
    final json = jsonEncode(data);
    if (!force && json == _lastPushed) return;
    try {
      final p = await SharedPreferences.getInstance();
      final base = p.getString(_kSyncAt);
      // What changed here since the last sync (nothing known without a
      // snapshot): if another device saved since, the server applies only
      // these to its newer copy instead of taking this device's old values.
      Map<String, dynamic>? was;
      if (base != null && base.isNotEmpty) {
        final snap = SettingsSync.readSnapshot(p.getString(_kSyncData));
        was = snap == null ? const <String, dynamic>{} : SettingsSync.changedSince(snap, data);
      }
      final saved = await t.putSettings('app', data, base: was == null ? null : base, was: was);
      if (who != profileId) return; // switched profiles meanwhile
      _lastPushed = json;
      if (saved.at != null) await p.setString(_kSyncAt, saved.at!);
      if (saved.current != null) {
        // Another device had saved newer settings: take the merged copy.
        await applyRemoteSettings(saved.current!, saved.at, true);
      } else {
        await _saveSnapshot(data);
      }
      // This profile uses the main profile's addons: take them.
      if (saved.shared.isNotEmpty) await applyRemoteSettings(saved.shared, saved.at);
      syncStatus = 'Synced';
    } catch (e) {
      syncStatus = '$e'.contains('404') || '$e'.contains('405')
          ? 'Your tracker needs updating for settings sync'
          : 'Couldn\'t sync: $e';
    }
  }

  /// Download settings from your server if another device changed them.
  Future<void> pullSettings({bool forSwitch = false}) async {
    final t = tracker;
    if (t == null || (!syncSettings && !forSwitch)) return;
    _pulling = true;
    final who = profileId;
    try {
      final remote = await t.getSettings('app');
      if (who != profileId) return; // switched profiles meanwhile
      final p = await SharedPreferences.getInstance();
      final lastAt = p.getString(_kSyncAt) ?? '';
      if (remote == null) {
        if (forSwitch) {
          newProfileNeedsSettings = true; // asked in the profile switcher
          super.notifyListeners();
          return;
        }
        if (isConfigured) await pushSettings(force: true);
        return;
      }
      final remoteAt = '${remote['updated_at']}';
      final data = Map<String, dynamic>.from(remote['data'] as Map);
      if (forSwitch) {
        await applyRemoteSettings(data, remoteAt, true);
        return;
      }
      if (lastAt.isEmpty) {
        // First time on this device.
        if (isConfigured) {
          pendingRemoteSettings = data;
          super.notifyListeners();
        } else {
          await applyRemoteSettings(data, remoteAt);
        }
        return;
      }
      final r = DateTime.tryParse(remoteAt), l = DateTime.tryParse(lastAt);
      if (r != null && l != null && r.isAfter(l)) {
        // Something changed here too and isn't sent yet: the server puts
        // both together (taking its copy as is would undo it here).
        final snap = SettingsSync.readSnapshot(p.getString(_kSyncData));
        if (snap != null &&
            trackerFeatures.contains('settings-merge') &&
            SettingsSync.changedSince(snap, await exportSettings()).isNotEmpty) {
          await pushSettings(force: true);
          return;
        }
        await applyRemoteSettings(data, remoteAt);
      } else {
        _lastPushed = jsonEncode(await exportSettings());
        // Up to date (a device from before snapshots starts from the
        // server's copy).
        if (SettingsSync.readSnapshot(p.getString(_kSyncData)) == null) await _saveSnapshot(data);
      }
      syncStatus = 'Synced';
    } catch (e) {
      syncStatus = '$e'.contains('404') || '$e'.contains('405')
          ? 'Your tracker needs updating for settings sync'
          : 'Couldn\'t sync: $e';
    } finally {
      _pulling = false;
      if (!_pulled) {
        _pulled = true;
        if (_pushWaiting) {
          _pushWaiting = false;
          _schedulePush();
        }
      }
    }
  }

  /// When the shared addon list last changed, as the server said in the
  /// last check-in. A new value means another device changed the list.
  String? _addonsAt;

  /// Called on every check-in with the server (every few seconds).
  void noteAddonsAt(String? at) {
    if (at == null || at == _addonsAt) return;
    final first = _addonsAt == null;
    _addonsAt = at;
    // The first time is just this run's starting point (settings were
    // pulled when the app opened).
    if (!first && syncSettings) pullSettings();
  }

  /// Every profile on this server uses the main profile's addons, and only
  /// the main profile can add, remove or reorder them (the server ignores
  /// other profiles' changes too).
  bool get addonsFromMainProfile =>
      trackerFeatures.contains('shared-addons') && profileId != 1 && tracker != null;

  /// TMDB, OMDb and MDBList keys also come from the main profile.
  bool get keysFromMainProfile =>
      trackerFeatures.contains('shared-keys') && profileId != 1 && tracker != null;

  /// [replace]: also clear synced settings the other profile doesn't have
  /// (so one person's AniList login or addons never carry over to another).
  Future<void> applyRemoteSettings(Map<String, dynamic> data, [String? remoteAt, bool replace = false]) async {
    _applyingRemote = true;
    try {
      final p = await SharedPreferences.getInstance();
      final oldAddons = List<String>.from(addonUrls);
      if (replace) {
        for (final k in syncedKeys) {
          if (!data.containsKey(k)) await p.remove(k);
        }
      }
      for (final e in data.entries) {
        if (!syncedKeys.contains(e.key)) continue;
        final v = e.value;
        if (v is bool) {
          await p.setBool(e.key, v);
        } else if (v is int) {
          await p.setInt(e.key, v);
        } else if (v is double) {
          await p.setDouble(e.key, v);
        } else if (v is String) {
          await p.setString(e.key, v);
        } else if (v is List) {
          await p.setStringList(e.key, v.map((x) => '$x').toList());
        }
      }
      if (remoteAt != null) await p.setString(_kSyncAt, remoteAt);
      pendingRemoteSettings = null;
      await _loadPrefs();
      final now = await exportSettings();
      _lastPushed = jsonEncode(now);
      if (remoteAt != null) await _saveSnapshot(now);
      if (!listEquals(oldAddons, addonUrls)) await reloadAddons();
      syncStatus = 'Synced';
      super.notifyListeners();
    } finally {
      _applyingRemote = false;
    }
  }

  /// "Keep this device's settings" on first connect.
  Future<void> keepLocalSettings() async {
    pendingRemoteSettings = null;
    await pushSettings(force: true);
    super.notifyListeners();
  }

  Future<void> setServerBrain(bool v) async {
    serverBrain = v;
    (await SharedPreferences.getInstance()).setBool('serverBrain', v);
    notifyListeners();
  }

  Future<void> setSyncSettings(bool v) async {
    syncSettings = v;
    (await SharedPreferences.getInstance()).setBool(_kSyncOn, v);
    notifyListeners();
    if (v) pullSettings();
  }

  // ---------------- recent searches ----------------

  List<String> get recentSearches => _recent;
  List<String> _recent = [];

  Future<void> loadRecentSearches() async {
    _recent = (await SharedPreferences.getInstance()).getStringList('recentSearches') ?? [];
  }

  Future<void> addRecentSearch(String q) async {
    final t = q.trim();
    if (t.length < 2) return;
    _recent = [t, ..._recent.where((r) => r.toLowerCase() != t.toLowerCase())].take(12).toList();
    await (await SharedPreferences.getInstance()).setStringList('recentSearches', _recent);
    notifyListeners();
  }

  Future<void> removeRecentSearch(String q) async {
    _recent = q.isEmpty ? [] : _recent.where((r) => r != q).toList();
    await (await SharedPreferences.getInstance()).setStringList('recentSearches', _recent);
    notifyListeners();
  }

  /// For settings saved outside this class (SkipDB): refresh the UI
  /// and sync them to your other devices.
  void settingsChanged() => notifyListeners();

  // ---------------- per-show languages ----------------

  /// metaId -> {'a': audio code, 's': subtitle code or 'off'}, set when you
  /// change tracks while watching a show.
  Map<String, Map<String, String>> showLangs = {};

  String audioLangFor(String metaId) => showLangs[metaId]?['a'] ?? audioLang;
  String subtitleLangFor(String metaId) => showLangs[metaId]?['s'] ?? subtitleLang;

  PickPrefs pickPrefsFor(String metaId) => PickPrefs(
        maxHeight: maxHeight,
        avoidDolbyVisionOnly: avoidDvOnly,
        skipUncached: skipUncached,
        audioLang: audioLangFor(metaId),
        subtitleLang: subtitleLangFor(metaId),
      );

  Future<void> setShowLang(String metaId, {String? audio, String? subtitle}) async {
    final m = {...?showLangs[metaId]};
    if (audio != null) m['a'] = audio;
    if (subtitle != null) m['s'] = subtitle;
    showLangs[metaId] = m;
    await (await SharedPreferences.getInstance()).setString('showLangs', jsonEncode(showLangs));
    notifyListeners();
  }

  Future<void> clearShowLangs([String? metaId]) async {
    metaId == null ? showLangs.clear() : showLangs.remove(metaId);
    await (await SharedPreferences.getInstance()).setString('showLangs', jsonEncode(showLangs));
    notifyListeners();
  }

  // ---------------- sleep timer (lasts across episodes) ----------------

  DateTime? sleepAt;
  bool sleepAfterEpisode = false;
  bool get sleepTimerOn => sleepAt != null || sleepAfterEpisode;

  void setSleepTimer({Duration? after, bool endOfEpisode = false}) {
    sleepAt = after == null ? null : DateTime.now().add(after);
    sleepAfterEpisode = endOfEpisode;
    super.notifyListeners();
  }

  void clearSleepTimer() => setSleepTimer();

  // ---------------- not interested ----------------

  /// metaId -> name, hidden from catalogs and Surprise me.
  Map<String, String> hiddenTitles = {};

  Future<void> setHidden(String metaId, String name, bool hidden) async {
    hidden ? hiddenTitles[metaId] = name : hiddenTitles.remove(metaId);
    await (await SharedPreferences.getInstance()).setString('hiddenTitles', jsonEncode(hiddenTitles));
    notifyListeners();
  }

  // ---------------- catch-up prompt ----------------

  /// Shows where you said "don't ask" about marking earlier episodes.
  Set<String> catchupDeclined = {};

  Future<void> declineCatchup(String metaId) async {
    catchupDeclined.add(metaId);
    await (await SharedPreferences.getInstance()).setStringList('catchupDeclined', catchupDeclined.toList());
  }

  // ---------------- poster badges & library info ----------------

  Set<String> libraryIds = {};
  /// Library shows you've marked Completed (they get their own badge).
  Set<String> completedIds = {};
  /// metaId -> 0..1 for something you're partway through.
  Map<String, double> progressByTitle = {};
  /// Movies you've finished (and shows with any finished episode).
  Set<String> watchedTitles = {};
  /// metaId -> when you last watched any of it.
  Map<String, DateTime> lastWatched = {};
  bool _badgesLoading = false, _badgesAgain = false;

  Future<void> refreshBadges() async {
    final t = tracker;
    if (t == null) return;
    if (_badgesLoading) {
      _badgesAgain = true; // something changed since: look again after
      return;
    }
    _badgesLoading = true;
    _badgesAgain = false;
    final who = profileId;
    try {
      final r = await Future.wait([
        t.library().catchError((_) => <Map<String, dynamic>>[]),
        t.continueWatchingAll().catchError((_) => <Map<String, dynamic>>[]),
        t.lastWatchedTitles().catchError((_) => <Map<String, dynamic>>[]),
      ]);
      if (who != profileId) {
        _badgesAgain = true; // switched profiles meanwhile
        return;
      }
      libraryIds = {for (final e in r[0]) '${e['meta_id']}'};
      completedIds = {for (final e in r[0]) if (e['status'] == 'completed') '${e['meta_id']}'};
      final progress = <String, double>{};
      final last = <String, DateTime>{};
      void seen(String id, dynamic when) {
        final d = DateTime.tryParse('$when');
        if (d != null && (last[id] == null || d.isAfter(last[id]!))) last[id] = d;
      }

      for (final p in r[1]) {
        final id = '${p['meta_id']}';
        progress.putIfAbsent(id, () => (((p['percent'] as num?) ?? 0) / 100).toDouble());
        seen(id, p['updated_at']);
      }
      final watched = <String>{};
      for (final h in r[2]) {
        final id = '${h['meta_id']}';
        if (h['type'] == 'movie') watched.add(id);
        seen(id, h['watched_at']);
      }
      progressByTitle = progress;
      watchedTitles = watched;
      lastWatched = last;
      badgeVersion++;
      super.notifyListeners();
    } finally {
      _badgesLoading = false;
      if (_badgesAgain) unawaited(refreshBadges());
    }
  }

  int badgeVersion = 0;

  // ---------------- your own lists ----------------

  /// This profile's lists (names and counts; titles load when shown).
  List<UserList> lists = const [];
  bool get hasLists => tracker != null && trackerFeatures.contains('lists');

  /// TV channels (not on kids profiles: channels aren't filtered for them).
  bool get hasChannels => tracker != null && trackerFeatures.contains('channels') && !kidsMode;

  Future<void> refreshLists() async {
    if (!hasLists) return;
    final who = profileId;
    try {
      final got = await tracker!.lists();
      if (who != profileId) return; // switched meanwhile
      lists = [for (final l in got) UserList.fromJson(l)];
      super.notifyListeners();
    } catch (_) {} // keep the ones we know
  }

  // ---------------- remembered UI state ----------------

  int lastTab = 0;
  String librarySort = 'added';

  Future<void> saveLastTab(int i) async {
    lastTab = i;
    (await SharedPreferences.getInstance()).setInt('tabIndex', i);
  }

  Future<void> setLibrarySort(String v) async {
    librarySort = v;
    await _saveForProfile('librarySort', v);
    super.notifyListeners();
  }

  // ---------------- TMDB (optional) ----------------

  String tmdbKey = '';

  Future<void> setTmdbKey(String v) async {
    tmdbKey = v.trim();
    (await SharedPreferences.getInstance()).setString('tmdbKey', tmdbKey);
    notifyListeners();
  }

  // ---------------- Debrid accounts ----------------

  /// Only used to show your plan and when it runs out (your streams use the
  /// keys in AIOStreams).
  String torboxKey = '';
  String realdebridKey = '';

  Future<void> setDebridKey(String service, String v) async {
    final key = v.trim();
    if (service == 'torbox') {
      torboxKey = key;
    } else {
      realdebridKey = key;
    }
    (await SharedPreferences.getInstance()).setString(service == 'torbox' ? 'torboxKey' : 'realdebridKey', key);
    notifyListeners();
  }

  /// New Episodes you cleared: show id (or "*" for all) → when. Episodes that
  /// came out before then stay off Home; newer ones still show up.
  Map<String, DateTime> newEpsCleared = {};

  bool newEpisodeCleared(String metaId, DateTime released) {
    final all = newEpsCleared['*'], show = newEpsCleared[metaId];
    return (all != null && !released.isAfter(all)) || (show != null && !released.isAfter(show));
  }

  Future<void> clearNewEpisodes([String? metaId]) async {
    final now = DateTime.now();
    final old = now.subtract(const Duration(days: 30));
    newEpsCleared = {
      // A clear-all covers every show; old entries no longer matter
      // (New Episodes only looks back two weeks).
      for (final e in newEpsCleared.entries)
        if (metaId != null && e.value.isAfter(old)) e.key: e.value,
      metaId ?? '*': now,
    };
    (await SharedPreferences.getInstance()).setString(
        'newEpsCleared', jsonEncode({for (final e in newEpsCleared.entries) e.key: e.value.toUtc().toIso8601String()}));
    notifyListeners();
  }

  /// Decode video with the device's chip (this device only). Some TV sticks
  /// give garbled pictures with some files; software decoding fixes that.
  bool hardwareDecoding = true;

  /// Releases whose picture this device can't decode properly (this device
  /// only): picked last.
  Set<String> badReleases = {};

  Future<void> markBadRelease(String key) async {
    badReleases = {...badReleases, key};
    (await SharedPreferences.getInstance()).setStringList('badReleases', badReleases.toList());
    notifyListeners();
  }

  Future<void> clearBadReleases() async {
    badReleases = {};
    (await SharedPreferences.getInstance()).remove('badReleases');
    notifyListeners();
  }

  Future<void> setHardwareDecoding(bool v) async {
    hardwareDecoding = v;
    await _saveForProfile('hardwareDecoding', v);
    notifyListeners();
  }

  /// Debrid services whose streams you don't want offered ("rd", "tb", ...).
  Set<String> hiddenDebrid = {};

  /// Services whose account has run out (from the debrid check); their
  /// streams are hidden too.
  Set<String> expiredDebrid = {};

  Future<void> setDebridHidden(String service, bool hidden) async {
    hiddenDebrid = {...hiddenDebrid};
    hidden ? hiddenDebrid.add(service) : hiddenDebrid.remove(service);
    (await SharedPreferences.getInstance()).setString('hiddenDebrid', jsonEncode(hiddenDebrid.toList()));
    notifyListeners();
  }

  void setExpiredDebrid(Set<String> services) {
    if (services.length == expiredDebrid.length && services.containsAll(expiredDebrid)) return;
    expiredDebrid = services;
    notifyListeners();
  }

  Set<String> get streamServicesHidden => {...hiddenDebrid, ...expiredDebrid};

  // ---------------- Filler ----------------

  /// Leave out anime filler episodes (Anime Filler List) in Next Up and when
  /// moving on to the next episode.
  bool skipFiller = false;

  Future<void> setSkipFiller(bool v) async {
    skipFiller = v;
    (await SharedPreferences.getInstance()).setBool('skipFiller', v);
    notifyListeners();
  }

  // ---------------- Still watching? ----------------

  /// Ask "Still watching?" instead of playing the next episode after this
  /// many episodes in a row with no key, click, touch or remote press.
  /// 0 = never ask.
  int stillWatchingAfter = 2;

  Future<void> setStillWatchingAfter(int v) async {
    stillWatchingAfter = v;
    (await SharedPreferences.getInstance()).setInt('stillWatchingAfter', v);
    notifyListeners();
  }

  // ---------------- Next episode ready on TorBox ----------------

  /// While you watch, if the next episode's stream isn't cached, your server
  /// has TorBox start downloading it so it plays right away.
  bool readyNextOnTorbox = true;

  Future<void> setReadyNextOnTorbox(bool v) async {
    readyNextOnTorbox = v;
    (await SharedPreferences.getInstance()).setBool('readyNextOnTorbox', v);
    notifyListeners();
  }

  // ---------------- Upscaling (Windows, this device only) ----------------

  /// When the Anime4K upscaler turns on by itself: 'off', 'anime' (anime and
  /// animation) or 'all'.
  String upscaleWhen = 'anime';

  /// Anime4K preset: 'A' (most anime), 'B' (softer), 'C' (cleans up
  /// low-resolution or noisy video).
  String upscaleMode = 'A';

  Future<void> setUpscale({String? when, String? mode}) async {
    if (when != null) {
      upscaleWhen = when;
      await _saveForProfile('upscaleWhen', when);
    }
    if (mode != null) {
      upscaleMode = mode;
      await _saveForProfile('upscaleMode', mode);
    }
    notifyListeners();
  }

  // ---------------- Frame rate matching (TV, this device only) ----------------

  /// Ask the TV to switch to the video's frame rate (24 Hz for movies...).
  bool matchFrameRate = true;

  Future<void> setMatchFrameRate(bool v) async {
    matchFrameRate = v;
    await _saveForProfile('matchFrameRate', v);
    notifyListeners();
  }

  // ---------------- Player progress bar ----------------

  /// Bright colours that stand out against the grey bar and the picture.
  static const seekBarColors = [
    0xFFF2B33D, // amber (the app's own colour)
    0xFF8B5CF6, // purple
    0xFFFF1744, // red
    0xFF2979FF, // blue
    0xFF00E676, // green
    0xFFFFC400, // yellow
    0xFFFF6D00, // orange
    0xFFFFFFFF, // white
  ];
  int seekBarColor = seekBarColors.first;

  Future<void> setSeekBarColor(int v) async {
    seekBarColor = v;
    (await SharedPreferences.getInstance()).setInt('seekBarColor', v);
    notifyListeners();
  }

  // ---------------- Ratings on posters ----------------

  /// OMDb key: your server uses it to look up IMDb and Rotten Tomatoes scores.
  String omdbKey = '';
  /// MDBList key (preferred over OMDb: it has Rotten Tomatoes for shows too).
  String mdblistKey = '';
  bool posterRatings = true;

  Future<void> setMdblistKey(String v) async {
    mdblistKey = v.trim();
    (await SharedPreferences.getInstance()).setString('mdblistKey', mdblistKey);
    notifyListeners();
  }

  Future<void> setOmdbKey(String v) async {
    omdbKey = v.trim();
    (await SharedPreferences.getInstance()).setString('omdbKey', omdbKey);
    notifyListeners();
  }

  Future<void> setPosterRatings(bool v) async {
    posterRatings = v;
    (await SharedPreferences.getInstance()).setBool('posterRatings', v);
    notifyListeners();
  }

  /// Ratings badges are on and the server can provide them (AniList scores
  /// for anime work without a key).
  bool get ratingsReady =>
      posterRatings && trackerUrl.isNotEmpty && trackerToken.isNotEmpty && trackerFeatures.contains('ratings');

  /// Netflix-style muted trailers behind title pages (off by default).
  bool bgTrailers = false;

  Future<void> setBgTrailers(bool v) async {
    bgTrailers = v;
    (await SharedPreferences.getInstance()).setBool('bgTrailers', v);
    notifyListeners();
  }

  // ---------------- profiles ----------------

  /// Profiles on your tracker (cached so the picker works right away).
  List<Profile> profiles = [];
  /// Who's watching on this device.
  int profileId = 1;
  bool askWhoOnStart = true;
  /// Set after switching to a profile with no saved settings yet; the UI
  /// asks whether to start fresh or copy this device's addons.
  bool newProfileNeedsSettings = false;

  Profile? get activeProfile => profiles.where((p) => p.id == profileId).firstOrNull;

  /// Fetch the profile list. Older trackers without profiles leave it empty.
  Future<void> refreshProfiles() async {
    final t = tracker;
    if (t == null) return;
    try {
      final before = trackerFeatures.contains('addon-proxy');
      final hadLists = hasLists;
      trackerFeatures = await t.features();
      if (!hadLists && hasLists) unawaited(refreshLists());
      // First connection on this device: addons tried before the server
      // said it can fetch them get another go through it.
      if (!before && trackerFeatures.contains('addon-proxy') && (addonErrors.isNotEmpty || manifests.isEmpty)) {
        unawaited(reloadAddons());
      }
      if (trackerFeatures.contains('wake')) _rememberWakeInfo(t);
      if (trackerFeatures.contains('public-url') && !isFriendLogin) {
        try {
          publicUrl = '${(await t.serverInfo())?['public_url'] ?? ''}';
        } catch (_) {}
      }
      (await SharedPreferences.getInstance()).setStringList('trackerFeatures', trackerFeatures);
    } catch (_) {}
    List<Map<String, dynamic>> list;
    try {
      list = await t.profiles();
    } catch (_) {
      return;
    }
    if (list.isEmpty) return;
    if (isFriendLogin) {
      publicUrl = '${list.first['public_url'] ?? ''}';
      unawaited(_moveToPublicUrl());
    }
    profiles = [for (final u in list) Profile.fromJson(u)];
    (await SharedPreferences.getInstance())
        .setString('profileList', jsonEncode(profiles.map((p) => p.toJson()).toList()));
    // This device's profile got a PIN somewhere else: ask who's watching.
    final active = activeProfile;
    lockedOut = active != null && !isUnlocked(active);
    if (activeProfile == null) {
      // This device's profile was removed: back to the main one.
      await switchProfile(profiles.first);
      return;
    }
    super.notifyListeners();
  }

  /// This device joined someone else's server with an invite: it only sees
  /// its own profile and can't manage the server.
  bool get isFriendLogin => trackerToken.startsWith('spf_');

  /// Joins a friend's server from an invite link (http://host:port/join/CODE),
  /// or a bare code for the server already entered. Returns the profile name.
  Future<String> joinWithInvite(String invite) async {
    var text = invite.trim();
    String base;
    String code;
    final m = RegExp(r'^(?:(https?)://)?([^/\s]+)/join/([A-Za-z0-9-]{6,40})/?$').firstMatch(text);
    if (m != null) {
      base = '${m.group(1) ?? 'http'}://${m.group(2)}';
      code = m.group(3)!;
    } else if (RegExp(r'^[A-Za-z0-9-]{6,40}$').hasMatch(text) && trackerUrl.isNotEmpty) {
      base = trackerUrl;
      code = text;
    } else {
      throw Exception('Paste the whole invite link, like http://100.x.x.x:8090/join/ABCD-EFGH-JKMN');
    }
    final r = await TrackerClient.join(base, code);
    final profile = Profile.fromJson(Map<String, dynamic>.from(r['profile'] as Map));
    final prefs = await SharedPreferences.getInstance();
    profileId = profile.id;
    await prefs.setInt('profileId', profileId);
    _loadProfileDeviceSettings(prefs);
    await prefs.remove(_kSyncAt);
    await prefs.remove(_kSyncData);
    _lastPushed = null;
    profiles = [profile];
    await saveTracker(base, '${r['token']}');
    await reloadAddons();
    return profile.name;
  }

  /// The server's public address (Tailscale Funnel), if the owner set one.
  /// Invites use it, and friends' apps move to it by themselves so they
  /// don't need Tailscale.
  String publicUrl = '';
  bool _movingUrl = false;

  Future<void> setPublicUrl(String url) async {
    publicUrl = await tracker!.setPublicUrl(url.trim());
    notifyListeners();
  }

  Future<void> _moveToPublicUrl() async {
    final url = publicUrl, token = trackerToken;
    if (url.isEmpty || url == trackerUrl || _movingUrl) return;
    _movingUrl = true;
    try {
      // Only once it really answers from here (and keeps this login).
      await TrackerClient(url, token, profileId: profileId).profiles();
      await saveTracker(url, token);
    } catch (_) {
      // Not reachable from this device: keep the address that works.
    } finally {
      _movingUrl = false;
    }
  }

  /// A new invite link for [p] to send to a friend, and when it runs out.
  /// [address] overrides the server address in the link.
  Future<(String, DateTime?)> inviteLink(Profile p, {String? address}) async {
    final r = await tracker!.inviteProfile(p.id);
    await refreshProfiles();
    final base = (address ?? (publicUrl.isNotEmpty ? publicUrl : trackerUrl)).trim().replaceFirst(RegExp(r'/+$'), '');
    return ('$base/join/${r['code']}', DateTime.tryParse('${r['expires_at'] ?? ''}')?.toLocal());
  }

  /// Friends only get streams that play instantly (cached), unless the main
  /// profile turned on "Can see uncached streams" for them.
  bool get cachedOnly =>
      (isFriendLogin || (activeProfile?.isFriend ?? false)) && !(activeProfile?.seesUncached ?? false);

  /// The home's profiles: the ones "Who's watching?" and the profile menu
  /// offer. Friends' profiles live under Settings › Profiles › Friends.
  List<Profile> get homeProfiles => isFriendLogin
      ? profiles
      : [for (final p in profiles) if (!p.isFriend || p.id == profileId) p];

  List<Profile> get friendProfiles => isFriendLogin ? const [] : [for (final p in profiles) if (p.isFriend) p];

  Future<void> setFriendProfile(Profile p, bool friend) async {
    await tracker!.setFriend(p.id, friend);
    await refreshProfiles();
  }

  DateTime? _friendProfileCheckedAt;

  /// On a friend's profile: picks up a change to "Can see uncached streams"
  /// before looking for streams (at most once a minute, never slow).
  Future<void> refreshFriendProfileIfStale() async {
    if (tracker == null || !(isFriendLogin || (activeProfile?.isFriend ?? false))) return;
    final now = DateTime.now();
    final last = _friendProfileCheckedAt;
    if (last != null && now.difference(last) < const Duration(minutes: 1)) return;
    _friendProfileCheckedAt = now;
    try {
      await refreshProfiles().timeout(const Duration(seconds: 4));
    } catch (_) {}
  }

  /// Lets a friend's profile see uncached streams (or not). Main profile only;
  /// false if the server is too old to keep it.
  Future<bool> setFriendUncached(Profile p, bool on) async {
    await tracker!.setFriendUncached(p.id, on);
    await refreshProfiles();
    return profiles.where((x) => x.id == p.id).firstOrNull?.seesUncached == on;
  }

  Future<void> removeFriendAccess(Profile p) async {
    await tracker!.removeFriendAccess(p.id);
    await refreshProfiles();
  }

  Future<Profile> addProfile(String name) async {
    final u = await tracker!.createProfile(name);
    await refreshProfiles();
    return Profile.fromJson(u);
  }

  Future<void> renameProfile(Profile p, String name) async {
    await tracker!.renameProfile(p.id, name);
    await refreshProfiles();
  }

  /// Deletes the profile and its history, library and settings.
  Future<void> deleteProfile(Profile p) async {
    await tracker!.deleteProfile(p.id);
    await refreshProfiles();
  }

  /// Switch who's watching: their history, library and settings.
  Future<void> switchProfile(Profile p) async {
    lockedOut = false;
    AddonClient.forgetKept();
    TrackerClient.forgetRecent();
    if (p.id == profileId && activeProfile != null) {
      notifyListeners();
      return;
    }
    // A setting changed a moment ago still belongs to the profile you're
    // leaving: send it first.
    if (_pushTimer?.isActive ?? false) {
      _pushTimer!.cancel();
      await pushSettings().timeout(const Duration(seconds: 4), onTimeout: () {});
    }
    profileId = p.id;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('profileId', profileId);
    _loadProfileDeviceSettings(prefs);
    await prefs.remove(_kSyncAt);
    await prefs.remove(_kSyncData);
    _lastPushed = null;
    _addonsAt = null;
    newProfileNeedsSettings = false;
    libraryIds = {};
    completedIds = {};
    progressByTitle = {};
    watchedTitles = {};
    lastWatched = {};
    lists = const [];
    super.notifyListeners(); // the last profile's rows go right away
    await pullSettings(forSwitch: true);
    bumpHistory();
    // Rows load again (kids profiles see fewer titles).
    await reloadAddons();
  }

  /// Kids profile on/off. Turning it off may need the main profile's PIN.
  Future<void> setKids(Profile p, bool kids, {String? level, String? mainPin}) async {
    await tracker!.setKids(p.id, kids: kids, level: level, mainPin: mainPin);
    await refreshProfiles();
    await reloadAddons();
  }

  /// Set, change or remove a profile's PIN; this device stays unlocked.
  Future<void> setPin(Profile p, String? pin, {String? currentPin}) async {
    final key = await tracker!.setPin(p.id, pin, currentPin: currentPin);
    await saveProfileKey(p.id, key);
    await refreshProfiles();
  }

  /// Check a PIN and remember the unlock on this device.
  Future<void> unlockProfile(Profile p, String pin) async {
    final key = await tracker!.unlock(p.id, pin);
    await saveProfileKey(p.id, key);
  }

  /// For a new profile: keep this device's addons and options, or start
  /// from scratch (no addons, no AniList).
  Future<void> setUpNewProfile({required bool copyThisDevice}) async {
    newProfileNeedsSettings = false;
    if (!copyThisDevice) {
      await applyRemoteSettings(const {}, null, true);
      await setAddons([]);
    } else {
      // Addons and options are copied; personal logins never are.
      final data = await exportSettings()
        ..remove(_kAniToken)
        ..remove(_kAniClient)
        ..remove(_kAniSync)
        ..remove('skipdbKey')
        ..remove('skipdbShare');
      await applyRemoteSettings(data, null, true);
    }
    await pushSettings(force: true);
    super.notifyListeners();
  }

  Future<void> setAskWhoOnStart(bool v) async {
    askWhoOnStart = v;
    (await SharedPreferences.getInstance()).setBool('askWhoOnStart', v);
    super.notifyListeners();
  }
}
