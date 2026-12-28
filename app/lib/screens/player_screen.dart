import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart' show DragToMoveArea;

import '../channels.dart';
import '../debrid_wait.dart';
import '../desktop.dart';
import '../languages.dart';
import '../models.dart';
import '../settings.dart';
import '../skip_service.dart';
import '../stream_finder.dart';
import '../stream_picker.dart';
import '../sub_fonts.dart';
import '../sub_render.dart';
import '../tracker_client.dart';
import '../upscale.dart';
import '../upscale_sizer.dart';
import '../widgets/episode_panel.dart';
import '../filler.dart';
import '../app_log.dart';
import '../watch_sync.dart';
import '../device.dart';
import '../party.dart';
import '../party_logic.dart';
import '../remote.dart';
import '../widgets/seek_preview.dart';
import '../widgets/stream_info_panel.dart';
import '../widgets/tv_player_controls.dart';
import '../widgets/poster.dart';
import 'streams_screen.dart';
import 'tune_screen.dart';

class PlayerArgs {
  final String type;
  final String metaId;
  final String videoId;
  final MetaDetail? meta;
  final StreamItem stream;
  /// Other streams to fall back to, best first, if this one won't play.
  final List<StreamItem> alternatives;
  // For downloaded files played without the show's details.
  final String? displayTitle;
  final String? showName;
  final String? poster;
  final int? season;
  final int? episode;
  PlayerArgs({
    required this.type,
    required this.metaId,
    required this.videoId,
    required this.meta,
    required this.stream,
    this.alternatives = const [],
    this.displayTitle,
    this.showName,
    this.poster,
    this.season,
    this.episode,
    this.party,
    this.fullscreen = false,
    this.autoPlayed = false,
    this.fromStreamList = false,
    this.channel,
    this.startOver = false,
  });

  /// Watching a TV channel: joins what's on where it is now, moves on with
  /// the schedule, and saves nothing (no progress, history or AniList).
  final ChannelPlay? channel;

  /// "Start over" from a channel: this episode as usual, from its beginning.
  final bool startOver;

  /// Opened from this video's stream list (Cancel on the download screen
  /// goes back to it).
  final bool fromStreamList;

  /// Started by itself after the episode before (auto-play), not by you.
  final bool autoPlayed;

  /// Open straight into fullscreen (the episode before was fullscreen).
  final bool fullscreen;

  /// Watching together with others.
  final PartyClient? party;
}

/// The "Downloading on TorBox" card while an uncached stream downloads.
class _WaitView {
  final bool checking; // asking the link, nothing known yet
  final String service; // "TorBox"
  final String release;
  final double? fraction;
  final String line;
  final bool canTryAnother;
  const _WaitView({
    required this.checking,
    required this.service,
    required this.release,
    this.fraction,
    required this.line,
    required this.canTryAnother,
  });
}

/// What the floating buttons over the video should show right now.
class _Overlay {
  final String? skipLabel; // "Skip intro", "Skip recap", "Skip credits"
  final double? skipTo;
  final bool showNext;
  final String? toast;
  final String? failure; // set when no stream could be played
  final int? catchUp; // earlier unwatched episodes to offer marking
  final int? countdown; // Up Next seconds left
  final bool sleeping; // sleep timer paused playback
  final bool stillWatching; // "Still watching?" before the next episode
  final _WaitView? wait; // uncached stream: waiting for the debrid download
  const _Overlay({
    this.wait,
    this.skipLabel,
    this.skipTo,
    this.showNext = false,
    this.toast,
    this.failure,
    this.countdown,
    this.sleeping = false,
    this.stillWatching = false,
    this.catchUp,
  });
}

class PlayerScreen extends StatefulWidget {
  final PlayerArgs args;
  const PlayerScreen({super.key, required this.args});

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> implements RemoteTarget {
  late final AppState app;
  // A bigger read-ahead buffer rides out short network drops (TV sticks have
  // less memory, so less there).
  late final Player player = Player(
    configuration: PlayerConfiguration(
      bufferSize: Device.isTv ? 48 * 1024 * 1024 : (Device.android ? 64 : 128) * 1024 * 1024,
    ),
  );
  late final VideoController controller = VideoController(player,
      configuration: VideoControllerConfiguration(
          enableHardwareAcceleration: context.read<AppState>().hardwareDecoding));
  final _overlay = ValueNotifier<_Overlay>(const _Overlay());
  final List<StreamSubscription> _subs = [];
  Timer? _saveTimer;

  double _pos = 0, _dur = 0;
  bool _playing = false;
  Map<String, dynamic>? _resumeFrom;
  bool _resumeHandled = false;

  // Stream fallback
  late StreamItem _current = a.stream;
  late final List<StreamItem> _queue = a.alternatives
      .where((s) => !identical(s, a.stream) && s.url != a.stream.url)
      .toList();
  bool _started = false; // real video is playing (not stuck, not an error clip)
  Timer? _watchdog;
  Timer? _stallTimer;
  String? _failure;

  // Uncached streams: the debrid service downloads them first, and the
  // addon answers with a "still downloading" clip until it's done.
  _WaitView? _waitView;
  DownloadProgress? _waitProgress;
  DateTime? _waitStarted;
  Timer? _waitTimer;
  Timer? _progressTimer;
  bool _waitProbing = false;
  int _waitToken = 0; // bumped when a wait ends, so late answers are dropped
  /// Links already checked (they lead to the video, or couldn't be checked):
  /// opened straight away from then on.
  final Set<String> _checkedLinks = {};
  SkipTimes? _skips;
  bool _skipsRequested = false;

  /// Intro / credits from the playing file's chapters (read once per file).
  Map<String, Segment> _chapterSkips = const {};
  bool _chaptersRead = false;
  final Set<String> _autoSkipped = {};
  double? _markedIntroStart;
  bool _goingNext = false;
  // Up Next / preloading / sleep timer
  int? _countdown;
  Timer? _countdownTimer;
  bool _upNextCancelled = false;
  Future<List<StreamItem>>? _prefetch;
  bool _fading = false;
  bool _sleeping = false;

  /// "Still watching?": episodes in a row (across player pages) that played
  /// to the end and moved on by themselves with no key, click, touch or
  /// remote press.
  static int _untouchedRun = 0;
  /// Any key, click, touch, scroll or remote press while this player is open.
  bool _touched = false;
  DateTime? _lastInputAt; // the viewer's last key, click, touch or remote press
  bool _askingStill = false;

  /// Anime4K upscaling (Windows) on for this video.
  bool _upscaleOn = false;

  /// Puts the picture at screen size for upscaling, one careful step at a
  /// time, after the video has opened (see [UpscaleSizer]).
  late final UpscaleSizer _sizer = UpscaleSizer(
    setSize: (w, h) => controller.setSize(width: w, height: h),
    drawnSize: () {
      final r = controller.rect.value;
      if (r == null || r.width <= 0 || r.height <= 0) return null;
      return (w: r.width.round(), h: r.height.round());
    },
    isBusy: () => player.state.buffering || !_started,
    log: AppLog.add,
    onBigStart: () async => (await SharedPreferences.getInstance()).setBool(_kBigPending, true),
    onBigDone: () async => (await SharedPreferences.getInstance()).remove(_kBigPending),
  );

  /// Set while the picture switches to the upscaling size. Still set when the
  /// app starts again means the app closed during that switch.
  static const _kBigPending = 'upscaleBigPicturePending';
  bool _aniSynced = false;
  bool _audioPicked = false;
  bool _subsPicked = false;
  String? _toast;
  Timer? _toastTimer;

  PlayerArgs get a => widget.args;

  /// The TV channel being watched, if any.
  ChannelPlay? get _live => a.channel;
  ({String metaId, int? season, int? episode}) get _ids {
    final v = _currentVideo;
    if (v != null) return (metaId: a.metaId, season: v.season, episode: v.episode);
    final p = parseVideoId(a.videoId, a.type);
    return (metaId: a.metaId, season: a.season ?? p.season, episode: a.episode ?? p.episode);
  }

  Episode? get _currentVideo =>
      a.meta?.videos.where((v) => v.id == a.videoId).firstOrNull;

  /// This show's filler episodes (anime), when known.
  FillerInfo? _filler;

  Episode? get _nextVideo {
    if (_live != null) return null; // the channel's schedule decides
    final v = _currentVideo;
    final meta = a.meta;
    if (v == null || meta == null) return null;
    var next = meta.nextAfter(v.season ?? 1, v.episode ?? 0);
    // Skip filler (Settings > Playback).
    final f = _filler;
    if (app.skipFiller && f != null) {
      while (next != null && f.isFiller(meta, next)) {
        next = meta.nextAfter(next.season ?? 1, next.episode ?? 0);
      }
    }
    return next;
  }

  String get _title {
    if (a.displayTitle != null) return a.displayTitle!;
    final v = _currentVideo;
    final name = a.meta?.name ?? a.metaId;
    return v == null ? name : '$name  ${episodeLabel(v.season, v.episode)}  ${v.title}';
  }

  @override
  void initState() {
    super.initState();
    app = context.read<AppState>();
    RemoteTarget.current = this;
    // You started this one yourself: the "still watching" count starts over.
    if (!a.autoPlayed) _untouchedRun = 0;
    if (Device.isTv) {
      _overlay.addListener(_tvFocus);
      _partyUi.addListener(_tvFocus);
    }
    HardwareKeyboard.instance.addHandler(_onAnyKey);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onAnyPointer);
    _upscaleOn = _upscaleByDefault;
    if (_party != null) WidgetsBinding.instance.addPostFrameCallback((_) => _partyStartPolling());
    Fillers.of(app, a.meta).then((f) {
      if (mounted && f != null) setState(() => _filler = f);
    });
    if (a.fullscreen) {
      // Next episode: stay fullscreen. Wait for the player to be on screen.
      Future.delayed(const Duration(milliseconds: 350), () async {
        final v = _videoKey.currentState;
        if (mounted && v != null && !v.isFullscreen()) {
          unawaited(v.enterFullscreen());
          await Desktop.instance.enterVideoFullScreen();
        }
        await Desktop.instance.holdFullScreen(false);
      });
    }
    if (Device.touch) {
      // Phones: sideways and edge to edge while watching.
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      SystemChrome.setPreferredOrientations(
          [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    }

    _subs.add(player.stream.position.listen((p) {
      final before = _pos;
      _pos = p.inMilliseconds / 1000.0;
      // Watching together: a jump you made (seek bar, skip) goes to everyone.
      final now = DateTime.now();
      if (_party != null && _started && !_applyingParty && _lastPosAt != null &&
          now.difference(_lastPosAt!).inMilliseconds < 1500 && (_pos - before).abs() > 2.5) {
        if (_partyGuest) {
          _partyGuestTouched();
        } else {
          _partySend('seek');
        }
      }
      _lastPosAt = now;
      if (!_started && _pos > 1 && _dur >= 60) {
        _started = true;
        AppLog.add('Player: playing');
        _watchdog?.cancel();
        _errorGrace?.cancel();
        // This stream works: prefer the same release for this show's next episodes.
        if (a.type != 'movie' && _live == null) app.rememberRelease(a.metaId, _current);
        _maybeCatchUp();
        _matchFrameRate();
        // Upscaling's bigger picture waits for the video to be playing.
        _sizeForUpscale();
      }
      _onTick();
    }));
    _subs.add(player.stream.duration.listen((d) {
      _dur = d.inMilliseconds / 1000.0;
      if (!_started && _dur > 0) AppLog.add('Player: file opened, ${_dur.round()} s long');
      if (_waitView != null) return;
      // Debrid services answer broken links with a short "error" clip, and
      // links still downloading with a "try again later" one: see which.
      if (!_started && _dur > 0 && _dur < 60) {
        if (_canCheckLink(_current)) {
          AppLog.add('Player: got a ${_dur.round()} s clip, checking whether it\'s still downloading');
          _startWait(afterClip: true);
          return;
        }
        _failover('it was an error clip, not the episode');
        return;
      }
      _onDurationKnown();
    }));
    _subs.add(player.stream.buffering.listen((b) {
      _stallTimer?.cancel();
      _reconnectTimer?.cancel();
      if (_waitView != null) return;
      // Stuck mid-episode: first reopen the same stream where you are (the
      // link usually works again), then fall back to another one.
      if (b && _started && _reconnects < 2) {
        _reconnectTimer = Timer(const Duration(seconds: 10), _reopenSame);
      }
      if (b) _armStall();
    }));
    _subs.add(player.stream.playing.listen((p) {
      if (_playing && !p) _saveProgress();
      if (p && !_playing) _playSince = DateTime.now();
      _playing = p;
      // Leaving the app while playing shrinks it to a small window (phones).
      if (Device.touch) Device.setPipReady(p);
      if (_party != null) _partyPlayingChanged(p);
    }));
    _subs.add(player.stream.completed.listen((done) {
      if (!done || _waitView != null) return;
      if (_started) {
        _onCompleted();
      } else {
        _failover('it ended right away');
      }
    }));
    _subs.add(player.stream.error.listen((e) {
      final msg = '$e'.trim();
      _lastError = msg;
      AppLog.add('Player error: $msg  [${a.metaId} ${a.videoId} · ${a.stream.addonName} ${a.stream.name ?? ''}]');
      if (_waitView != null) return; // the clip before waiting; nothing is open now
      // An audio format the player can't decode (Dolby TrueHD): the picture
      // plays with no sound. Use another audio track or another stream.
      final dec = RegExp(r"decoder for codec '([\w-]+)'").firstMatch(msg);
      if (dec != null && _audioCodecNames.contains(dec.group(1)!.toLowerCase())) {
        _badAudioCodec(dec.group(1)!.toLowerCase());
        return;
      }
      if (_started) {
        final net = RegExp(r'tcp|ffurl|http|tls|connection|reset|timed out', caseSensitive: false).hasMatch(msg);
        _showToast(net ? 'Connection dropped, reconnecting...' : 'Playback error: $msg');
        return;
      }
      // mpv also reports errors for side things (a subtitle that didn't
      // load, a cover image...). Once the video has opened (we know its
      // length) those don't matter; real failures are caught by the
      // loading watchdog. Before that, give it a moment to recover.
      if (_dur > 0) return;
      _errorGrace ??= Timer(const Duration(seconds: 5), () {
        _errorGrace = null;
        if (!_started && _dur <= 0) {
          final short = msg.length > 90 ? '${msg.substring(0, 90)}…' : msg;
          _failover(short.isEmpty ? 'the server returned an error' : 'error: $short');
        }
      });
    }));
    _subs.add(player.stream.tracks.listen(_applyLanguagePrefs));
    // Styled/picture subtitles are drawn by mpv (libass), plain ones by the app.
    _subs.add(player.stream.track.listen((_) => _syncSubRenderer()));
    _subs.add(player.stream.tracks.listen((_) => _syncSubRenderer()));
    String? lastPicture;
    _subs.add(player.stream.videoParams.listen((p) {
      final picture = '${p.w}x${p.h} ${p.pixelformat} ${p.hwPixelformat ?? ''} ${p.gamma ?? ''}';
      if (p.w == null || picture == lastPicture) return;
      lastPicture = picture;
      AppLog.add('Player: picture $picture');
    }));
    if (Upscale.supported) {
      _subs.add(player.stream.videoParams.listen((_) => _sizeForUpscale()));
      // The picture can only be resized once the video is playing.
      _subs.add(player.stream.buffering.listen((b) {
        if (!b) _sizeForUpscale();
      }));
      _checkBigPictureCrash();
    }

    _saveTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_playing) _saveProgress();
    });

