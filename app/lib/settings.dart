import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'addon_client.dart';
import 'downloads.dart';
import 'models.dart';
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
  Map<String, ReleaseMemory> releases = {};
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

  final AddonClient addons = AddonClient();
  final DownloadManager downloads = DownloadManager();
  List<Manifest> manifests = [];
  Map<String, String> addonErrors = {};
  bool loading = true;

  TrackerClient? get tracker => trackerUrl.isEmpty || trackerToken.isEmpty
      ? null
      : TrackerClient(trackerUrl, trackerToken);

  bool get isConfigured => addonUrls.isNotEmpty;

  /// Bumped whenever watch progress / library changes, so screens refresh.
  int historyVersion = 0;
  void bumpHistory() {
    historyVersion++;
    notifyListeners();
  }

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    trackerUrl = p.getString(_kTrackerUrl) ?? '';
    trackerToken = p.getString(_kTrackerToken) ?? '';
    addonUrls = List<String>.from(
        jsonDecode(p.getString(_kAddons) ?? '[]') as List<dynamic>);
    autoSkipIntro = p.getBool(_kAutoSkipIntro) ?? false;
    autoNextEpisode = p.getBool(_kAutoNext) ?? true;
    githubToken = p.getString(_kGithubToken) ?? '';
    autoCheckUpdates = p.getBool(_kAutoUpdate) ?? true;
    audioLang = p.getString(_kAudioLang) ?? '';
    subtitleLang = p.getString(_kSubLang) ?? '';
    autoPlayBest = p.getBool(_kAutoPlay) ?? true;
    volume = p.getDouble(_kVolume) ?? 70;
    normalizeAudio = p.getBool(_kNormalize) ?? false;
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
    maxHeight = p.getInt(_kMaxHeight) ?? 0;
    avoidDvOnly = p.getBool(_kAvoidDv) ?? true;
    skipUncached = p.getBool(_kSkipUncached) ?? true;
    await downloads.load(p.getString(_kDlFolder) ?? '');
    await reloadAddons();
  }

  Future<void> reloadAddons() async {
    loading = true;
    notifyListeners();
    final result = await addons.loadManifests(addonUrls);
    manifests = result.manifests;
    addonErrors = result.errors;
    loading = false;
    notifyListeners();
  }

  Future<void> saveTracker(String url, String token) async {
    trackerUrl = url.trim().replaceFirst(RegExp(r'/+$'), '');
    trackerToken = token.trim();
    final p = await SharedPreferences.getInstance();
    await p.setString(_kTrackerUrl, trackerUrl);
    await p.setString(_kTrackerToken, trackerToken);
    notifyListeners();
  }

  Future<void> setAddons(List<String> urls) async {
    addonUrls = urls;
    final p = await SharedPreferences.getInstance();
    await p.setString(_kAddons, jsonEncode(addonUrls));
    await reloadAddons();
  }

  Future<void> addAddon(String url) async {
    final normalized = AddonClient.normalizeUrl(url);
    if (addonUrls.contains(normalized)) return;
    await setAddons([...addonUrls, normalized]);
  }

  Future<void> removeAddon(String url) =>
      setAddons(addonUrls.where((u) => u != url).toList());

  Future<void> moveAddon(int from, int to) async {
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

  Future<void> setSubtitleLang(String v) async {
    subtitleLang = v;
    (await SharedPreferences.getInstance()).setString(_kSubLang, v);
    notifyListeners();
  }

  PickPrefs get pickPrefs => PickPrefs(
      maxHeight: maxHeight, avoidDolbyVisionOnly: avoidDvOnly, skipUncached: skipUncached);

  Future<void> setStreamPrefs({bool? autoPlay, int? maxH, bool? avoidDv, bool? skipUnc}) async {
    final p = await SharedPreferences.getInstance();
    if (autoPlay != null) await p.setBool(_kAutoPlay, autoPlayBest = autoPlay);
    if (maxH != null) await p.setInt(_kMaxHeight, maxHeight = maxH);
    if (avoidDv != null) await p.setBool(_kAvoidDv, avoidDvOnly = avoidDv);
    if (skipUnc != null) await p.setBool(_kSkipUncached, skipUncached = skipUnc);
    notifyListeners();
  }

  /// Saved quietly (no rebuild) since it changes while dragging the slider.
  Future<void> saveVolume(double v) async {
    volume = v;
    (await SharedPreferences.getInstance()).setDouble(_kVolume, v);
  }

  Future<void> setNormalizeAudio(bool v) async {
    normalizeAudio = v;
    (await SharedPreferences.getInstance()).setBool(_kNormalize, v);
    notifyListeners();
  }

  ReleaseMemory? releaseFor(String metaId) => releases[metaId];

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
        prefs: pickPrefs,
        prefer: releaseFor(meta.id),
        type: meta.type,
        meta: meta,
        episode: episode,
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
}