    if (_live != null) {
      _resumeHandled = true;
      _skipsRequested = true; // skipping ahead would run past the schedule
      final next = _live!.tuned.next;
      final when = next == null ? '' : TimeOfDay.fromDateTime(next.starts);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _showToast([
          _live!.channel.name,
          if (when is TimeOfDay) 'next: ${next!.show} at ${when.format(context)}',
        ].join('  ·  '), seconds: 6);
      });
    } else if (a.startOver) {
      _resumeHandled = true;
    }
    _loadResume();
    _setupNetwork()
        .then((_) => _setupAudio())
        .then((_) => _setupSubtitles())
        .then((_) => _setLanguageDefaults())
        .then((_) => _applyUpscale(quiet: true))
        .whenComplete(_openCurrent);
  }

  /// Start at your saved volume (before anything plays), then remember
  /// any change you make.
  /// If the connection to the video host drops, reconnect to the same link
  /// by itself instead of stopping.
  Future<void> _setupNetwork() async {
    await _setMpv('stream-lavf-o',
        'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=8');
    await _setMpv('network-timeout', '30');
    await _setMpv('demuxer-readahead-secs', Device.isTv ? '60' : '120');
  }

  Future<void> _setupAudio() async {
    try {
      await player.setVolume(app.volume.clamp(0, 100).toDouble());
    } catch (_) {}
    if (app.normalizeAudio) {
      try {
        final mpv = player.platform as NativePlayer;
        if (Platform.isAndroid) {
          // The Android engine has no normalizer. Dolby Digital carries its
          // own loud/quiet marks, which the decoder can follow.
          await mpv.setProperty('ad-lavc-ac3drc', '1');
        } else {
          // mpv's dynamic normalizer: evens out loud action and quiet dialogue.
          await mpv.setProperty('af', 'dynaudnorm=f=250:g=15:p=0.9:m=8');
        }
      } catch (_) {}
    }
    Timer? debounce;
    _subs.add(player.stream.volume.listen((v) {
      if (_fading) return; // sleep timer fade, not your choice
      debounce?.cancel();
      debounce = Timer(const Duration(milliseconds: 400), () => app.saveVolume(v));
    }));
  }

  /// mpv draws styled (ASS/SSA) and picture (PGS/DVD) subtitles itself with
  /// libass, keeping their fonts, sign placement and karaoke. Fonts inside
  /// the video load by themselves; Android gets a fallback font folder
  /// because libass can't see the system fonts there. Subtitles stay hidden
  /// in mpv until [_syncSubRenderer] sees a track that needs it.
  Future<void> _setupSubtitles() async {
    await _setMpv('sub-ass', 'yes');
    await _setMpv('embeddedfonts', 'yes');
    // Draw subtitles after the upscaling shaders, at screen size, so
    // Anime4K never blurs or sharpens them.
    await _setMpv('blend-subtitles', 'no');
    if (Device.android) {
      final f = await SubFonts.android();
      if (f != null) {
        await _setMpv('sub-fonts-dir', f.dir);
        await _setMpv('sub-font', f.family);
      }
    }
  }

  /// True while mpv draws the current subtitles (the app's own subtitle
  /// text is hidden then, so nothing shows twice).
  bool _mpvSubs = false;
  int _subRenderRun = 0;

  Future<void> _syncSubRenderer() async {
    final run = ++_subRenderRun;
    // Let mpv finish switching tracks before asking what's playing.
    await Future.delayed(const Duration(milliseconds: 120));
    if (!mounted || run != _subRenderRun) return;
    String codec = '';
    try {
      final native = player.platform;
      if (native is NativePlayer) {
        final sid = await native.getProperty('sid');
        if (sid.isNotEmpty && sid != 'no' && sid != 'false') {
          codec = await native.getProperty('current-tracks/sub/codec');
        }
      }
    } catch (_) {}
    if (!mounted || run != _subRenderRun) return;
    final want = mpvDrawsSubs(codec);
    if (want == _mpvSubs) return;
    _mpvSubs = want;
    await _setMpv('sub-visibility', want ? 'yes' : 'no');
    AppLog.add('Subtitles: ${want ? 'drawn by mpv' : 'drawn by the app'} (${codec.isEmpty ? 'off' : codec})');
    if (!mounted) return;
    setState(() {});
    _applySubStyle();
  }

  String get _audioPref => app.audioLangFor(a.metaId);
  String get _subPref => app.subtitleLangFor(a.metaId);

  static String? _codeOf(String? language, String? title) {
    for (final l in languages) {
      if (l.matches(language, title)) return l.code;
    }
    return null;
  }

  /// You changed tracks by hand: use the same languages for the rest of
  /// this show (also used when picking streams for its next episodes).
  void _rememberForShow({String? audio, String? subtitle}) {
    if (a.type == 'movie' || _live != null) return;
    final name = a.meta?.name ?? a.showName ?? 'this show';
    if (audio != null && audio != _audioPref) {
      app.setShowLang(a.metaId, audio: audio);
      _showToast('${languageByCode(audio)?.name ?? audio} audio will be used for the rest of $name');
    }
    if (subtitle != null && subtitle != _subPref) {
      app.setShowLang(a.metaId, subtitle: subtitle);
      _showToast(subtitle == 'off'
          ? 'Subtitles stay off for the rest of $name'
          : '${languageByCode(subtitle)?.name ?? subtitle} subtitles will be used for the rest of $name');
    }
  }

  /// mpv picks tracks in these languages by itself as each file loads.
  Future<void> _setLanguageDefaults() async {
    final audio = languageByCode(_audioPref);
    final sub = languageByCode(_subPref);
    String list(Language l) => [...l.codes, ...l.names].join(',');
    if (audio != null) await _setMpv('alang', list(audio));
    if (sub != null) await _setMpv('slang', list(sub));
    if (_subPref == 'off') await _setMpv('sid', 'no');
  }

  Timer? _reconnectTimer;
  int _reconnects = 0;

  void _reopenSame() {
    if (!mounted || _failure != null || !player.state.buffering) return;
    _reconnects++;
    if (_pos > 5) _resumeFrom = {'position': _pos};
    _resumeHandled = false;
    _audioPicked = false;
    _subsPicked = false;
    _pickedAudioId = _pickedSubId = null;
    _audioCount = _subCount = 0;
    _showToast('Reconnecting to the stream...');
    _openCurrent();
  }

  void _openCurrent() {
    _started = _partyWent = false;
    _dur = 0;
    _joined = false;
    // Chapters belong to one file: read the new one's.
    _chaptersRead = false;
    _chapterSkips = const {};
    _skips?.chapters = const {};
    _endWait();
    // Uncached: ask the link first, and wait for the download if it's going.
    if (_canCheckLink(_current) && StreamInfo.parse(_current).uncached) {
      _startWait();
      return;
    }
    _openMedia(_current.url!);
  }

  DateTime? _playSince; // since when it's been playing, or trying to

  /// The video is open but paused (watching together: everyone waits for the
  /// leader's Play), or Play was only just pressed. That isn't a stream that
  /// doesn't work, and the player keeps saying "loading" until it has played.
  bool get _heldOpen =>
      _dur >= 60 &&
      (!player.state.playing ||
          (_playSince != null && DateTime.now().difference(_playSince!) < const Duration(seconds: 15)));

  void _armStall() {
    _stallTimer?.cancel();
    _stallTimer = Timer(Duration(seconds: _started ? 45 : 30), () {
      if (_heldOpen) return _armStall();
      _failover(_lastError == null || _started
          ? 'it stopped loading'
          : 'it stopped loading: ${_lastError!.length > 90 ? '${_lastError!.substring(0, 90)}…' : _lastError}');
    });
  }

  void _armWatchdog() {
    _watchdog?.cancel();
    _watchdog = Timer(const Duration(seconds: 35), () {
      if (_started) return;
      if (_heldOpen) return _armWatchdog();
      _failover('it took too long to start');
    });
  }

  void _openMedia(String url) {
    _armWatchdog();
    // Steps are logged as they happen: after a crash, the last line in the
    // log file shows how far it got.
    AppLog.add('Player: opening ${a.metaId} ${a.videoId} · ${_current.addonName} · '
        '${(_current.filename ?? _current.name ?? '').replaceAll('\n', ' ')} '
        '[hardware decoding ${app.hardwareDecoding ? 'on' : 'off'}, '
        'upscaling ${_upscaleOn ? app.upscaleMode : 'off'}]');
    // Watching together: open it paused. The leader's Play starts it (a guest
    // who joins later is started by what everyone else is doing).
    player.open(Media(url, httpHeaders: _current.requestHeaders), play: !(_partyGuest || _partyWaitingStart));
  }

  // ---------------- waiting for uncached streams ----------------

  String get _waitService => debridServices[streamService(_current)] ?? 'your debrid service';

  /// A link worth asking before (or instead of) playing it. Never on
  /// friends' profiles that only get cached streams.
  bool _canCheckLink(StreamItem s) {
    final url = s.url;
    // Channels never wait for a download: they move on to something else.
    if (url == null || !url.startsWith('http') || app.cachedOnly || _live != null) return false;
    return !_checkedLinks.contains(url);
  }

  void _setWait({required bool checking}) {
    final p = _waitProgress;
    final svc = _waitService;
    String line;
    if (checking) {
      line = 'Checking whether $svc has it...';
    } else if (p != null) {
      line = p.summary;
    } else if (app.tracker == null || !app.trackerFeatures.contains('debrid-progress')) {
      line = 'It starts playing by itself once $svc has it.';
    } else {
      line = 'Waiting for $svc to start the download...';
    }
    _waitView = _WaitView(
      checking: checking,
      service: svc,
      release: (_current.filename ?? _current.label).replaceAll('\n', ' '),
      fraction: checking ? null : (p?.found == true ? p!.fraction : null),
      line: line,
      canTryAnother: _queue.isNotEmpty,
    );
    _onTick();
  }

  void _endWait() {
    _waitToken++;
    _waitTimer?.cancel();
    _progressTimer?.cancel();
    _progressTimer = null;
    _waitProbing = false;
    _waitProgress = null;
    if (_waitView != null) {
      _waitView = null;
      _onTick();
    }
  }

  /// Ask the link where it leads. [afterClip]: it just played a short clip.
  Future<void> _startWait({bool afterClip = false}) async {
    final s = _current;
    final token = ++_waitToken;
    _watchdog?.cancel();
    _stallTimer?.cancel();
    _errorGrace?.cancel();
    _errorGrace = null;
    _waitStarted = DateTime.now();
    _waitProgress = null;
    // The card first: it also keeps the clip's ending from counting as a failure.
    _setWait(checking: true);
    _waitProbing = true;
    if (afterClip) await player.stop();
    if (!mounted || token != _waitToken) return;
    final r = await probeStream(s.url!, headers: s.requestHeaders);
    if (!mounted || token != _waitToken) return;
    _waitProbing = false;
    _onProbe(r, s, first: true, afterClip: afterClip);
  }

  void _onProbe(ProbeResult r, StreamItem s, {bool first = false, bool afterClip = false}) {
    switch (r.kind) {
      case ProbeKind.downloading:
        if (first) AppLog.add('Player: $_waitService is still downloading it, waiting');
        _setWait(checking: false);
        _scheduleRecheck();
        if (_progressTimer == null) {
          _progressTimer = Timer.periodic(progressEvery, (_) => _pollProgress());
          _pollProgress();
        }
      case ProbeKind.ready:
        AppLog.add(first ? 'Player: the link leads to the video' : 'Player: download finished, playing');
        _checkedLinks.add(s.url!);
        final waited = !first;
        _endWait();
        if (waited) _showToast('$_waitService has it. Starting...');
        _openMedia(r.url ?? s.url!);
      case ProbeKind.failed:
        AppLog.add('Player: the link leads to an error clip (${r.reason})');
        _checkedLinks.add(s.url!);
        _endWait();
        _failover(r.reason ?? 'the addon answered with an error clip');
      case ProbeKind.unknown:
        if (!first) {
          _scheduleRecheck(); // a hiccup while waiting: ask again later
          return;
        }
        AppLog.add('Player: couldn\'t check the link (${r.reason}), playing it as usual');
        _checkedLinks.add(s.url!);
        _endWait();
        if (afterClip) {
          _failover('it was an error clip, not the episode');
        } else {
          _openMedia(s.url!);
        }
    }
  }

  void _scheduleRecheck() {
    final waited = DateTime.now().difference(_waitStarted ?? DateTime.now());
    if (waited >= maxDownloadWait) {
      _giveUpWaiting();
      return;
    }
    _waitTimer?.cancel();
    _waitTimer = Timer(nextCheckAfter(waited), _recheck);
  }

  Future<void> _recheck() async {
    if (!mounted || _waitView == null || _waitProbing) return;
    _waitTimer?.cancel();
    final s = _current;
    final token = _waitToken;
    _waitProbing = true;
    final r = await probeStream(s.url!, headers: s.requestHeaders, timeout: const Duration(seconds: 60));
    if (!mounted || token != _waitToken) return;
    _waitProbing = false;
    _onProbe(r, s);
  }

  /// TorBox's progress, from your server (it has the TorBox key).
  Future<void> _pollProgress() async {
    final t = app.tracker;
    if (t == null || !app.trackerFeatures.contains('debrid-progress') || _waitView == null) return;
    final s = _current;
    final svc = streamService(s);
    if (svc != null && svc != 'tb') return; // only TorBox can be read
    final token = _waitToken;
    try {
      final j = await t.debridProgress(hash: infoHashOf(s.url, infoHash: s.infoHash), file: s.filename);
      if (!mounted || token != _waitToken || _waitView == null || j == null) return;
      final p = DownloadProgress.fromJson(j);
      _waitProgress = p;
      _setWait(checking: _waitView!.checking);
      // Done on TorBox's side: ask the link now instead of at the next check.
      if (p.found && p.finished && !p.guessed) _recheck();
    } catch (_) {
      // No progress this time; the link is still asked on schedule.
    }
  }

  void _giveUpWaiting() {
    final svc = _waitService;
    AppLog.add('Player: gave up waiting for $svc after ${maxDownloadWait.inMinutes} min');
    _endWait();
    _failure = '$svc still hasn\'t finished downloading this after an hour. It keeps going in the '
        'background, so try it again later, or choose another stream.';
    _onTick();
  }

  /// Cancel on the download card: back to this video's stream list.
  /// The download carries on at the debrid service.
  void _cancelWait() {
    AppLog.add('Player: stopped waiting for the download');
    _endWait();
    final nav = Navigator.of(context);
    if (a.fromStreamList) {
      final self = ModalRoute.of(context);
      if (self != null) nav.popUntil((r) => r == self);
      nav.maybePop();
    } else {
      _chooseStream();
    }
  }

  Widget _waitCard(_WaitView w) {
    return Card(
      color: Colors.black87,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.cloud_download_outlined, color: Colors.white, size: 40),
            const SizedBox(height: 12),
            Text(w.checking ? 'Getting it from ${w.service}' : 'Downloading on ${w.service}',
                style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text(w.release,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white60, fontSize: 12)),
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(value: w.fraction, minHeight: 6),
            ),
            const SizedBox(height: 10),
            Text(w.line, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white)),
            if (!w.checking) ...[
              const SizedBox(height: 6),
              const Text('It starts playing by itself when it\'s ready.',
                  textAlign: TextAlign.center, style: TextStyle(color: Colors.white60, fontSize: 12)),
            ],
            const SizedBox(height: 16),
            Row(mainAxisSize: MainAxisSize.min, children: [
              if (w.canTryAnother) ...[
                TextButton(
                  onPressed: () => _failover('you chose another stream', manual: true),
                  child: const Text('Try another stream'),
                ),
                const SizedBox(width: 8),
              ],
              FilledButton(
                autofocus: true,
                focusNode: Device.isTv ? _cardFocus : null,
                onPressed: _cancelWait,
                child: const Text('Cancel'),
              ),
            ]),
          ]),
        ),
      ),
    );
  }

  /// Move on to the next stream in line, keeping your place.
  /// Last error mpv reported (shown when a stream is given up on).
  String? _lastError;
  Timer? _errorGrace;

  static const _audioCodecNames = {
    'truehd', 'mlp', 'dts', 'dca', 'eac3', 'ac3', 'aac', 'opus', 'flac', 'vorbis', 'mp3', 'alac', 'pcm_s16le', 'pcm_s24le',
  };
  bool _badAudio = false;

  static String _codecName(String c) => switch (c) {
        'truehd' || 'mlp' => 'Dolby TrueHD',
        'dts' || 'dca' => 'DTS',
        'eac3' => 'Dolby Digital Plus',
        'ac3' => 'Dolby Digital',
        _ => c.toUpperCase(),
      };

  void _badAudioCodec(String codec) {
    if (_badAudio || !mounted) return;
    _badAudio = true;
    final name = _codecName(codec);
    final all = player.state.tracks.audio.where((t) => t.id != 'auto' && t.id != 'no').toList();
    final cur = player.state.track.audio;
    bool bad(AudioTrack t) {
      final c = (t.codec ?? '').toLowerCase();
      return c.contains(codec) || (codec == 'truehd' && c.contains('mlp'));
    }
    final others = all.where((t) => t.id != cur.id && !bad(t)).toList();
    final sameLang = others.where((t) => cur.language == null || t.language == cur.language).toList();
    if (sameLang.isNotEmpty) {
      final t = sameLang.first;
      player.setAudioTrack(t);
      _showToast('$name audio can\'t play here, switched to the ${[t.language, t.codec].whereType<String>().join(' ')} track');
      return;
    }
    // Try streams without TrueHD first.
    if (codec == 'truehd' || codec == 'mlp') {
      final ok = _queue.where((s) => !StreamInfo.parse(s).trueHd).toList();
      final rest = _queue.where((s) => StreamInfo.parse(s).trueHd).toList();
      _queue
        ..clear()
        ..addAll([...ok, ...rest]);
    }
    if (_queue.isEmpty && others.isNotEmpty) {
      final t = others.first;
      player.setAudioTrack(t);
      _showToast('$name audio can\'t play here, switched to the ${[t.language, t.codec].whereType<String>().join(' ')} track');
      return;
    }
    _failover('its $name audio can\'t play here');
  }

  /// Cast button: carry on with this on a TV, from where you are.
  Future<void> _castFromPlayer(BuildContext ctx) async {
    // Paused here, so it doesn't play in two places.
    await player.pause();
    if (!ctx.mounted) return;
    final ids = _ids;
    final name = a.meta?.name ?? a.showName;
    await playOnAnotherDevice(ctx,
        type: a.type,
        metaId: ids.metaId,
        videoId: a.videoId,
        title: name == null
            ? 'Video'
            : (ids.episode != null ? '$name ${episodeLabel(ids.season, ids.episode)}' : name),
        poster: a.meta?.poster ?? a.poster,
        streams: [_current, ..._queue.where((s) => s != _current)],
        startAt: _pos);
  }

  /// This device can't show this release's picture properly: remember the
  /// release (this device only), push its other copies to the back and play
  /// the next stream.
  void _garbled() {
    final key = badReleaseKey(_current);
    if (key != null) {
      app.markBadRelease(key);
      final ok = _queue.where((s) => badReleaseKey(s) != key).toList();
      final rest = _queue.where((s) => badReleaseKey(s) == key).toList();
      _queue
        ..clear()
        ..addAll([...ok, ...rest]);
    }
    if (_queue.isNotEmpty) {
      _failover('its picture doesn\'t show properly on this device', manual: true);
    } else {
      _chooseStream();
    }
  }

  void _failover(String reason, {bool manual = false}) {
    if (!mounted || _failure != null) return;
    AppLog.add('Trying another stream${manual ? ' (asked)' : ''}: $reason');
    _endWait();
    _errorGrace?.cancel();
    _errorGrace = null;
    _lastError = null;
    _watchdog?.cancel();
    _errorGrace?.cancel();
    _stallTimer?.cancel();
    _reconnectTimer?.cancel();
    if (_queue.isEmpty && _live != null && _live!.failures < 3) {
      _somethingElse(reason);
      return;
    }
    if (_queue.isEmpty) {
      _failure = manual
          ? 'There are no other streams to try.'
          : 'Couldn\'t play this video: $reason, and there are no other streams left to try.';
      player.pause();
      _onTick();
      return;
    }
    if (_started && _pos > 5) _resumeFrom = {'position': _pos};
    _resumeHandled = _live != null; // a channel goes to its own spot
    _audioPicked = false;
    _subsPicked = false;
    _pickedAudioId = _pickedSubId = null;
    _audioCount = _subCount = 0;
    _badAudio = false;
    _reconnects = 0;
    _reconnectTimer?.cancel();
    _current = _queue.removeAt(0);
    _showToast(manual
        ? 'Switching to another stream...'
        : 'That stream didn\'t work ($reason). Trying another...');
    _openCurrent();
  }

  void _changeVolume(double step) {
    final v = (player.state.volume + step).clamp(0.0, 100.0);
    player.setVolume(v);
    _showToast('Volume ${v.round()}%');
  }

  // ---------------- speed, delays, subtitle look ----------------

  final _videoKey = GlobalKey<VideoState>();
  double _subDelay = 0, _audioDelay = 0;
  static const _speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];

  // Your look settings are for plain subtitles; styled and picture ones are
  // drawn by mpv with their own look (see _syncSubRenderer).
  SubtitleViewConfiguration _subConfig() => SubtitleViewConfiguration(
        visible: !_mpvSubs,
        style: TextStyle(
          height: 1.4,
          fontSize: app.subFontSize,
          color: Colors.white,
          backgroundColor: app.subBackground ? const Color(0xaa000000) : Colors.transparent,
          shadows: app.subBackground
              ? null
              : const [
                  Shadow(blurRadius: 4, color: Colors.black),
                  Shadow(blurRadius: 8, color: Colors.black),
                ],
        ),
        padding: EdgeInsets.fromLTRB(16, 0, 16, app.subBottom),
      );

  void _applySubStyle() => _videoKey.currentState?.update(subtitleViewConfiguration: _subConfig());

  Future<void> _setMpv(String prop, String value) async {
    try {
      await (player.platform as NativePlayer).setProperty(prop, value);
    } catch (_) {}
  }

  void _nudgeSubDelay(double by) {
    _subDelay = double.parse((_subDelay + by).toStringAsFixed(2));
    _setMpv('sub-delay', '$_subDelay');
    _showToast('Subtitle delay ${_subDelay >= 0 ? '+' : ''}${_subDelay.toStringAsFixed(1)} s');
  }

  void _nudgeAudioDelay(double by) {
    _audioDelay = double.parse((_audioDelay + by).toStringAsFixed(2));
    _setMpv('audio-delay', '$_audioDelay');
    _showToast('Audio delay ${_audioDelay >= 0 ? '+' : ''}${_audioDelay.toStringAsFixed(1)} s');
  }

  void _stepSpeed(int dir) {
    final cur = player.state.rate;
    var i = _speeds.indexWhere((s) => (s - cur).abs() < 0.01);
    if (i < 0) i = _speeds.indexOf(1.0);
    final next = _speeds[(i + dir).clamp(0, _speeds.length - 1)];
    player.setRate(next);
    _showToast('Speed ${next}x');
  }

  Future<void> _showPlaybackSettings(BuildContext ctx) async {
    await showDialog<void>(
      context: ctx,
      builder: (dctx) => StatefulBuilder(builder: (dctx, setLocal) {
        Widget delayRow(String label, double value, void Function(double) nudge, VoidCallback reset) =>
            Row(children: [
              Expanded(child: Text(label)),
              IconButton(
                  onPressed: () => setLocal(() => nudge(-0.1)), icon: const Icon(Icons.remove)),
              SizedBox(
                width: 64,
                child: Text('${value >= 0 ? '+' : ''}${value.toStringAsFixed(1)} s',
                    textAlign: TextAlign.center),
              ),
              IconButton(onPressed: () => setLocal(() => nudge(0.1)), icon: const Icon(Icons.add)),
              TextButton(onPressed: () => setLocal(reset), child: const Text('Reset')),
            ]);
        return AlertDialog(
          title: const Text('Playback'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Speed', style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final sp in _speeds)
                    ChoiceChip(
                      label: Text('${sp}x'),
                      selected: (player.state.rate - sp).abs() < 0.01,
                      onSelected: (_) => setLocal(() => player.setRate(sp)),
                    ),
                ]),
                if (Upscale.supported) ...[
                  const Divider(height: 32),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Anime upscaling (U)',
                        style: TextStyle(fontWeight: FontWeight.bold)),
                    subtitle: Text(app.hardwareDecoding
                        ? 'Anime4K sharpens line art and upscales to your screen on the graphics card. '
                            'For this video; Settings > Playback sets when it turns on by itself.'
                        : 'Needs hardware decoding (Settings > Playback)'),
                    value: _upscaleOn,
                    onChanged: app.hardwareDecoding ? (_) => setLocal(_toggleUpscale) : null,
                  ),
                  if (_upscaleOn)
                    Wrap(spacing: 6, runSpacing: 6, children: [
                      for (final m in Upscale.presets.keys)
                        ChoiceChip(
                          label: Text(Upscale.presetNames[m]!),
                          selected: app.upscaleMode == m,
                          onSelected: (_) async {
                            await app.setUpscale(mode: m);
                            await _applyUpscale();
                            setLocal(() {});
                          },
                        ),
                    ]),
                ],
                const Divider(height: 32),
                const Text('Subtitles', style: TextStyle(fontWeight: FontWeight.bold)),
                Row(children: [
                  const SizedBox(width: 90, child: Text('Size')),
                  Expanded(
                    child: Slider(
                      min: 16,
                      max: 64,
                      divisions: 24,
                      value: app.subFontSize.clamp(16, 64).toDouble(),
                      label: app.subFontSize.round().toString(),
                      onChanged: (v) => setLocal(() {
                        app.saveSubtitleStyle(size: v);
                        _applySubStyle();
                      }),
                    ),
                  ),
                ]),
                Row(children: [
                  const SizedBox(width: 90, child: Text('Height')),
                  Expanded(
                    child: Slider(
                      min: 0,
                      max: 300,
                      divisions: 30,
                      value: app.subBottom.clamp(0, 300).toDouble(),
                      onChanged: (v) => setLocal(() {
                        app.saveSubtitleStyle(bottom: v);
                        _applySubStyle();
                      }),
                    ),
                  ),
                ]),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Dark box behind subtitles'),
                  value: app.subBackground,
                  onChanged: (v) => setLocal(() {
                    app.saveSubtitleStyle(background: v);
                    _applySubStyle();
                  }),
                ),
                const Divider(height: 32),
                const Text('Out of sync?', style: TextStyle(fontWeight: FontWeight.bold)),
                delayRow('Subtitles (Z / X)', _subDelay, _nudgeSubDelay, () {
                  _subDelay = 0;
                  _setMpv('sub-delay', '0');
                }),
                delayRow('Audio', _audioDelay, _nudgeAudioDelay, () {
                  _audioDelay = 0;
                  _setMpv('audio-delay', '0');
                }),
                const SizedBox(height: 8),
                Text('Use + if subtitles or sound come too early, - if too late. Speed: [ and ].',
                    style: Theme.of(dctx).textTheme.bodySmall),
              ]),
            ),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(dctx), child: const Text('Done'))],
        );
      }),
    );
  }

  // ---------------- mini player ----------------

  bool _mini = false;
  bool _miniHover = false;

  Future<void> _enterMini() async {
    // Leave media_kit's fullscreen page first if we're on it.
    final self = ModalRoute.of(context);
    if (self != null) Navigator.of(context).popUntil((r) => r == self);
    if (!mounted) return;
    setState(() => _mini = true); // the full-size buttons don't fit the small window
    await Desktop.instance.enterMini();
  }

  Future<void> _exitMini() async {
    await Desktop.instance.exitMini();
    if (mounted) setState(() => _mini = false);
  }

  Widget _miniView() {
    Widget btn(IconData icon, String tip, VoidCallback onTap) => IconButton(
          tooltip: tip,
          onPressed: onTap,
          icon: Icon(icon, color: Colors.white),
          style: IconButton.styleFrom(backgroundColor: Colors.black54),
        );
    return Scaffold(
      backgroundColor: Colors.black,
      body: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.space): () => player.playOrPause(),
          const SingleActivator(LogicalKeyboardKey.escape): _exitMini,
        },
        child: Focus(
          autofocus: true,
          child: MouseRegion(
            onEnter: (_) => setState(() => _miniHover = true),
            onExit: (_) => setState(() => _miniHover = false),
            child: Stack(children: [
              Positioned.fill(
                child: Video(
                  controller: controller,
                  controls: NoVideoControls,
                  subtitleViewConfiguration: _subConfig(),
                ),
              ),
              // Drag anywhere to move the little window; double-click to go big.
              Positioned.fill(
                child: GestureDetector(
                  onDoubleTap: _exitMini,
                  child: const DragToMoveArea(child: SizedBox.expand()),
                ),
              ),
              Positioned.fill(child: _floatingButtons()),
              if (_miniHover) ...[
                Positioned(
                  top: 6,
                  right: 6,
                  child: Row(children: [
                    btn(Icons.open_in_full, 'Back to full size', _exitMini),
                    const SizedBox(width: 4),
                    btn(Icons.close, 'Stop watching', () async {
                      await _exitMini();
                      if (mounted) Navigator.of(context).maybePop();
                    }),
                  ]),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 8,
                  child: Center(
                    child: StreamBuilder<bool>(
                      stream: player.stream.playing,
                      initialData: player.state.playing,
                      builder: (context, snap) => btn(
                          snap.data == true ? Icons.pause : Icons.play_arrow,
                          'Play / pause',
                          () => player.playOrPause()),
                    ),
                  ),
                ),
              ],
            ]),
          ),
        ),
      ),
    );
  }

  SubtitleTrack? _lastSubtitle;

  /// C key: subtitles off, or back on (the last ones you had, else your
  /// preferred language, else the first available).
  Future<void> _toggleSubtitles() async {
    final subs = player.state.tracks.subtitle
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    var current = player.state.track.subtitle;
    var on = current.id != 'no' && current.id != 'auto';
    if (current.id == 'auto') {
      // The file picked its own default; ask the player what's showing.
      try {
        final sid = await (player.platform as NativePlayer).getProperty('sid');
        on = sid.isNotEmpty && sid != 'no' && sid != 'false';
        if (on) current = subs.where((t) => t.id == sid).firstOrNull ?? current;
      } catch (_) {}
    }

    if (on) {
      if (current.id != 'auto') _lastSubtitle = current;
      await player.setSubtitleTrack(SubtitleTrack.no());
      _showToast('Subtitles off');
      _rememberForShow(subtitle: 'off');
      return;
    }
    final lang = languageByCode(_subPref);
    final pick = _lastSubtitle ??
        (lang == null
            ? null
            : pickTrack<SubtitleTrack>(subs, lang,
                language: (t) => t.language, title: (t) => t.title, subtitles: true)) ??
        subs.firstOrNull;
    if (pick == null) {
      _showToast('This video has no subtitles (try the subtitle button for addon subtitles)');
      return;
    }
    await player.setSubtitleTrack(pick);
    final name = [pick.language, pick.title].whereType<String>().where((s) => s.isNotEmpty).join(' - ');
    _showToast(name.isEmpty ? 'Subtitles on' : 'Subtitles: $name');
    final code = _codeOf(pick.language, pick.title);
    if (code != null && _subPref == 'off') _rememberForShow(subtitle: code);
  }

  void _chooseStream() {
    if (_live != null) {
      // Picking by hand is for normal playback: a channel tries again.
      _failure == null ? _somethingElse('no other stream') : _retune();
      return;
    }
    final nav = Navigator.of(context);
    final self = ModalRoute.of(context);
    if (self != null) nav.popUntil((r) => r == self);
    nav.pushReplacement(MaterialPageRoute(
        builder: (_) => StreamsScreen(
            type: a.type, metaId: a.metaId, videoId: a.videoId, allowAutoPlay: false)));
  }

  /// Switch to your preferred audio/subtitle language once the file's
  /// tracks are known. Runs once per video, so a manual pick isn't undone.
  String? _pickedAudioId;
  String? _pickedSubId;
  int _audioCount = 0, _subCount = 0;
  bool _warnedNoAudio = false;

  void _applyLanguagePrefs(Tracks tracks) {
    final audio = tracks.audio.where((t) => t.id != 'auto' && t.id != 'no').toList();
    final subs = tracks.subtitle.where((t) => t.id != 'auto' && t.id != 'no').toList();
    // Tracks can arrive a few at a time while the file opens; decide again
    // whenever more show up, until the video is actually playing.
    if (_started && _audioPicked && _subsPicked) return;
    if (audio.length != _audioCount) {
      _audioCount = audio.length;
      _audioPicked = false;
    }
    if (subs.length != _subCount) {
      _subCount = subs.length;
      _subsPicked = false;
    }

    if (!_audioPicked && audio.isNotEmpty) {
      _audioPicked = true;
      final lang = languageByCode(_audioPref);
      if (lang != null && audio.length > 1) {
        final pick = pickTrack<AudioTrack>(audio, lang,
            language: (t) => t.language, title: (t) => t.title);
        if (pick != null) {
          if (pick.id != _pickedAudioId) player.setAudioTrack(pick);
          _pickedAudioId = pick.id;
        } else if (!_warnedNoAudio) {
          _warnedNoAudio = true;
          _showToast('No ${lang.name} audio in this video');
        }
      }
    }

    // Wait until the audio is known so subtitles are decided after it.
    if (!_subsPicked && audio.isNotEmpty) {
      _subsPicked = true;
      _decideSubs(subs, _audioIsMine(audio));
    }
  }

  /// Is the audio that's playing in your preferred language?
  bool _audioIsMine(List<AudioTrack> audio, [AudioTrack? playing]) {
    final mine = languageByCode(_audioPref);
    if (mine == null) return false;
    final t = playing ??
        (_pickedAudioId != null ? audio.where((x) => x.id == _pickedAudioId).firstOrNull : null) ??
        (audio.length == 1 ? audio.first : null);
    if (t != null && _codeOf(t.language, t.title) != null) return mine.matches(t.language, t.title);
    // Track isn't labelled: go by what the stream says it has.
    final said = StreamLanguages.parse(_current).audio;
    return said.isNotEmpty && said.every((c) => c.split('-').first == mine.code.split('-').first);
  }

  static bool _isSigns(String? title) {
    final t = (title ?? '').toLowerCase();
    return t.contains('sign') || t.contains('song') || t.contains('forced');
  }

  void _decideSubs(List<SubtitleTrack> subs, bool audioIsMine) {
    final perShow = app.showLangs[a.metaId]?['s'];
    if (_subPref == 'off') {
      player.setSubtitleTrack(SubtitleTrack.no());
      _pickedSubId = 'no';
      return;
    }
    // Audio in your language: no subtitles, except signs/songs (on-screen
    // text in dubbed anime). Unless you turned subtitles on for this show.
    // (Japanese audio with English subtitles picked means you do want them.)
    final a1 = languageByCode(_audioPref)?.code.split('-').first, s1 = languageByCode(_subPref)?.code.split('-').first;
    final wantsBoth = a1 != null && s1 != null && a1 != s1;
    if (app.subsOnlyForeign && audioIsMine && !wantsBoth && perShow == null) {
      final mine = languageByCode(_audioPref);
      final signs = mine == null
          ? null
          : subs.where((t) => mine.matches(t.language, t.title) && _isSigns(t.title)).firstOrNull;
      if (signs != null) {
        if (signs.id != _pickedSubId) player.setSubtitleTrack(signs);
        _pickedSubId = signs.id;
      } else if (_pickedSubId != 'no') {
        player.setSubtitleTrack(SubtitleTrack.no());
        _pickedSubId = 'no';
      }
      return;
    }
    final lang = languageByCode(_subPref);
    if (lang != null && subs.isNotEmpty) {
      final pick = pickTrack<SubtitleTrack>(subs, lang,
          language: (t) => t.language, title: (t) => t.title, subtitles: true);
      if (pick != null && pick.id != _pickedSubId) {
        player.setSubtitleTrack(pick);
        _pickedSubId = pick.id;
      }
    }
  }

  Future<void> _loadResume() async {
    if (_resumeHandled) return;
    try {
      _resumeFrom = await app.tracker?.progress(a.videoId);
    } catch (_) {}
    _onDurationKnown();
  }

  void _onDurationKnown() {
    if (_dur <= 0) return;
    if (_live != null) _joinChannel();
    if (!_resumeHandled && _resumeFrom != null && !_partyGuest) {
      _resumeHandled = true;
      final at = (_resumeFrom!['position'] as num?)?.toDouble() ?? 0;
      if (at > 30 && at < _dur * 0.95) {
        player.seek(Duration(milliseconds: (at * 1000).round()));
        _showToast('Resumed at ${fmtTime(at)}');
      }
    }
    if (!_skipsRequested) {
      _skipsRequested = true;
      final ids = _ids;
      SkipService()
          .find(
            metaId: ids.metaId,
            type: a.type,
            season: ids.season,
            episode: ids.episode,
            duration: _dur,
            tracker: app.tracker,
          )
          .then((s) => _skips = s..chapters = _chapterSkips);
    }
    if (!_chaptersRead) {
      _chaptersRead = true;
      _readChapters();
    }
  }

  /// The file's chapters named like Opening / OP or Ending / ED: used for
  /// Skip intro / Skip credits when nothing better is known.
  Future<void> _readChapters() async {
    final native = player.platform;
    if (native is! NativePlayer) return;
    final url = _current.url;
    final list = <({double time, String title})>[];
    try {
      final count = int.tryParse((await native.getProperty('chapter-list/count')).trim()) ?? 0;
      for (var i = 0; i < count && i < 100; i++) {
        final time = double.tryParse((await native.getProperty('chapter-list/$i/time')).trim());
        if (time == null) continue;
        var title = '';
        try {
          title = (await native.getProperty('chapter-list/$i/title')).trim();
        } catch (_) {}
        list.add((time: time, title: title));
      }
    } catch (e) {
      AppLog.add('Chapters: couldn\'t read them ($e)');
      return;
    }
    if (!mounted || _current.url != url || list.isEmpty) return;
    _chapterSkips = SkipService.chapterSegments(list, _dur);
    if (_chapterSkips.isNotEmpty) {
      AppLog.add('Chapters: ${list.length}, skip from ${_chapterSkips.keys.join(', ')}');
    }
    _skips?.chapters = _chapterSkips;
  }

  void _onTick() {
    if (!mounted) return; // an answer that came after the player closed
    final s = _skips;
    String? label;
    double? skipTo;
    var showNext = false;

    if (s != null && _dur > 0) {
      for (final (kind, seg, text) in [
        ('intro', s.use('intro'), 'Skip intro'),
        ('recap', s.use('recap'), 'Skip recap'),
      ]) {
        if (seg != null && seg.contains(_pos, _dur)) {
          final end = seg.end ?? _dur;
          if (kind == 'intro' && app.autoSkipIntro && !seg.guess && !_autoSkipped.contains(kind) && !_partyGuest) {
            _autoSkipped.add(kind);
            player.seek(Duration(milliseconds: (end * 1000).round()));
            _showToast('Skipped intro');
          } else {
            label = text;
            skipTo = end;
          }
        }
      }
    }

    // Credits: from the outro start, or the last 40 s if we have no data.
    final outro = s?.use('outro');
    final inCredits = _dur > 0 &&
        (outro != null ? outro.contains(_pos, _dur) : _pos > _dur - 40 && _dur > 300);
    if (inCredits) {
      if (_nextVideo != null) {
        showNext = true;
      } else if (outro?.end != null && outro!.end! < _dur - 5) {
        label = 'Skip credits';
        skipTo = outro.end;
      }
    }

    final next = _nextVideo;
    if (next != null && _dur > 0) {
      // Find the next episode's stream during the last few minutes.
      if (_prefetch == null && _started && _pos > _dur - 180) _prefetch = _fetchNext(next);
      // Uncached next episode: have TorBox start on it well before then.
      _maybeReadyNext(next);

      // Up Next: 5-second countdown from the credits (or the last 15 s).
      final zone = outro != null ? outro.contains(_pos, _dur) : (_pos > _dur - 15 && _dur > 300);
      final auto = app.autoNextEpisode && !app.sleepTimerOn && !_goingNext && !_askBeforeNext;
      if (zone && auto && !_upNextCancelled && _countdown == null) {
        _startCountdown();
      } else if (!zone && _countdown != null) {
        _stopCountdown(); // you went back before the credits
      }
      if (!zone) _upNextCancelled = false;
      if (_countdown != null) showNext = false;
    }

    // What's on next on the channel: found a little before this one ends.
    if (_live != null && _started && _dur > 0 && _pos > _dur - 120) _upcoming ??= _findUpcoming();

    _checkSleepTimer();

    final cur = _overlay.value;
    if (cur.skipLabel != label ||
        cur.showNext != showNext ||
        cur.toast != _toast ||
        cur.failure != _failure ||
        cur.countdown != _countdown ||
        cur.sleeping != _sleeping ||
        cur.stillWatching != _askingStill ||
        !identical(cur.wait, _waitView) ||
        cur.catchUp != _catchUpCount) {
      _overlay.value = _Overlay(
          skipLabel: label,
          skipTo: skipTo,
          showNext: showNext,
          toast: _toast,
          failure: _failure,
          countdown: _countdown,
          sleeping: _sleeping,
          stillWatching: _askingStill,
          wait: _waitView,
          catchUp: _catchUpCount);
    }
  }

  void _showToast(String msg, {int seconds = 3}) {
    _toast = msg;
    _toastTimer?.cancel();
    _toastTimer = Timer(Duration(seconds: seconds), () {
      _toast = null;
      _onTick();
    });
    _onTick();
  }

  Future<void> _saves = Future.value();

  /// One save at a time: pausing at the end and finishing come together, and
  /// both would count as watched. [finished]: you moved on from the credits.
  Future<void> _saveProgress({bool finished = false}) =>
      _saves = _saves.then((_) => _saveNow(finished: finished));

  Future<void> _saveNow({bool finished = false}) async {
    // Guest pass from someone else's server: nothing is saved. Nor for a TV
    // channel: you didn't pick the episode, and rarely see all of it.
    if (a.party?.guest == true || _live != null) return;
    final t = app.tracker;
    // Once it counts as watched, stop saving so it isn't logged twice.
    if (t == null || _dur <= 0 || _pos < 5 || _aniSynced) return;
    final ids = _ids;
    try {
      final status = await t.saveProgress(
        videoId: a.videoId,
        type: a.type,
        metaId: ids.metaId,
        season: ids.season,
        episode: ids.episode,
        position: finished ? _dur : _pos,
        duration: _dur,
        title: a.meta?.name ?? a.showName,
        poster: a.meta?.poster ?? a.poster,
      );
      if (status == 'watched' && !_aniSynced) {
        _aniSynced = true;
        final msgs = await reportWatched(app,
            metaId: ids.metaId, type: a.type, season: ids.season, episode: ids.episode);
        if (msgs.isNotEmpty && mounted) _showToast(msgs.join('  ·  '));
      }
    } catch (_) {}
  }

  /// In the credits, or past them.
  bool get _pastCredits {
    final outro = _skips?.use('outro');
    return _dur > 0 &&
        (outro != null && !outro.guess ? _pos >= outro.start : _pos > _dur - 40 && _dur > 300);
  }

  void _onCompleted() {
    _pos = _dur;
    _saveProgress();
    if (app.sleepAfterEpisode) {
      app.clearSleepTimer();
      _sleeping = true;
      _stopCountdown();
      _onTick();
      return;
    }
    if (_live != null) {
      if (_leavingChannel) return;
      if (_askBeforeNext) {
        _showStillWatching();
        return;
      }
      _untouchedRun = _touched ? 0 : _untouchedRun + 1;
      _nextProgramme();
      return;
    }
    if (_nextVideo != null && app.autoNextEpisode && !_upNextCancelled && !app.sleepTimerOn && !_partyGuest) {
      _autoNext();
    }
  }

  // ---------------- TV channels ----------------

  bool _joined = false; // at the channel's spot, for this file
  bool _leavingChannel = false;
  Future<Tuned?>? _upcoming;

  /// The file is open: go to where the channel is in it.
  void _joinChannel() {
    if (_joined || _dur < 60) return;
    _joined = true;
    final live = _live!;
    app.tracker
        ?.channelLength(live.channel.id, live.tuned.slot.id, _dur)
        .catchError((Object e) => AppLog.add('Channel: couldn\'t send the length ($e)'));
    final at = live.tuned.joinAt();
    if (at <= 0) return;
    if (at > _dur - 15) {
      // Shorter than the guide thought: it's over already.
      _nextProgramme();
      return;
    }
    _seekTo(at);
  }

  Future<Tuned?> _findUpcoming() async {
    try {
      final live = _live!;
      final t = await tuneTo(app, live.channel, after: live.tuned.slot.id);
      return t.streams.isEmpty || t.slot.id == live.tuned.slot.id ? null : t;
    } catch (e) {
      AppLog.add('Channel: couldn\'t look up what\'s next ($e)');
      return null;
    }
  }

  /// This programme is over: on to the one after it.
  Future<void> _nextProgramme() async {
    if (_leavingChannel) return;
    _leavingChannel = true;
    final live = _live!;
    final up = await _upcoming?.timeout(const Duration(seconds: 2), onTimeout: () => null);
    if (!mounted) return;
    _swapPage((full) => up != null
        ? channelPlayer(ChannelPlay(channel: live.channel, all: live.all, tuned: up), fullscreen: full, auto: true)
        : MaterialPageRoute(
            builder: (_) => TuneScreen(
                channel: live.channel, all: live.all, after: live.tuned.slot.id, fullscreen: full)));
  }

  /// Nothing worked for this programme here: have the server put something
  /// else on in its place.
  void _somethingElse(String reason) {
    if (_leavingChannel) return;
    _leavingChannel = true;
    final live = _live!;
    AppLog.add('Channel: ${live.tuned.slot.show} wouldn\'t play ($reason), asking for something else');
    _swapPage((full) => MaterialPageRoute(
        builder: (_) => TuneScreen(
            channel: live.channel,
            all: live.all,
            failed: live.tuned.slot.id,
            failures: live.failures + 1,
            fullscreen: full)));
  }

  void _retune() => _goToChannel(_live!.channel);

  /// Channel up (1) or down (-1).
  void _changeChannel(int step) {
    final live = _live;
    if (live == null) return;
    if (live.all.length < 2) {
      _showToast('This is your only channel');
      return;
    }
    _goToChannel(live.channelBy(step));
  }

  void _goToChannel(TvChannel to) {
    if (_leavingChannel) return;
    _leavingChannel = true;
    _swapPage((full) =>
        MaterialPageRoute(builder: (_) => TuneScreen(channel: to, all: _live!.all, fullscreen: full)));
  }

  /// This episode from its beginning, off the channel: from here on it's
  /// saved like anything else you play.
  Future<void> _startOver() async {
    if (_leavingChannel) return;
    _leavingChannel = true;
    _showToast('Starting over...');
    MetaDetail? meta;
    try {
      meta = await app.addons.meta(app.manifests, a.type, a.metaId).timeout(const Duration(seconds: 10));
    } catch (_) {} // plays fine without the show's details
    if (!mounted) return;
    final slot = _live!.tuned.slot;
    _swapPage((full) => MaterialPageRoute(
        builder: (_) => PlayerScreen(
              args: PlayerArgs(
                  type: a.type,
                  metaId: a.metaId,
                  videoId: a.videoId,
                  meta: meta,
                  stream: _current,
                  alternatives: _queue,
                  displayTitle: meta == null ? '${slot.show}  ${slot.line}'.trim() : null,
                  showName: slot.show,
                  poster: slot.poster,
                  season: slot.season,
                  episode: slot.episode,
                  fullscreen: full,
                  startOver: true),
            )));
  }

  /// Leaves this page for another, out of (and back into) full screen.
  void _swapPage(Route<void> Function(bool fullscreen) to) {
    final full = _videoKey.currentState?.isFullscreen() ?? false;
    final nav = Navigator.of(context);
    final self = ModalRoute.of(context);
    if (full) Desktop.instance.holdFullScreen(true);
    if (self != null) nav.popUntil((r) => r == self);
    nav.pushReplacement(to(full));
  }

  // ---------------- still watching? ----------------

  /// Key presses (keyboard, TV remote) and pointer presses anywhere in the
  /// app while this player is open, full screen included. Just moving the
  /// mouse doesn't count. Never handles the event itself.
  bool _onAnyKey(KeyEvent e) {
    if (e is KeyDownEvent) _noteInput();
    return false;
  }

  void _onAnyPointer(PointerEvent e) {
    if (e is PointerDownEvent || e is PointerScrollEvent || e is PointerPanZoomStartEvent) _noteInput();
  }

  void _noteInput() {
    _lastInputAt = DateTime.now();
    _touched = true;
    _untouchedRun = 0;
  }

  /// Ask before playing the next episode by itself: this episode and the
  /// ones before it played with nobody touching anything (Settings >
  /// Playback). Not while watching together (others are watching too).
  bool get _askBeforeNext {
    // Channels are often on in the background: they ask much later.
    final after = app.stillWatchingAfter * (_live != null ? 3 : 1);
    if (after <= 0 || _touched || _party != null) return false;
    return _untouchedRun + 1 >= after;
  }

  /// The episode ended (or the Up Next countdown ran out) with auto-play on.
  void _autoNext() {
    if (_nextVideo == null) return;
    if (_askBeforeNext) {
      _showStillWatching();
      return;
    }
    _untouchedRun = _touched ? 0 : _untouchedRun + 1;
    _goNext(auto: true);
  }

  /// Stop before the next episode: it isn't opened, so nothing of it is
  /// saved, marked watched or sent to AniList until you say so.
  void _showStillWatching() {
    _stopCountdown();
    _askingStill = true;
    if (player.state.playing) player.pause();
    AppLog.add('Still watching? asked after $_untouchedRun untouched episodes in a row');
    _onTick();
  }

  void _keepWatching() {
    _askingStill = false;
    _untouchedRun = 0;
    _onTick();
    if (_live != null) _retune();
    if (_nextVideo != null) _goNext();
  }

  Widget _stillWatchingCard() {
    final next = _nextVideo;
    return Card(
      color: Colors.black87,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.visibility_outlined, color: Colors.white, size: 40),
          const SizedBox(height: 12),
          const Text('Still watching?',
              style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Text(
              _live != null
                  ? '${_live!.channel.name} is still on. Join it again when you\'re back.'
                  : next == null
                  ? 'Paused here until you\'re back.'
                  : '${episodeLabel(next.season, next.episode)} hasn\'t started, so it won\'t be '
                      'marked as watched until you\'re back.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70),
            ),
          ),
          const SizedBox(height: 16),
          Row(mainAxisSize: MainAxisSize.min, children: [
            TextButton(
              onPressed: () => Navigator.of(context).maybePop(),
              child: const Text('Stop'),
            ),
            const SizedBox(width: 8),
            FilledButton(
              autofocus: true,
              focusNode: Device.isTv ? _cardFocus : null,
              onPressed: _keepWatching,
              child: const Text('Keep watching'),
            ),
          ]),
        ]),
      ),
    );
  }

  // ---------------- upscaling (Windows) ----------------

  /// On by itself for this video? (Settings > Playback, this device only.)
  /// Needs hardware decoding: without it the picture isn't drawn by the
  /// graphics card, so shaders can't run.
  bool get _upscaleByDefault {
    if (!Upscale.supported || !app.hardwareDecoding) return false;
    return switch (app.upscaleWhen) {
      'all' => true,
      'anime' => Upscale.looksAnime(a.metaId, a.meta),
      _ => false,
    };
  }

  Future<void> _applyUpscale({bool quiet = false}) async {
    if (!Upscale.supported) return;
    if (!_upscaleOn) {
      await _setMpv('glsl-shaders', '');
      await _sizeForUpscale();
      if (!quiet) _showToast('Upscaling off');
      return;
    }
    final list = Upscale.shaderList(app.upscaleMode);
    if (list == null) {
      _upscaleOn = false;
      if (!quiet) _showToast('Upscaling files are missing; update the app');
      return;
    }
    AppLog.add('Player: loading upscaling shaders (${app.upscaleMode})');
    await _setMpv('glsl-shaders', list);
    await _sizeForUpscale();
    if (!quiet) _showToast('Upscaling on (Anime4K ${app.upscaleMode})');
  }

  /// The player normally draws the video at its own size and the app
  /// stretches that; the upscaler needs to draw at screen size to add detail.
  /// So while it's on, draw at the screen's size (same shape as the video).
  /// [UpscaleSizer] waits for the video to settle first and falls back to
  /// the normal size if the bigger picture doesn't take.
  Future<void> _sizeForUpscale() async {
    if (!Upscale.supported || !mounted) return;
    try {
      final p = player.state.videoParams;
      final turned = p.rotate == 90 || p.rotate == 270;
      final dw = p.dw ?? p.w, dh = p.dh ?? p.h;
      final screen = View.of(context).display.size;
      _sizer.request(UpscaleView(
        on: _upscaleOn,
        videoW: turned ? dh : dw,
        videoH: turned ? dw : dh,
        screenW: screen.width,
        screenH: screen.height,
      ));
    } catch (e) {
      AppLog.add('Upscaling size: $e');
    }
  }

  /// If the app closed while switching to the upscaling size last time,
  /// keep this video at the normal size (the shaders still run) and say so
  /// in the log. The next video tries the bigger picture again.
  Future<void> _checkBigPictureCrash() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_kBigPending) != true) return;
      await prefs.remove(_kBigPending);
      _sizer.failed = true;
      AppLog.add('Upscaling: the app closed while switching to the bigger picture last time; '
          'this video stays at its normal size (upscaling still on)');
    } catch (_) {}
  }

  void _toggleUpscale() {
    if (!Upscale.supported) return;
    if (!app.hardwareDecoding) {
      _showToast('Upscaling needs hardware decoding (Settings > Playback)');
      return;
    }
    _upscaleOn = !_upscaleOn;
    _sizer.reset();
    _applyUpscale();
    if (mounted) setState(() {});
  }

  // ---------------- frame rate matching (TV) ----------------

  /// Fire TV / Android TV: switch the TV to the video's frame rate, so 24 fps
  /// films don't judder on a 60 Hz screen.
  Future<void> _matchFrameRate() async {
    if (!Device.isTv || !app.matchFrameRate) return;
    try {
      final v = await (player.platform as NativePlayer).getProperty('container-fps');
      final fps = double.tryParse(v.trim()) ?? 0;
      if (fps < 10 || fps > 121) return;
      final hz = await Device.matchFrameRate(fps);
      AppLog.add('Frame rate ${fps.toStringAsFixed(3)} fps -> TV ${hz?.toStringAsFixed(3) ?? 'unchanged'} Hz');
    } catch (_) {}
  }

  // ---------------- catch-up prompt ----------------

  List<Episode> _catchUp = [];
  int? _catchUpCount;
  Timer? _catchUpTimer;

  /// Earlier episodes of this show you haven't marked watched?
  Future<void> _maybeCatchUp() async {
    final t = app.tracker, meta = a.meta, cur = _currentVideo;
    if (t == null || meta == null || cur == null || a.type == 'movie' || _partyGuest || a.startOver) return;
    if (app.catchupDeclined.contains(a.metaId) || (cur.season ?? 0) == 0) return;
    try {
      final watched = await t.watched(a.metaId);
      final cs = cur.season ?? 1, ce = cur.episode ?? 0;
      _catchUp = meta.videos.where((v) {
        final s = v.season ?? 0, e = v.episode ?? 0;
        final earlier = s < cs || (s == cs && e < ce);
        return s > 0 && earlier && v.isReleased && !watched.contains(v.id);
      }).toList();
    } catch (_) {
      return;
    }
    if (_catchUp.isEmpty || !mounted) return;
    _catchUpCount = _catchUp.length;
    _catchUpTimer = Timer(const Duration(seconds: 25), _dismissCatchUp);
    _onTick();
  }

  void _dismissCatchUp() {
    _catchUpTimer?.cancel();
    _catchUpCount = null;
    _onTick();
  }

  Future<void> _markCatchUp() async {
    final t = app.tracker, meta = a.meta;
    final eps = [..._catchUp];
    _dismissCatchUp();
    if (t == null || meta == null) return;
    try {
      for (var i = 0; i < eps.length; i += 8) {
        await Future.wait(eps.skip(i).take(8).map((v) => t.markWatched(
              videoId: v.id,
              type: meta.type,
              metaId: meta.id,
              season: v.season,
              episode: v.episode,
              title: meta.name,
              poster: meta.poster,
            )));
      }
      _showToast('Marked ${eps.length} earlier episodes as watched');
      final last = eps.last;
      final msgs = await reportWatched(app,
          metaId: meta.id, type: meta.type, season: last.season, episode: last.episode);
      if (msgs.isNotEmpty) _showToast(msgs.join('  ·  '));
    } catch (e) {
      _showToast('Couldn\'t mark them: $e');
    }
  }

  void _playFirstUnwatched() {
    final first = _catchUp.firstOrNull;
    _dismissCatchUp();
    if (first == null) return;
    final nav = Navigator.of(context);
    final self = ModalRoute.of(context);
    if (self != null) nav.popUntil((r) => r == self);
    nav.pushReplacement(MaterialPageRoute(
        builder: (_) => StreamsScreen(type: a.type, metaId: a.metaId, videoId: first.id)));
  }

  Widget _catchUpCard(int count) {
    final card = _catchUpBox(count);
    if (!Device.isTv) return card;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _dismissCatchUp();
      },
      child: card,
    );
  }

  Widget _catchUpBox(int count) {
    final first = _catchUp.firstOrNull;
    return Card(
      color: Colors.black.withValues(alpha: 0.85),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: SizedBox(
          width: 460,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              count == 1
                  ? '1 earlier episode isn\'t marked as watched.'
                  : '$count earlier episodes aren\'t marked as watched.',
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
            ),
            if (Device.isTv)
              const Text('Press ▲ to answer, or Back to close this.',
                  style: TextStyle(color: Colors.white70, fontSize: 12)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 4, children: [
              FilledButton(
                focusNode: Device.isTv ? _catchUpFocus : null,
                style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: Colors.black),
                onPressed: _markCatchUp,
                child: const Text('Mark them watched'),
              ),
              if (first != null)
                OutlinedButton(
                  style: OutlinedButton.styleFrom(foregroundColor: Colors.white),
                  onPressed: _playFirstUnwatched,
                  child: Text('Start at ${episodeLabel(first.season, first.episode)}'),
                ),
              TextButton(
                onPressed: _dismissCatchUp,
                child: const Text('Not now', style: TextStyle(color: Colors.white70)),
              ),
              TextButton(
                onPressed: () {
                  app.declineCatchup(a.metaId);
                  _dismissCatchUp();
                },
                child: const Text('Don\'t ask for this show', style: TextStyle(color: Colors.white70)),
              ),
            ]),
          ]),
        ),
      ),
    );
  }

  // ---------------- Up Next ----------------

  void _startCountdown() {
    _countdown = 5;
    _countdownTimer?.cancel();
    _dismissCatchUp(); // one question at a time
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      if (!player.state.playing) return; // paused: wait
      final left = (_countdown ?? 0) - 1;
      if (left <= 0) {
        t.cancel();
        _autoNext();
      } else {
        _countdown = left;
        _onTick();
      }
    });
    _onTick();
  }

  void _stopCountdown() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    _countdown = null;
  }

  void _cancelUpNext() {
    _upNextCancelled = true;
    _stopCountdown();
    _onTick();
  }

  /// Ranked streams for the next episode (your languages first, then the
  /// same release as this one). Also warms up the best link so it starts fast.
  Future<List<StreamItem>> _fetchNext(Episode next) async {
    try {
      final ranked = (await findStreams(app,
              type: a.type, videoId: next.id, metaId: a.metaId, prefer: ReleaseMemory.of(_current)))
          .ranked;
      final best = ranked.firstOrNull;
      if (best?.url != null && best!.url!.startsWith('http')) {
        final client = http.Client();
        try {
          final req = http.Request('GET', Uri.parse(best.url!))
            ..headers.addAll(best.requestHeaders)
            ..headers['Range'] = 'bytes=0-0';
          await client.send(req).timeout(const Duration(seconds: 20));
        } catch (_) {
        } finally {
          client.close(); // only needed the server to get the file ready
        }
      }
      return ranked;
    } catch (_) {
      _prefetch = null; // try again next time
      return [];
    }
  }

  // ---------------- next episode ready on TorBox ----------------
  // Once you've watched a bit of this episode, find the stream the next one
  // would play. When it isn't cached, your server asks its link, which makes
  // the addon hand it to TorBox: it downloads while this episode plays, so
  // the next one opens without the "Downloading on TorBox" wait.

  bool _readyNextDone = false;
  bool _readyNextBusy = false;
  int _readyNextTries = 0;
  DateTime? _readyNextAfter;

  void _maybeReadyNext(Episode next) {
    if (_readyNextDone || _readyNextBusy || !_started || _dur <= 0) return;
    // Friends' profiles that only get cached streams never start downloads.
    if (!app.readyNextOnTorbox || app.cachedOnly) return;
    final t = app.tracker;
    if (t == null || !app.trackerFeatures.contains('ready-next')) return;
    // A little way in, so opening an episode by mistake doesn't start one.
    if (!readyNextTime(_pos, _dur)) return;
    final after = _readyNextAfter;
    if (after != null && DateTime.now().isBefore(after)) return;
    _readyNextBusy = true;
    unawaited(_readyNext(t, next));
  }

  Future<void> _readyNext(TrackerClient t, Episode next) async {
    void again() {
      if (++_readyNextTries >= 3) {
        _readyNextDone = true;
      } else {
        _readyNextAfter = DateTime.now().add(const Duration(minutes: 2));
      }
    }

    try {
      // Same pick as moving on to the next episode does.
      final ranked = (await findStreams(app,
              type: a.type, videoId: next.id, metaId: a.metaId, prefer: ReleaseMemory.of(_current)))
          .ranked;
      final best = ranked.firstOrNull;
      if (best == null) {
        again(); // no streams yet (addons slow?): look again in a bit
        return;
      }
      final why = readyNextSkip(best);
      if (why != null) {
        _readyNextDone = true;
        AppLog.add('Next episode: $why, nothing to get ready');
        return;
      }
      final r = await t.readyNext(best.url!, headers: best.requestHeaders);
      final status = '${r['status'] ?? 'unknown'}';
      AppLog.add('Next episode on TorBox: $status${r['reason'] != null ? ' (${r['reason']})' : ''}');
      if (status == 'unknown') {
        again();
      } else {
        _readyNextDone = true;
      }
    } catch (e) {
      AppLog.add('Next episode on TorBox: couldn\'t ask the server ($e)');
      again();
    } finally {
      _readyNextBusy = false;
    }
  }

  // ---------------- sleep timer ----------------

  void _checkSleepTimer() {
    final at = app.sleepAt;
    if (at == null || _sleeping) return;
    final left = at.difference(DateTime.now()).inMilliseconds / 1000;
    if (left <= 0) {
      app.clearSleepTimer();
      player.pause();
      _restoreVolume();
      _sleeping = true;
      _stopCountdown();
    } else if (left < 15) {
      // Fade out over the last 15 seconds.
      _fading = true;
      player.setVolume(app.volume * (left / 15));
    }
  }

  Future<void> _restoreVolume() async {
    _fading = true;
    await player.setVolume(app.volume.clamp(0, 100).toDouble());
    Timer(const Duration(milliseconds: 600), () => _fading = false);
  }

  Future<void> _showSleepTimer(BuildContext ctx) async {
    String status() {
      if (app.sleepAfterEpisode) return 'Stops at the end of this episode';
      final at = app.sleepAt;
      if (at == null) return 'Off';
      final m = at.difference(DateTime.now()).inMinutes + 1;
      return 'Stops in about $m min';
    }

    final choice = await showDialog<int>(
      context: ctx,
      builder: (d) => SimpleDialog(
        title: Text('Sleep timer · ${status()}'),
        children: [
          for (final (v, label) in [
            (-1, 'End of this episode'),
            (15, '15 minutes'),
            (30, '30 minutes'),
            (60, '1 hour'),
            (90, '1 hour 30 minutes'),
            (0, 'Off'),
          ])
            SimpleDialogOption(onPressed: () => Navigator.pop(d, v), child: Text(label)),
        ],
      ),
    );
    if (choice == null) return;
    if (choice == 0) {
      app.clearSleepTimer();
      if (_fading) _restoreVolume();
      _showToast('Sleep timer off');
    } else if (choice == -1) {
      app.setSleepTimer(endOfEpisode: true);
      _showToast('Will stop at the end of this episode');
    } else {
      app.setSleepTimer(after: Duration(minutes: choice));
      _showToast('Will stop in $choice minutes');
    }
    if (mounted) setState(() {}); // update the moon icon
    _onTick();
  }

  /// [auto]: moving on by itself (auto-play), not because you asked.
  Future<void> _goNext({bool auto = false}) async {
    final next = _nextVideo;
    if (next == null) return;
    await _playEpisode(next, auto: auto);
  }

  /// The episode list beside the player.
  bool get _hasEpisodes => a.type != 'movie' && (a.meta?.videos.length ?? 0) > 1;

  void _showEpisodes(BuildContext ctx) {
    final meta = a.meta;
    if (meta == null) return;
    if (_party != null && !_party!.isHost) {
      _showToast('Only the person who started watch together can change the episode');
      return;
    }
    showEpisodePanel(ctx, meta: meta, currentId: a.videoId, tracker: app.tracker, onPick: _playEpisode);
  }

  /// Switch to another episode of this show (next, or one picked from the list).
  Future<void> _playEpisode(Episode next, {bool auto = false}) async {
    // Watching together: the host moves everyone on.
    if (_party != null && !_party!.isHost) return;
    if (_goingNext) return;
    _goingNext = true;
    final isNext = next.id == _nextVideo?.id;
    _showToast(isNext ? 'Finding next episode...' : 'Finding episode ${next.episode ?? ''}...');
    // Moving on from the credits: this one is finished, however long they are.
    await _saveProgress(finished: isNext && _pastCredits);

    _stopCountdown();
    // Same ranking as the Streams page: your audio language first, then the
    // same source/release as this episode. Usually already fetched.
    final alternatives = await ((isNext ? _prefetch : null) ?? _fetchNext(next));
    final match = alternatives.firstOrNull;
    if (!mounted) return;

    final full = _videoKey.currentState?.isFullscreen() ?? false;
    final route = match != null
        ? MaterialPageRoute(
            builder: (_) => PlayerScreen(
                  args: PlayerArgs(
                      type: a.type,
                      metaId: a.metaId,
                      videoId: next.id,
                      meta: a.meta,
                      stream: match,
                      alternatives: alternatives,
                      party: _party,
                      fullscreen: full,
                      autoPlayed: auto),
                ))
        : MaterialPageRoute(
            builder: (_) =>
                StreamsScreen(
                    type: a.type, metaId: a.metaId, videoId: next.id, fullscreen: full, autoPlayed: auto));
    // Leave fullscreen first if we're in it, then swap this player out.
    final nav = Navigator.of(context);
    final self = ModalRoute.of(context);
    if (self != null) nav.popUntil((r) => r == self);
    nav.pushReplacement(route);
  }

  // ---------------- watch together ----------------

  // ---------------- Watch together ----------------
  // The leader's player is the one that counts: theirs sets play, pause and
  // position for everyone. Everyone else follows: small drift is fixed by
  // playing a touch faster or slower (no reloading), big gaps by one seek,
  // and while anyone's video is loading everyone waits.

  late PartyClient? _party =
      a.channel != null ? null : a.party ?? PartySession.instance.hostClient;
  bool get _partyGuest => _party != null && !_party!.isHost;
  Timer? _partyTimer;
  int _partyVersion = 0;
  bool _applyingParty = false;
  bool _partyBusy = false;
  Timer? _applyClear;
  DateTime? _lastPosAt;
  Map<String, dynamic>? _partyState;
  // Seeking makes the video load again: give it a moment before judging drift.
  DateTime? _partySettleUntil;
  Timer? _partyStartTimer;
  int _partyStartFor = -1;
  // The leader has opened this but not pressed Play yet: nothing plays.
  late bool _partyWaitingStart = _party?.isHost == true;
  // Everyone has been told to load what this (the leader's) player opened.
  bool _partyLoaded = false;
  bool _partyStarting = false; // Play is on its way to the server
  int _partyFails = 0; // check-ins in a row that failed
  bool _partySolo = false; // the server was gone, so the leader plays this one alone
  // Lining up on a spot: which one, and how many jumps it took.
  double _partyLineUpAt = -1;
  int _partyLineUps = 0;
  bool _heldPaused = false;
  bool _partyWent = false; // started together: the leader's pause counts at once
  // A play/pause this app made for watching together, until the player shows it.
  bool? _partyExpectPlaying;
  DateTime? _partyExpectAt;
  // Since when the video has been open and not loading (for "ready").
  DateTime? _partySteadySince;
  // Check-ins in a row where the server's state didn't match the leader's player.
  int _partyMismatch = 0;
  DateTime? _partyNudgedAt;
  final _partyUi = ValueNotifier<Map<String, dynamic>?>(null);

  void _partyStartPolling() {
    _partyTimer?.cancel();
    PartySession.instance.playerAttached(true);
    _partyTimer = Timer.periodic(const Duration(seconds: 1), (_) => _partyTick());
    _partyTick();
  }

  Future<void> _partyTick() async {
    final c = _party;
    if (c == null || _partyBusy || !mounted) return;
    _partyBusy = true;
    try {
      final ready = await _partyReadyNow();
      if (!mounted || _party == null) return;
      final s = await c.sync(
        videoId: a.videoId,
        ready: ready,
        buffering: PartyLogic.reportBuffering(
            playing: player.state.playing, dur: _dur, buffering: player.state.buffering, ready: ready),
        position: _dur > 0 ? _pos : null,
      );
      if (!mounted || _party == null) return;
      if (s['ended'] == true) {
        _partyEnded();
        return;
      }
      final mine = '${s['video_id']}' == a.videoId;
      if (mine && PartyLogic.outdated((s['version'] as num?)?.toInt() ?? 0, _partyVersion)) return;
      _partyState = s;
      PartySession.instance.update(s);
      if (!mine || (c.isHost && !_partyLoaded)) {
        if (c.isHost) {
          // (Not when the next episode is opening: that player tells them.)
          if (!_goingNext && !_partySolo) await _partyLoadMine();
        } else if ('${s['video_id']}'.isNotEmpty) {
          // The leader moved on to another title: back to the lobby, which
          // opens it.
          _partyTimer?.cancel();
          final nav = Navigator.of(context);
          final self = ModalRoute.of(context);
          if (self != null) nav.popUntil((r) => r == self);
          nav.pop(); // (maybePop would only close an open menu on a TV)
        }
        return;
      }
      _partyFails = 0;
      _partyFollow(s);
    } catch (_) {
      // server busy: next tick
      _partyFails++;
      if (_partyWaitingStart && mounted) _setPartyUi();
    } finally {
      _partyBusy = false;
    }
  }

  void _setPartyUi() {
    final s = _partyState;
    if (_party == null || (s == null && !_partyWaitingStart)) {
      _partyUi.value = null;
      return;
    }
    // Check marks are for this video: before the others were told to load it,
    // the server still has the ones for the last video.
    final members = _partyMembers;
    final waitStart = _party!.isHost ? _partyWaitingStart : s?['waiting_start'] == true;
    final host = _party!.isHost && _partyWaitingStart;
    _partyUi.value = {
      'waiting': (s?['waiting_for'] as List? ?? const []).cast<Object>().map((e) => '$e').toList(),
      'members': members,
      'leader': '${s?['leader'] ?? ''}',
      'startWait': waitStart,
      'startsIn': _partyStartTimer?.isActive == true,
      'offline': _partyFails >= 3,
      'canPlay': host && members.isNotEmpty && PartyLogic.mayStart(members),
      'canLeaveOut': host &&
          members.isNotEmpty &&
          !PartyLogic.mayStart(members) &&
          PartyLogic.mayStart(members, withoutWaiting: true),
    };
  }

  /// Who's here and who has loaded this video (empty: not known yet).
  List<Map> get _partyMembers {
    final s = _partyState;
    if (s == null || '${s['video_id']}' != a.videoId || (_party?.isHost == true && !_partyLoaded)) return const [];
    return (s['members'] as List? ?? const []).cast<Map>();
  }

  /// Where everyone should be, by the server's clock.
  (double, bool, int) _partyTarget(Map<String, dynamic> s) {
    final playing = s['playing'] == true, held = s['held'] == true;
    final pos = (s['position'] as num?)?.toDouble() ?? 0;
    final at = (s['at'] as num?)?.toInt() ?? 0;
    final now = _party!.serverNow();
    final startIn = playing && !held ? at - now : 0;
    final expected = (!playing || held) ? pos : pos + (now > at ? now - at : 0) / 1000.0;
    return (expected, playing && !held && startIn <= 0, startIn);
  }

  void _partyFollow(Map<String, dynamic> s) {
    final c = _party!;
    final (expected, shouldPlay, startIn) = _partyTarget(s);
    final v = (s['version'] as num?)?.toInt() ?? 0;
    final held = s['held'] == true;
    // Paused (or waiting for someone) since a start was lined up: don't start.
    if (startIn <= 0 && !shouldPlay && _partyStartTimer?.isActive == true) {
      _partyStartTimer?.cancel();
      if (held) _heldPaused = true; // the leader's player goes on after the wait
    }
    // Starting together a moment from now: line up, then go on the dot.
    if (startIn > 0 && _partyStartFor != v) {
      _partyStartFor = v;
      _partyWaitingStart = false;
      _heldPaused = false;
      _partySetPlaying(false);
      if (_dur > 0 && (expected - _pos).abs() > 0.4) _partyApply(() => _seekTo(expected));
      _partyStartTimer?.cancel();
      _partyStartTimer = Timer(Duration(milliseconds: startIn), () {
        if (!mounted) return;
        _partyWent = true;
        _partySetPlaying(true);
        _setPartyUi();
      });
    }
    if (c.isHost) {
      // The leader's own player decides; it only waits while someone loads.
      if (held) {
        if (player.state.playing) {
          _heldPaused = true;
          _partySetPlaying(false);
        }
      } else if (_heldPaused) {
        _heldPaused = false;
        if (shouldPlay) _partySetPlaying(true);
      }
      if (_partyWaitingStart) {
        if (player.state.playing) _partySetPlaying(false);
        // Tell the server where the leader is, so everyone loads that spot.
        if (_dur > 0 && !_partyStarting && (expected - _pos).abs() > 0.4) _partySend('seek');
      } else if (!held && startIn <= 0 && _partyStartTimer?.isActive != true) {
        _partyLeaderCheck(s, expected);
      }
    } else if (_partyStartTimer?.isActive != true) {
      if (shouldPlay != player.state.playing) _partySetPlaying(shouldPlay);
      _partyCorrect(expected, shouldPlay);
    }
    _partyVersion = v;
    _setPartyUi();
  }

  /// This player's check mark: the video is loaded and ready to play, and a
  /// guest is where everyone is. Asks the video engine itself: a player that
  /// was paused before it ever played keeps saying it's loading.
  Future<bool> _partyReadyNow() async {
    var opening = true, full = false;
    double? ahead;
    if (_dur >= 60 && _waitView == null && _failure == null) {
      try {
        final mpv = player.platform as NativePlayer;
        const soon = Duration(milliseconds: 800);
        opening = await mpv.getProperty('seeking').timeout(soon) == 'yes';
        ahead = double.tryParse(await mpv.getProperty('demuxer-cache-duration').timeout(soon));
        full = await mpv.getProperty('demuxer-cache-idle').timeout(soon) == 'yes';
      } catch (_) {
        opening = true;
      }
    }
    if (!mounted) return false;
    final loading = opening || (player.state.playing && player.state.buffering);
    final now = DateTime.now();
    if (loading) {
      _partySteadySince = null;
    } else {
      _partySteadySince ??= now;
    }
    double? spot;
    var slack = PartyLogic.spotSlack;
    final s = _partyState;
    if (_partyGuest && s == null) return false; // not sure yet where everyone is
    if (_partyGuest && s != null && '${s['video_id']}' == a.videoId) {
      final (expected, shouldPlay, startIn) = _partyTarget(s);
      spot = expected;
      if (shouldPlay && startIn <= 0) slack = PartyLogic.catchUpSlack;
    }
    return PartyLogic.ready(
      dur: _dur,
      loading: loading,
      pos: _pos,
      ahead: ahead,
      cacheFull: full,
      steadyFor: _partySteadySince == null ? Duration.zero : now.difference(_partySteadySince!),
      spot: spot,
      slack: slack,
    );
  }

  /// Play or pause for watching together, without it counting as the viewer's own.
  void _partySetPlaying(bool on) {
    if (player.state.playing == on) return;
    _partyExpectPlaying = on;
    _partyExpectAt = DateTime.now();
    on ? player.play() : player.pause();
  }

  /// The player started or stopped: this app's own doing, or the viewer's.
  void _partyPlayingChanged(bool p) {
    final now = DateTime.now();
    final expect = _partyExpectPlaying;
    _partyExpectPlaying = null;
    if (expect == p && _partyExpectAt != null && now.difference(_partyExpectAt!) < const Duration(seconds: 4)) return;
    if (_partyGuest) {
      // Everyone is paused, or waiting for the leader's Play: stay paused.
      final st = _partyState;
      if (p && st != null && _partyStartTimer?.isActive != true && !_partyTarget(st).$2) _partySetPlaying(false);
      if (_started || PartyLogic.byViewer(_lastInputAt, now)) _partyGuestTouched();
      return;
    }
    // The leader's own press: it goes to everyone (even right after this app
    // paused or played for watching together).
    _heldPaused = false;
    if (_partyWaitingStart) {
      if (!p) return;
      _partySetPlaying(false); // everyone starts together, in a moment
      if (PartyLogic.byViewer(_lastInputAt, now)) _partyPressPlay();
      return;
    }
    if (_started || _partyWent) {
      _partyMismatch = 0;
      _partySend(p ? 'play' : 'pause');
    }
  }

  /// The leader's player is the one that counts: if the shared state doesn't
  /// match it two check-ins in a row (a press got lost), send it again.
  void _partyLeaderCheck(Map<String, dynamic> s, double expected) {
    if (!_started || _partyExpectPlaying != null || _heldPaused) {
      _partyMismatch = 0;
      return;
    }
    final fix = PartyLogic.leaderFix(
        serverPlaying: s['playing'] == true, playing: player.state.playing, serverPos: expected, pos: _pos);
    if (fix == null) {
      _partyMismatch = 0;
      return;
    }
    if (++_partyMismatch >= 2) {
      _partyMismatch = 0;
      AppLog.add('Watch together: sent $fix again (the server had missed it)');
      _partySend(fix);
    }
  }

  /// A guest's player drifting from the leader's.
  void _partyCorrect(double expected, bool playing) {
    if (_dur <= 0) return;
    final now = DateTime.now();
    if (player.state.buffering) {
      _partySettleUntil = now.add(const Duration(milliseconds: 1500));
      _partyRate(1.0);
      return;
    }
    if (_partySettleUntil != null && now.isBefore(_partySettleUntil!)) return;
    final drift = expected - _pos; // + behind, - ahead
    if (!playing) {
      _partyRate(1.0);
      if (drift.abs() > 0.4) {
        // Some videos can't stop on the exact spot: don't keep trying.
        if ((expected - _partyLineUpAt).abs() > 0.1) {
          _partyLineUpAt = expected;
          _partyLineUps = 0;
        }
        if (++_partyLineUps > 3) return;
        _partyApply(() => _seekTo(expected));
        _partySettleUntil = now.add(const Duration(seconds: 2));
      }
      return;
    }
    if (drift.abs() > 4) {
      // Too far to catch up smoothly: jump (a little ahead, as loading takes a moment).
      _partyRate(1.0);
      _partyApply(() => _seekTo(expected + (drift > 0 ? 0.4 : 0)));
      _partySettleUntil = now.add(const Duration(seconds: 3));
    } else if (drift.abs() > 0.3) {
      _partyRate(1 + (drift * 0.1).clamp(-0.1, 0.1));
    } else if (drift.abs() < 0.1) {
      _partyRate(1.0);
    }
  }

  void _partyRate(double r) {
    final want = double.parse(r.toStringAsFixed(2));
    if ((player.state.rate - want).abs() > 0.004) player.setRate(want);
  }

  /// Run a change to the player without it counting as the viewer's own.
  void _partyApply(void Function() change) {
    _applyingParty = true;
    _applyClear?.cancel();
    _applyClear = Timer(const Duration(milliseconds: 1500), () => _applyingParty = false);
    change();
  }

  /// A guest pressed play / pause or moved the video: the leader's state wins.
  void _partyGuestTouched() {
    final now = DateTime.now();
    if (_partyNudgedAt == null || now.difference(_partyNudgedAt!).inSeconds > 6) {
      _partyNudgedAt = now;
      final leader = '${_partyState?['leader'] ?? ''}';
      _showToast('${leader.isEmpty ? 'The leader' : leader} controls playback while watching together');
    }
    _partySettleUntil = null;
    Timer(const Duration(milliseconds: 300), _partyTick);
  }

  /// Returns whether the server got it.
  Future<bool> _partySend(String action, {int delayMs = 0, bool withoutWaiting = false}) async {
    final c = _party;
    if (c == null || !c.isHost) return false;
    try {
      final s = await c.sync(
          action: action, position: _pos, delayMs: delayMs, withoutWaiting: withoutWaiting, videoId: a.videoId);
      if (!mounted || _party == null || s['ended'] == true || '${s['video_id']}' != a.videoId) return false;
      if (action == 'play') _partyWaitingStart = false;
      if (PartyLogic.outdated((s['version'] as num?)?.toInt() ?? 0, _partyVersion)) return true;
      _partyState = s;
      _partyFollow(s);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Leader, after opening a title: everyone loads it, and it waits for Play.
  Future<void> _partyLoadMine() async {
    final c = _party;
    if (c == null) return;
    _partyWaitingStart = true;
    _partySetPlaying(false);
    _setPartyUi();
    try {
      final s = await c.load(
        apiToken: app.trackerToken,
        type: a.type,
        metaId: a.metaId,
        videoId: a.videoId,
        title: _title,
        stream: _current.toJson(),
        profileId: app.profileId,
        profileKey: app.profileKeys[app.profileId],
      );
      if (!mounted || _party == null) return;
      _partyLoaded = true;
      _partyState = s;
      _partyVersion = (s['version'] as num?)?.toInt() ?? 0;
      _setPartyUi();
    } catch (e) {
      if (mounted) _showToast('Couldn\'t bring the others along: ${'$e'.replaceFirst('Exception: ', '')}');
      await Future<void>.delayed(const Duration(seconds: 5)); // then it's tried again
      rethrow;
    }
  }

  /// The leader pressed Play while everyone waits to start: the button on the
  /// card, a key, a click or the remote.
  void _partyPressPlay({bool withoutWaiting = false}) {
    if (!_partyWaitingStart || _partyStarting) return;
    final members = _partyMembers;
    if (members.isEmpty) {
      if (_partyFails < 3) {
        _showToast('Still telling the others what to load...');
        return;
      }
      // The server can't be reached: just play it here.
      _partySolo = true;
      _partyWaitingStart = false;
      _setPartyUi();
      _partySetPlaying(true);
      return;
    }
    if (!PartyLogic.mayStart(members, withoutWaiting: withoutWaiting)) {
      final loading = PartyLogic.notReady(members);
      _showToast(loading.any((m) => m['host'] == true)
          ? 'Your video is still loading'
          : 'Still waiting for ${PartyLogic.names(loading)} to load');
      return;
    }
    _partyStartNow(withoutWaiting: withoutWaiting);
  }

  /// Everyone starts in a moment, at the same instant.
  Future<void> _partyStartNow({bool withoutWaiting = false}) async {
    _partyStarting = true;
    final sent = await _partySend('play', delayMs: 2000, withoutWaiting: withoutWaiting);
    _partyStarting = false;
    if (!mounted) return;
    if (!sent) {
      _showToast('Couldn\'t reach the server. Press Play again.');
    } else if (_partyState?['held'] == true) {
      _heldPaused = true; // someone started loading again just now
    } else if (_partyStartTimer?.isActive != true && !player.state.playing) {
      _partySetPlaying(true); // a slow answer: the moment has already passed
    }
    _setPartyUi();
    // The remote was on the card, which is gone now.
    if (sent && Device.isTv) WidgetsBinding.instance.addPostFrameCallback((_) => _tvKey.currentState?.takeFocus());
  }

  void _partyEnded() {
    final wasHost = _party?.isHost == true;
    _partyTimer?.cancel();
    _partyStartTimer?.cancel();
    _party = null;
    _partyWaitingStart = false;
    _partyLoaded = _partyWent = false;
    _partyRate(1.0);
    PartySession.instance.clear();
    _setPartyUi();
    _showToast(wasHost ? 'Watch together ended' : 'The watch-together session ended');
    if (!wasHost) {
      Timer(const Duration(seconds: 2), () {
        if (mounted) Navigator.of(context).maybePop();
      });
    }
    setState(() {});
  }

  /// The Watch together button.
  Future<void> _partyButton(BuildContext ctx) async {
    if (_party != null) {
      final s = _partyState ?? await _party!.sync();
      if (!ctx.mounted || _party == null) return;
      await showPartyPanel(ctx, _party!, s, onEnd: () async {
        await _party?.end();
        _partyEnded();
      });
      return;
    }
    if (app.tracker == null || !app.trackerFeatures.contains('party')) {
      _showToast('Watch together needs your server (update it first)');
      return;
    }
    _showToast('Starting watch together...');
    try {
      final (c, s) = await PartyClient.start(app,
          type: a.type, metaId: a.metaId, videoId: a.videoId, title: _title, stream: _current.toJson());
      if (!mounted) return;
      PartySession.instance.begin(c, s);
      setState(() {
        _party = c;
        _partyVersion = (s['version'] as num?)?.toInt() ?? 0;
        _partyState = s;
        // Started mid-video: it stays paused while people join and load it,
        // until you press Play.
        _partyWaitingStart = _partyLoaded = true;
      });
      _partySetPlaying(false);
      _partyStartPolling();
      if (ctx.mounted) {
        await showPartyPanel(ctx, c, s, onEnd: () async {
          await _party?.end();
          _partyEnded();
        });
        // TV: from the menu to the card.
        if (mounted) _tvKey.currentState?.closeMenu();
      }
    } catch (e) {
      _showToast('Couldn\'t start watch together: ${'$e'.replaceFirst('Exception: ', '')}');
    }
  }

  /// Before the start: who's here and who has loaded it (a check mark each),
  /// for everyone, with Play for the leader.
  Widget _partyStartCard(Map<String, dynamic> ui) {
    final members = (ui['members'] as List).cast<Map>();
    final host = _party?.isHost == true;
    final leader = '${ui['leader']}'.isEmpty ? 'the leader' : '${ui['leader']}';
    final loading = PartyLogic.notReady(members);
    final alone = members.length == 1;
    final allReady = members.isNotEmpty && loading.isEmpty;
    final offline = members.isEmpty && ui['offline'] == true;
    final String title, line;
    if (members.isEmpty) {
      title = offline ? 'Can\'t reach your server' : 'Getting everyone together...';
      line = offline ? 'Play goes ahead here, without the others.' : '';
    } else if (!allReady) {
      title = 'Loading it for everyone';
      line = 'Waiting for ${PartyLogic.names(loading)}. '
          '${host ? 'You press Play once everyone has a check mark.' : '$leader presses Play after that.'}';
    } else if (alone) {
      title = 'Nobody has joined yet';
      line = 'They join with code ${_partyState?['code'] ?? ''}. It stays paused until you press Play.';
    } else {
      title = 'Everyone\'s ready';
      line = host ? 'Press Play when you want to start.' : 'Waiting for $leader to press Play.';
    }
    Widget? button;
    if (offline && host) {
      button = _partyPlayButton('Play', _partyPressPlay);
    } else if (ui['canPlay'] == true) {
      button = _partyPlayButton(alone ? 'Play' : 'Play for everyone', _partyPressPlay);
    } else if (ui['canLeaveOut'] == true) {
      button = OutlinedButton(
        focusNode: Device.isTv ? _partyFocus : null,
        style: OutlinedButton.styleFrom(foregroundColor: Colors.white),
        onPressed: () => _partyPressPlay(withoutWaiting: true),
        child: Text('Start without ${PartyLogic.names(loading)}${Device.isTv ? '  (press ▲, then OK)' : ''}'),
      );
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {}, // a tap beside the button isn't one on the video
            child: Card(
              color: Colors.black87,
              child: Container(
                constraints: const BoxConstraints(minWidth: 320, maxWidth: 440),
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(title,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 14),
                  for (final m in members)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(m['ready'] == true ? Icons.check_circle : Icons.hourglass_top,
                            size: 22, color: m['ready'] == true ? Colors.greenAccent : Colors.white54),
                        const SizedBox(width: 10),
                        Flexible(
                          child: Text(
                              '${m['name']}${m['host'] == true ? ' (leader)' : ''}${m['ready'] == true ? '' : '  loading...'}',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  color: m['ready'] == true ? Colors.white : Colors.white70, fontSize: 16)),
                        ),
                      ]),
                    ),
                  if (line.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text(line, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
                  ],
                  if (button != null) ...[
                    const SizedBox(height: 16),
                    // PC and phone: the keyboard stays with the player.
                    ExcludeFocus(excluding: !Device.isTv, child: button),
                  ],
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _partyPlayButton(String label, VoidCallback onTap) => FilledButton.icon(
        focusNode: Device.isTv ? _partyFocus : null,
        icon: const Icon(Icons.play_arrow),
        label: Text(label),
        onPressed: onTap,
      );

  /// Watching together, over the video: the card before the start, and later
  /// who everyone is waiting for.
  Widget _partyOverlay() => ValueListenableBuilder<Map<String, dynamic>?>(
        valueListenable: _partyUi,
        builder: (context, ui, _) {
          if (ui == null) return const SizedBox.shrink();
          final waiting = (ui['waiting'] as List).cast<String>();
          if (ui['startWait'] == true) return _partyStartCard(ui);
          final text = waiting.isNotEmpty
              ? 'Waiting for ${waiting.join(', ')} to load...'
              : ui['startsIn'] == true
                  ? 'Starting together...'
                  : null;
          if (text == null) return const SizedBox.shrink();
          return Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 24),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(24)),
                child: Text(text, style: const TextStyle(color: Colors.white, fontSize: 16)),
              ),
            ),
          );
        },
      );

  void _seekTo(double seconds) =>
      player.seek(Duration(milliseconds: seconds <= 0 ? 0 : (seconds * 1000).round()));

  // ---------------- dialogs ----------------

  Future<void> _showTracks(BuildContext ctx) async {
    final tracks = player.state.tracks;
    final current = player.state.track;
    final subsFuture = app.addons.subtitles(app.manifests, a.type, a.videoId,
        filename: _current.filename);

    await showDialog<void>(
      context: ctx,
      builder: (dctx) => AlertDialog(
        title: const Text('Audio & subtitles'),
        content: SizedBox(
          width: 520,
          height: 480,
          child: ListView(children: [
            const ListTile(title: Text('Audio', style: TextStyle(fontWeight: FontWeight.bold))),
            for (final t in tracks.audio.where((t) => t.id != 'auto' && t.id != 'no'))
              RadioListTile<String>(
                // Start the remote on the track that's playing.
                autofocus: t.id == current.audio.id,
                value: t.id,
                groupValue: current.audio.id,
                title: Text(_trackName(t.title, t.language, t.id)),
                onChanged: (_) {
                  player.setAudioTrack(t);
                  _pickedAudioId = t.id;
                  final code = _codeOf(t.language, t.title);
                  if (code != null) _rememberForShow(audio: code);
                  // Switched to/from your language: subtitles follow.
                  if (app.subsOnlyForeign) {
                    final all = player.state.tracks;
                    _decideSubs(all.subtitle.where((x) => x.id != 'auto' && x.id != 'no').toList(),
                        _audioIsMine(const [], t));
                  }
                  Navigator.pop(dctx);
                },
              ),
            const Divider(),
            const ListTile(
                title: Text('Subtitles', style: TextStyle(fontWeight: FontWeight.bold))),
            RadioListTile<String>(
              value: 'no',
              groupValue: current.subtitle.id,
              title: const Text('Off'),
              onChanged: (_) {
                player.setSubtitleTrack(SubtitleTrack.no());
                _rememberForShow(subtitle: 'off');
                Navigator.pop(dctx);
              },
            ),
            for (final t in tracks.subtitle.where((t) => t.id != 'auto' && t.id != 'no'))
              RadioListTile<String>(
                value: t.id,
                groupValue: current.subtitle.id,
                title: Text(_trackName(t.title, t.language, t.id)),
                onChanged: (_) {
                  player.setSubtitleTrack(t);
                  final code = _codeOf(t.language, t.title);
                  if (code != null) _rememberForShow(subtitle: code);
                  Navigator.pop(dctx);
                },
              ),
            FutureBuilder<List<SubtitleItem>>(
              future: subsFuture,
              builder: (context, snap) {
                if (!snap.hasData) {
                  return const ListTile(title: Text('Looking for more subtitles...'));
                }
                final subs = snap.data!;
                if (subs.isEmpty) return const SizedBox();
                return Column(children: [
                  const ListTile(title: Text('From your subtitle addons')),
                  for (final s in subs)
                    ListTile(
                      leading: const Icon(Icons.closed_caption_outlined),
                      title: Text(s.lang),
                      onTap: () {
                        player.setSubtitleTrack(
                            SubtitleTrack.uri(s.url, title: s.lang, language: s.lang));
                        final code = _codeOf(s.lang, s.lang);
                        if (code != null) _rememberForShow(subtitle: code);
                        Navigator.pop(dctx);
                      },
                    ),
                ]);
              },
            ),
          ]),
        ),
      ),
    );
  }

  String _trackName(String? title, String? lang, String id) {
    final parts = [lang, title].whereType<String>().where((s) => s.isNotEmpty);
    return parts.isEmpty ? 'Track $id' : parts.join(' - ');
  }

  /// Saves a mark for this episode, plus a season-wide copy that other
  /// episodes fall back on when they have no time of their own.
  Future<void> _saveMark(TrackerClient t, ({String metaId, int? season, int? episode}) ids, String kind,
      double start, double? end) async {
    if (ids.season != null && ids.episode != null) {
      await t.saveSkip(ids.metaId, kind: kind, season: ids.season, episode: ids.episode, start: start, end: end);
    }
    await t.saveSkip(ids.metaId, kind: kind, season: ids.season, start: start, end: end);
  }

  Future<void> _showMarkSkip(BuildContext ctx) async {
    final t = app.tracker;
    if (t == null) {
      _showToast('Connect your tracker in Settings to save skip times');
      return;
    }
    final ids = _ids;
    final isSeries = ids.season != null || ids.episode != null;
    final now = _pos;

    final choice = await showDialog<String>(
      context: ctx,
      builder: (dctx) => SimpleDialog(
        title: Text('Mark at ${fmtTime(now)}'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dctx, 'intro-start'),
            child: const Text('Intro starts here'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dctx, 'intro-end'),
            child: Text(_markedIntroStart == null
                ? 'Intro ends here (starts at 0:00)'
                : 'Intro ends here (starts at ${fmtTime(_markedIntroStart!)})'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dctx, 'outro'),
            child: const Text('Credits start here'),
          ),
          if (isSeries)
            const Padding(
              padding: EdgeInsets.fromLTRB(24, 12, 24, 0),
              child: Text('Saved for this episode, and used on other episodes of this '
                  'season until they have their own time.',
                  style: TextStyle(fontSize: 12)),
            ),
        ],
      ),
    );
    if (choice == null) return;
    try {
      switch (choice) {
        case 'intro-start':
          _markedIntroStart = now;
          _showToast('Intro start marked. Now mark where it ends.');
          return;
        case 'intro-end':
          final start = _markedIntroStart ?? 0;
          if (now <= start) {
            _showToast('The end has to be after the start');
            return;
          }
          await _saveMark(t, ids, 'intro', start, now);
          _skips = (_skips ?? (SkipTimes()..chapters = _chapterSkips))..intro = Segment(start, now, 'you');
          _markedIntroStart = null;
          _showToast('Intro saved');
          SkipDbShare.submit(
                  metaId: ids.metaId, kind: 'intro', season: ids.season, episode: ids.episode,
                  start: start, end: now, duration: _dur)
              .then((m) {
            if (m != null) _showToast(m);
          });
        case 'outro':
          await _saveMark(t, ids, 'outro', now, null);
          _skips = (_skips ?? (SkipTimes()..chapters = _chapterSkips))..outro = Segment(now, null, 'you');
          _showToast('Credits saved');
          SkipDbShare.submit(
                  metaId: ids.metaId, kind: 'outro', season: ids.season, episode: ids.episode,
                  start: now, duration: _dur)
              .then((m) {
            if (m != null) _showToast(m);
          });
      }
    } catch (e) {
      _showToast('Couldn\'t save: $e');
    }
  }

  // ---------------- remote focus on the cards (TV) ----------------

  final _tvKey = GlobalKey<TvPlayerControlsState>();
  final _cardFocus = FocusNode(debugLabel: 'card');
  final _catchUpFocus = FocusNode(debugLabel: 'catch-up');
  final _partyFocus = FocusNode(debugLabel: 'party');
  String? _tvCard;
  bool _tvCatchUp = false;

  /// A card with buttons gets the remote when it shows, and the player gets
  /// it back when the card goes.
  void _tvFocus() {
    final o = _overlay.value;
    final card = o.failure != null
        ? 'failure'
        : o.wait != null
            ? 'wait'
            : o.sleeping
                ? 'sleep'
                : o.stillWatching
                    ? 'still'
                    // Only once everyone has loaded it, so an early OK
                    // doesn't leave someone behind.
                    : _partyUi.value?['canPlay'] == true && _tvKey.currentState?.menuOpen != true
                        ? 'party'
                        : null;
    final catchUp = o.catchUp != null;
    if (card == _tvCard && catchUp == _tvCatchUp) return;
    final gone = (card == null && _tvCard != null) || (!catchUp && _tvCatchUp);
    final shown = card != null && card != _tvCard;
    _tvCard = card;
    _tvCatchUp = catchUp;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
      if (shown) {
        (_tvCard == 'party' ? _partyFocus : _cardFocus).requestFocus();
      } else if (gone && _tvCard == null) {
        _tvKey.currentState?.takeFocus();
      }
    });
  }

  // ---------------- UI ----------------

  Widget _floatingButtons() {
    return ValueListenableBuilder<_Overlay>(
      valueListenable: _overlay,
      builder: (context, o, _) {
        return Stack(children: [
          if (o.toast != null)
            Positioned(
              top: 70,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  decoration: BoxDecoration(
                      color: Colors.black87, borderRadius: BorderRadius.circular(8)),
                  child: Text(o.toast!, style: const TextStyle(color: Colors.white)),
                ),
              ),
            ),
          if (o.wait != null && o.failure == null) Center(child: _waitCard(o.wait!)),
          if (o.failure != null)
            Center(
              child: Card(
                color: Colors.black87,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.error_outline, color: Colors.white, size: 40),
                    const SizedBox(height: 12),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: Text(o.failure!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white, fontSize: 16)),
                    ),
                    const SizedBox(height: 16),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      TextButton(
                        onPressed: () => Navigator.of(context).maybePop(),
                        child: const Text('Back'),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        focusNode: Device.isTv ? _cardFocus : null,
                        onPressed: _chooseStream,
                        icon: Icon(_live != null ? Icons.refresh : Icons.list),
                        label: Text(_live != null ? 'Try again' : 'Choose a stream'),
                      ),
                    ]),
                  ]),
                ),
              ),
            ),
          if (o.sleeping)
            Center(
              child: Card(
                color: Colors.black87,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.bedtime, color: Colors.white, size: 40),
                    const SizedBox(height: 12),
                    const Text('Sleep timer: paused. Good night!',
                        style: TextStyle(color: Colors.white, fontSize: 16)),
                    const SizedBox(height: 16),
                    FilledButton(
                      focusNode: Device.isTv ? _cardFocus : null,
                      onPressed: () {
                        _sleeping = false;
                        _restoreVolume();
                        if (_live != null) {
                          _retune(); // back to what's on now
                        } else if (_dur > 0 && _pos >= _dur - 1 && _nextVideo != null) {
                          _goNext(); // stopped at the end of an episode
                        } else {
                          player.play();
                        }
                        _onTick();
                      },
                      child: const Text('Keep watching'),
                    ),
                  ]),
                ),
              ),
            ),
          if (_party != null) Positioned.fill(child: _partyOverlay()),
          if (o.stillWatching) Center(child: _stillWatchingCard()),
          if (o.catchUp != null)
            Positioned(left: 32, top: 70, child: _catchUpCard(o.catchUp!)),
          if (o.countdown != null && _nextVideo != null)
            Positioned(right: 32, bottom: 96, child: _upNextCard(_nextVideo!, o.countdown!)),
          Positioned(
            right: 32,
            bottom: 96,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (o.skipLabel != null)
                _overlayButton(o.skipLabel!, Icons.fast_forward, () => _seekTo(o.skipTo!)),
              if (o.showNext) ...[
                const SizedBox(width: 12),
                _overlayButton('Next episode', Icons.skip_next, _goNext),
              ],
            ]),
          ),
        ]);
      },
    );
  }

  Widget _upNextCard(Episode next, int seconds) {
    return Card(
      color: Colors.black.withValues(alpha: 0.85),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 420,
        child: Row(children: [
          SizedBox(
            width: 160,
            height: 96,
            child: next.thumbnail == null
                ? Container(color: Colors.white10)
                : Image.network(next.thumbnail!,
                    fit: BoxFit.cover,
                    errorBuilder: (context, error, stack) => Container(color: Colors.white10)),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Up next · playing in $seconds',
                    style: const TextStyle(color: Colors.white70, fontSize: 12)),
                const SizedBox(height: 2),
                Text('${episodeLabel(next.season, next.episode)}  ${next.title}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                Row(children: [
                  FilledButton(
                    style: FilledButton.styleFrom(
                        backgroundColor: Colors.white, foregroundColor: Colors.black),
                    onPressed: _goNext,
                    child: const Text('Play now'),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: _cancelUpNext,
                    child: const Text('Cancel', style: TextStyle(color: Colors.white)),
                  ),
                ]),
              ]),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _overlayButton(String label, IconData icon, VoidCallback onTap) {
    return FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: Colors.white,
        foregroundColor: Colors.black,
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
      icon: Icon(icon),
      label: Text(label),
      onPressed: onTap,
    );
  }

  /// Fire TV / Android TV remote.
  Widget _tvControls(BuildContext ctx) => TvPlayerControls(
        key: _tvKey,
        player: player,
        onUp: () {
          if (_partyUi.value?['canLeaveOut'] == true) {
            _partyFocus.requestFocus();
            return true;
          }
          if (_overlay.value.catchUp == null) return false;
          _catchUpTimer?.cancel(); // answering: don't take it away
          _catchUpFocus.requestFocus();
          return true;
        },
        cardFocused: () => _cardFocus.hasFocus || _catchUpFocus.hasFocus || _partyFocus.hasFocus,
        title: _title,
        onChannel: _live == null || _live!.all.length < 2 ? null : _changeChannel,
        onSelect: () {
          final o = _overlay.value;
          if (o.stillWatching) {
            _keepWatching();
            return true;
          }
          if (_partyWaitingStart) {
            _partyPressPlay();
            return true;
          }
          if (o.skipLabel != null && o.skipTo != null) {
            _seekTo(o.skipTo!);
            return true;
          }
          if ((o.countdown != null || o.showNext) && _nextVideo != null) {
            _goNext();
            return true;
          }
          return false;
        },
        actions: [
          if (_live != null) TvAction('Start over', Icons.replay, _startOver),
          TvAction('Audio & subtitles', Icons.subtitles_outlined, () => _showTracks(ctx)),
          if (_nextVideo != null) TvAction('Next episode', Icons.skip_next, _goNext),
          if (_hasEpisodes) TvAction('Episodes', Icons.video_library_outlined, () => _showEpisodes(ctx)),
          TvAction('Other stream', Icons.swap_horiz, () {
            if (_queue.isNotEmpty) {
              _failover('', manual: true);
            } else {
              _chooseStream();
            }
          }),
          TvAction('Stream info', Icons.info_outline, () => showStreamInfo(ctx, player, _current, onGarbled: _garbled)),
          if (_live == null)
            TvAction(_party != null ? 'Watching together' : 'Watch together', Icons.groups, () => _partyButton(ctx)),
          TvAction('Playback', Icons.tune, () => _showPlaybackSettings(ctx)),
          TvAction('Sleep timer', app.sleepTimerOn ? Icons.bedtime : Icons.bedtime_outlined,
              () => _showSleepTimer(ctx)),
        ],
      );

  /// Phone / tablet: touch controls with swipe gestures.
  MaterialVideoControlsThemeData _mobileTheme(BuildContext ctx) => MaterialVideoControlsThemeData(
        seekBarPositionColor: Color(app.seekBarColor),
        seekBarThumbColor: Color(app.seekBarColor),
        seekBarColor: Colors.white30,
        seekBarBufferColor: Colors.white60,
        seekBarHeight: 4,
        seekBarThumbSize: 14,
        // Swipe left side for brightness, right side for volume, double-tap to skip.
        brightnessGesture: true,
        volumeGesture: true,
        seekGesture: true,
        seekOnDoubleTap: true,
        automaticallyImplySkipNextButton: false,
        automaticallyImplySkipPreviousButton: false,
        topButtonBar: [
          MaterialCustomButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => Navigator.of(ctx).maybePop(),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(_title,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 16)),
          ),
          if (_hasEpisodes)
            MaterialCustomButton(
              icon: const Icon(Icons.video_library_outlined),
              onPressed: () => _showEpisodes(ctx),
            ),
          if (_live != null) ...[
            MaterialCustomButton(icon: const Icon(Icons.replay), onPressed: _startOver),
            if (_live!.all.length > 1) ...[
              MaterialCustomButton(icon: const Icon(Icons.keyboard_arrow_up), onPressed: () => _changeChannel(1)),
              MaterialCustomButton(icon: const Icon(Icons.keyboard_arrow_down), onPressed: () => _changeChannel(-1)),
            ],
          ],
          if (_live == null)
            MaterialCustomButton(
              icon: Icon(_party != null ? Icons.groups : Icons.groups_outlined),
              onPressed: () => _partyButton(ctx),
            ),
          // The TV app a video is cast to saves progress: not for channels.
          if (_live == null)
            MaterialCustomButton(
              icon: const Icon(Icons.cast),
              onPressed: () => _castFromPlayer(ctx),
            ),
          MaterialCustomButton(
            icon: const Icon(Icons.info_outline),
            onPressed: () => showStreamInfo(ctx, player, _current, onGarbled: _garbled),
          ),
          MaterialCustomButton(
            icon: const Icon(Icons.subtitles_outlined),
            onPressed: () => _showTracks(ctx),
          ),
          MaterialCustomButton(
            icon: const Icon(Icons.tune),
            onPressed: () => _showPlaybackSettings(ctx),
          ),
          MaterialCustomButton(
            icon: const Icon(Icons.swap_horiz),
            onPressed: () {
              if (_queue.isNotEmpty) {
                _failover('', manual: true);
              } else {
                _chooseStream();
              }
            },
          ),
        ],
        bottomButtonBar: [
          const MaterialPositionIndicator(),
          const Spacer(),
          MaterialCustomButton(
            icon: Icon(app.sleepTimerOn ? Icons.bedtime : Icons.bedtime_outlined),
            onPressed: () => _showSleepTimer(ctx),
          ),
          if (_nextVideo != null)
            MaterialCustomButton(icon: const Icon(Icons.skip_next), onPressed: _goNext),
        ],
      );

  MaterialDesktopVideoControlsThemeData _desktopTheme(BuildContext ctx) =>
      MaterialDesktopVideoControlsThemeData(
        modifyVolumeOnScroll: false,
        // Clicks are handled in build(): one click plays/pauses, a double
        // click goes full screen (without the pause flicker in between).
        playAndPauseOnTap: false,
        toggleFullscreenOnDoublePress: false,
        keyboardShortcuts: _desktopKeys(),
        // A bright bar on a dark track so it's easy to see over any picture.
        seekBarPositionColor: Color(app.seekBarColor),
        seekBarThumbColor: Color(app.seekBarColor),
        seekBarColor: Colors.white24,
        seekBarBufferColor: Colors.white54,
        seekBarHeight: 5,
        seekBarHoverHeight: 8,
        seekBarThumbSize: 14,
        topButtonBar: [
          MaterialDesktopCustomButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => Navigator.of(ctx).maybePop(),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(_title,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 16)),
          ),
        ],
        bottomButtonBar: [
          const MaterialDesktopPlayOrPauseButton(),
          const MaterialDesktopVolumeButton(),
          const MaterialDesktopPositionIndicator(),
          const Spacer(),
          if (_hasEpisodes)
            MaterialDesktopCustomButton(
              icon: const Icon(Icons.video_library_outlined),
              onPressed: () => _showEpisodes(ctx),
            ),
          if (_live != null) ...[
            _labelled('Start over', Icons.replay, _startOver),
            if (_live!.all.length > 1) ...[
              _labelled('Channel up (Page Up)', Icons.keyboard_arrow_up, () => _changeChannel(1)),
              _labelled('Channel down (Page Down)', Icons.keyboard_arrow_down, () => _changeChannel(-1)),
            ],
          ],
          if (_live == null)
            MaterialDesktopCustomButton(
              icon: Icon(_party != null ? Icons.groups : Icons.groups_outlined),
              onPressed: () => _partyButton(ctx),
            ),
          if (_live == null)
            MaterialDesktopCustomButton(
              icon: const Icon(Icons.cast),
              onPressed: () => _castFromPlayer(ctx),
            ),
          MaterialDesktopCustomButton(
            icon: const Icon(Icons.info_outline),
            onPressed: () => showStreamInfo(ctx, player, _current, onGarbled: _garbled),
          ),
          MaterialDesktopCustomButton(
            icon: const Icon(Icons.subtitles_outlined),
            onPressed: () => _showTracks(ctx),
          ),
          MaterialDesktopCustomButton(
            icon: const Icon(Icons.tune),
            onPressed: () => _showPlaybackSettings(ctx),
          ),
          MaterialDesktopCustomButton(
            icon: Icon(app.sleepTimerOn ? Icons.bedtime : Icons.bedtime_outlined),
            onPressed: () => _showSleepTimer(ctx),
          ),
          if (_live == null)
            MaterialDesktopCustomButton(
              icon: const Icon(Icons.more_time),
              onPressed: () => _showMarkSkip(ctx),
            ),
          MaterialDesktopCustomButton(
            icon: const Icon(Icons.swap_horiz),
            onPressed: () {
              if (_queue.isNotEmpty) {
                _failover('', manual: true);
              } else {
                _chooseStream();
              }
            },
          ),
          if (Desktop.supported)
            MaterialDesktopCustomButton(
              icon: const Icon(Icons.picture_in_picture_alt_outlined),
              onPressed: _enterMini,
            ),
          if (Desktop.supported)
            ValueListenableBuilder<bool>(
              valueListenable: Desktop.instance.fullScreen,
              builder: (_, full, __) => MaterialDesktopCustomButton(
                icon: Icon(full ? Icons.fullscreen_exit : Icons.fullscreen),
                onPressed: _toggleFullscreen,
              ),
            )
          else
            const MaterialDesktopFullscreenButton(),
        ],
      );

  Widget _labelled(String tip, IconData icon, VoidCallback onTap) =>
      Tooltip(message: tip, child: MaterialDesktopCustomButton(icon: Icon(icon), onPressed: onTap));

  /// The player's own keys (same as media_kit's), except that L (not I) skips ahead
  /// 10 s, so I stays free for stream info, and F, F11 and Esc
  /// follow the window: F toggles full screen like a double click, F11
  /// toggles cinema mode, and Esc leaves either.
  Map<ShortcutActivator, VoidCallback> _desktopKeys() {
    void seekBy(int seconds) {
      // Below zero the video engine counts from the end.
      final to = player.state.position + Duration(seconds: seconds);
      player.seek(to < Duration.zero ? Duration.zero : to);
    }

    void volumeBy(double d) => player.setVolume((player.state.volume + d).clamp(0.0, 100.0));
    return {
      const SingleActivator(LogicalKeyboardKey.mediaPlay): () => player.play(),
      const SingleActivator(LogicalKeyboardKey.mediaPause): () => player.pause(),
      const SingleActivator(LogicalKeyboardKey.mediaPlayPause): () => player.playOrPause(),
      const SingleActivator(LogicalKeyboardKey.mediaTrackNext): () => player.next(),
      const SingleActivator(LogicalKeyboardKey.mediaTrackPrevious): () => player.previous(),
      const SingleActivator(LogicalKeyboardKey.space): () => player.playOrPause(),
      const SingleActivator(LogicalKeyboardKey.keyJ): () => seekBy(-10),
      const SingleActivator(LogicalKeyboardKey.keyL): () => seekBy(10),
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () => seekBy(-2),
      const SingleActivator(LogicalKeyboardKey.arrowRight): () => seekBy(2),
      const SingleActivator(LogicalKeyboardKey.arrowUp): () => volumeBy(5),
      const SingleActivator(LogicalKeyboardKey.arrowDown): () => volumeBy(-5),
      const SingleActivator(LogicalKeyboardKey.keyF): _toggleFullscreen,
      const SingleActivator(LogicalKeyboardKey.f11): _toggleAppFullscreen,
      const SingleActivator(LogicalKeyboardKey.keyU): _toggleUpscale,
      const SingleActivator(LogicalKeyboardKey.escape): _leaveFullscreen,
      if (_live != null) ...{
        const SingleActivator(LogicalKeyboardKey.pageUp): () => _changeChannel(1),
        const SingleActivator(LogicalKeyboardKey.pageDown): () => _changeChannel(-1),
      },
    };
  }

  // ---------------- clicks & full screen (PC) ----------------

  Timer? _clickTimer;
  DateTime? _lastClickAt;
  Offset? _lastClickPos;

  /// Leave this much at the bottom alone: the seek bar and the button row.
  static const _controlsZone = 110.0;

  /// One click plays/pauses, a double click toggles full screen. The pause
  /// waits a moment so a double click doesn't also pause and play.
  void _onVideoClick(TapUpDetails d, double height) {
    if (d.localPosition.dy > height - _controlsZone) return;
    final now = DateTime.now();
    final last = _lastClickAt;
    final lastPos = _lastClickPos;
    if (last != null &&
        lastPos != null &&
        now.difference(last) < kDoubleTapTimeout &&
        (d.globalPosition - lastPos).distance < kDoubleTapSlop) {
      _clickTimer?.cancel();
      _clickTimer = null;
      _lastClickAt = null;
      _toggleFullscreen();
      return;
    }
    _lastClickAt = now;
    _lastClickPos = d.globalPosition;
    _clickTimer?.cancel();
    _clickTimer = Timer(kDoubleTapTimeout, () {
      _clickTimer = null;
      // Waiting to start together: only Play itself starts everyone, not a
      // stray click on the picture.
      if (mounted && !_partyWaitingStart) player.playOrPause();
    });
  }

  /// Double click, F and the full-screen button. What you see is whether the
  /// window covers the screen, so that's what this flips: in cinema mode it
  /// leaves full screen instead of doing nothing.
  Future<void> _toggleFullscreen() async {
    final v = _videoKey.currentState;
    if (v == null) return;
    if (v.isFullscreen()) return v.exitFullscreen();
    if (Desktop.supported && Desktop.instance.fullScreen.value) {
      return Desktop.instance.setAppFullScreen(false);
    }
    return v.enterFullscreen();
  }

  /// Esc: out of the player's full screen and cinema mode.
  Future<void> _leaveFullscreen() async {
    final v = _videoKey.currentState;
    if (v != null && v.isFullscreen()) await v.exitFullscreen();
    if (Desktop.supported && Desktop.instance.fullScreen.value) {
      await Desktop.instance.setAppFullScreen(false);
    }
  }

  /// F11 in the player: cinema mode on or off.
  Future<void> _toggleAppFullscreen() async {
    if (!Desktop.supported) return;
    if (Desktop.instance.fullScreen.value) return _leaveFullscreen();
    return Desktop.instance.setAppFullScreen(true);
  }

  @override
  Widget build(BuildContext context) {
    if (_mini) return _miniView();
    final desktop = Platform.isWindows || Platform.isLinux || Platform.isMacOS;
    final video = Video(
      key: _videoKey,
      controller: controller,
      subtitleViewConfiguration: _subConfig(),
      // On Windows the window's full screen goes through Desktop, so the
      // player's full screen and cinema mode (F11) work together.
      onEnterFullscreen: Desktop.supported ? Desktop.instance.enterVideoFullScreen : defaultEnterNativeFullscreen,
      onExitFullscreen: Desktop.supported ? Desktop.instance.exitVideoFullScreen : defaultExitNativeFullscreen,
      // Extra keys on top of the player's built-in ones. Placed inside the
      // controls so they also work in fullscreen.
      controls: (state) => CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyC): _toggleSubtitles,
          const SingleActivator(LogicalKeyboardKey.keyI): () => showStreamInfo(context, player, _current, onGarbled: _garbled),
          const SingleActivator(LogicalKeyboardKey.keyZ): () => _nudgeSubDelay(-0.1),
          const SingleActivator(LogicalKeyboardKey.keyX): () => _nudgeSubDelay(0.1),
          const SingleActivator(LogicalKeyboardKey.bracketLeft): () => _stepSpeed(-1),
          const SingleActivator(LogicalKeyboardKey.bracketRight): () => _stepSpeed(1),
        },
        // Mouse wheel anywhere over the video changes the volume.
        child: Listener(
          onPointerSignal: (e) {
            if (e is! PointerScrollEvent || e.scrollDelta.dy == 0) return;
            GestureBinding.instance.pointerSignalResolver.register(e, (ev) {
              final dy = (ev as PointerScrollEvent).scrollDelta.dy;
              _changeVolume(dy < 0 ? 5 : -5);
            });
          },
          child: _clickable(desktop && !Device.isTv, Stack(children: [
            if (Device.isTv)
              Positioned.fill(child: _floatingButtons())
            else ...[
              desktop ? MaterialDesktopVideoControls(state) : MaterialVideoControls(state),
              // Hover the seek bar to see the picture there.
              if (desktop)
                Positioned.fill(
                    child: SeekPreview(player: player, url: _current.url, headers: _current.requestHeaders)),
              Positioned.fill(child: _floatingButtons()),
            ],
            if (Device.isTv) Positioned.fill(child: _tvControls(context)),
          ])),
        ),
      ),
    );
    // Phone picture-in-picture: just the picture, no controls.
    if (Device.touch) {
      return ValueListenableBuilder<bool>(
        valueListenable: Device.inPip,
        builder: (context, pip, child) => pip
            ? ColoredBox(
                color: Colors.black,
                child: Video(controller: controller, controls: NoVideoControls),
              )
            : child!,
        child: _scaffold(context, desktop, video),
      );
    }
    return _scaffold(context, desktop, video);
  }

  /// PC: click the picture to play/pause, double-click for full screen.
  /// Buttons on top still get their own clicks.
  Widget _clickable(bool on, Widget child) {
    if (!on) return child;
    return LayoutBuilder(
      builder: (context, box) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (d) => _onVideoClick(d, box.maxHeight),
        child: child,
      ),
    );
  }

  Widget _scaffold(BuildContext context, bool desktop, Widget video) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: desktop
          ? MaterialDesktopVideoControlsTheme(
              normal: _desktopTheme(context),
              fullscreen: _desktopTheme(context),
              child: video,
            )
          : Device.isTv
              ? video
              : MaterialVideoControlsTheme(
                  normal: _mobileTheme(context),
                  fullscreen: _mobileTheme(context),
                  child: video,
                ),
    );
  }

  // ---- controlled from a phone ("Play on TV") ----

  @override
  Map<String, dynamic> remoteState() => {
        'title': _title,
        'playing': player.state.playing,
        'position': _pos,
        'duration': _dur,
      };

  @override
  void remoteCommand(Map<String, dynamic> cmd) {
    if (!mounted) return;
    _noteInput(); // a press on the phone remote counts as you being there
    if (_askingStill && (cmd['action'] == 'resume' || cmd['action'] == 'toggle')) {
      _keepWatching();
      return;
    }
    switch (cmd['action']) {
      case 'pause':
        player.pause();
      case 'resume':
        player.play();
      case 'toggle':
        player.playOrPause();
      case 'seek':
        final by = (cmd['seconds'] as num?)?.toDouble() ?? 0;
        _seekTo((_pos + by).clamp(0, _dur > 0 ? _dur - 1 : double.infinity).toDouble());
      case 'skip':
        final o = _overlay.value;
        if (o.skipLabel != null && o.skipTo != null) _seekTo(o.skipTo!);
      case 'next':
        if (_live != null) _changeChannel(1);
        if (_nextVideo != null) _goNext();
      case 'stop':
        Navigator.of(context).maybePop();
    }
  }

  @override
  void dispose() {
    _sizer.dispose();
    _partyTimer?.cancel();
    _applyClear?.cancel();
    _partyStartTimer?.cancel();
    if (_party != null) {
      PartySession.instance.playerAttached(false);
      // The leader closing the player pauses everyone (the session stays, so
      // they can pick something else). Guests go back to the lobby.
      if (_party!.isHost && !_goingNext) {
        _party!.sync(action: 'pause', position: _pos, videoId: a.videoId).catchError((_) => <String, dynamic>{});
      }
    }
    _partyUi.dispose();
    if (Device.touch) Device.setPipReady(false);
    if (RemoteTarget.current == this) RemoteTarget.current = null;
    HardwareKeyboard.instance.removeHandler(_onAnyKey);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onAnyPointer);
    if (Device.isTv && app.matchFrameRate) Device.matchFrameRate(0);
    if (Device.touch) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      SystemChrome.setPreferredOrientations(const []);
    }
    if (_mini) Desktop.instance.exitMini();
    _saveProgress();
    _saveTimer?.cancel();
    _countdownTimer?.cancel();
    _watchdog?.cancel();
    _errorGrace?.cancel();
    _stallTimer?.cancel();
    _reconnectTimer?.cancel();
    _waitTimer?.cancel();
    _progressTimer?.cancel();
    _toastTimer?.cancel();
    _clickTimer?.cancel();
    _catchUpTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _overlay.dispose();
    _cardFocus.dispose();
    _catchUpFocus.dispose();
    _partyFocus.dispose();
    AppLog.add('Player: closing');
    player.dispose();
    super.dispose();
  }
}
