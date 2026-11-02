import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart' show DragToMoveArea;

import '../anilist.dart';
import '../desktop.dart';
import '../languages.dart';
import '../models.dart';
import '../settings.dart';
import '../skip_service.dart';
import '../stream_picker.dart';
import '../watch_sync.dart';
import '../widgets/poster.dart';
import 'streams_screen.dart';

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
  });
}

/// What the floating buttons over the video should show right now.
class _Overlay {
  final String? skipLabel; // "Skip intro", "Skip recap", "Skip credits"
  final double? skipTo;
  final bool showNext;
  final String? toast;
  final String? failure; // set when no stream could be played
  const _Overlay(
      {this.skipLabel, this.skipTo, this.showNext = false, this.toast, this.failure});
}

class PlayerScreen extends StatefulWidget {
  final PlayerArgs args;
  const PlayerScreen({super.key, required this.args});

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  late final AppState app;
  late final Player player = Player();
  late final VideoController controller = VideoController(player);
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
  SkipTimes? _skips;
  bool _skipsRequested = false;
  final Set<String> _autoSkipped = {};
  double? _markedIntroStart;
  bool _goingNext = false;
  bool _aniSynced = false;
  bool _audioPicked = false;
  bool _subsPicked = false;
  String? _toast;
  Timer? _toastTimer;

  PlayerArgs get a => widget.args;
  ({String metaId, int? season, int? episode}) get _ids {
    final v = _currentVideo;
    if (v != null) return (metaId: a.metaId, season: v.season, episode: v.episode);
    final p = parseVideoId(a.videoId, a.type);
    return (metaId: a.metaId, season: a.season ?? p.season, episode: a.episode ?? p.episode);
  }

  Episode? get _currentVideo =>
      a.meta?.videos.where((v) => v.id == a.videoId).firstOrNull;

  Episode? get _nextVideo {
    final v = _currentVideo;
    if (v == null || a.meta == null) return null;
    return a.meta!.nextAfter(v.season ?? 1, v.episode ?? 0);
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

    _subs.add(player.stream.position.listen((p) {
      _pos = p.inMilliseconds / 1000.0;
      if (!_started && _pos > 1 && _dur >= 60) {
        _started = true;
        _watchdog?.cancel();
        // This stream works: prefer the same release for this show's next episodes.
        if (a.type != 'movie') app.rememberRelease(a.metaId, _current);
      }
      _onTick();
    }));
    _subs.add(player.stream.duration.listen((d) {
      _dur = d.inMilliseconds / 1000.0;
      // Debrid services answer broken links with a short "error" clip.
      if (!_started && _dur > 0 && _dur < 60) {
        _failover('it was an error clip, not the episode');
        return;
      }
      _onDurationKnown();
    }));
    _subs.add(player.stream.buffering.listen((b) {
      _stallTimer?.cancel();
      if (b) {
        _stallTimer = Timer(Duration(seconds: _started ? 45 : 30),
            () => _failover('it stopped loading'));
      }
    }));
    _subs.add(player.stream.playing.listen((p) {
      if (_playing && !p) _saveProgress();
      _playing = p;
    }));
    _subs.add(player.stream.completed.listen((done) {
      if (!done) return;
      if (_started) {
        _onCompleted();
      } else {
        _failover('it ended right away');
      }
    }));
    _subs.add(player.stream.error.listen((e) {
      if (_started) {
        _showToast('Playback error: $e');
      } else {
        _failover('the server returned an error');
      }
    }));
    _subs.add(player.stream.tracks.listen(_applyLanguagePrefs));

    _saveTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_playing) _saveProgress();
    });

    _loadResume();
    _setupAudio().then((_) => _setLanguageDefaults()).whenComplete(_openCurrent);
  }

  /// Start at your saved volume (before anything plays), then remember
  /// any change you make.
  Future<void> _setupAudio() async {
    try {
      await player.setVolume(app.volume.clamp(0, 100).toDouble());
    } catch (_) {}
    if (app.normalizeAudio) {
      try {
        // mpv's dynamic normalizer: evens out loud action and quiet dialogue.
        await (player.platform as NativePlayer).setProperty('af', 'dynaudnorm=f=250:g=15:p=0.9:m=8');
      } catch (_) {}
    }
    Timer? debounce;
    _subs.add(player.stream.volume.listen((v) {
      debounce?.cancel();
      debounce = Timer(const Duration(milliseconds: 400), () => app.saveVolume(v));
    }));
  }

  /// mpv picks tracks in these languages by itself as each file loads.
  Future<void> _setLanguageDefaults() async {
    final audio = languageByCode(app.audioLang);
    final sub = languageByCode(app.subtitleLang);
    String list(Language l) => [...l.codes, ...l.names].join(',');
    if (audio != null) await _setMpv('alang', list(audio));
    if (sub != null) await _setMpv('slang', list(sub));
    if (app.subtitleLang == 'off') await _setMpv('sid', 'no');
  }

  void _openCurrent() {
    _started = false;
    _dur = 0;
    _watchdog?.cancel();
    _watchdog = Timer(const Duration(seconds: 35), () {
      if (!_started) _failover('it took too long to start');
    });
    player.open(Media(_current.url!, httpHeaders: _current.requestHeaders));
  }

  /// Move on to the next stream in line, keeping your place.
  void _failover(String reason, {bool manual = false}) {
    if (!mounted || _failure != null) return;
    _watchdog?.cancel();
    _stallTimer?.cancel();
    if (_queue.isEmpty) {
      _failure = manual
          ? 'There are no other streams to try.'
          : 'Couldn\'t play this video: $reason, and there are no other streams left to try.';
      player.pause();
      _onTick();
      return;
    }
    if (_started && _pos > 5) _resumeFrom = {'position': _pos};
    _resumeHandled = false;
    _audioPicked = false;
    _subsPicked = false;
    _pickedAudioId = _pickedSubId = null;
    _audioCount = _subCount = 0;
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

  SubtitleViewConfiguration _subConfig() => SubtitleViewConfiguration(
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
    await Desktop.instance.enterMini();
    if (mounted) setState(() => _mini = true);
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
      return;
    }
    final lang = languageByCode(app.subtitleLang);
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
  }

  void _chooseStream() {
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
      final lang = languageByCode(app.audioLang);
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
      if (app.subtitleLang == 'off') {
        player.setSubtitleTrack(SubtitleTrack.no());
      } else {
        final lang = languageByCode(app.subtitleLang);
        if (lang != null && subs.isNotEmpty) {
          final pick = pickTrack<SubtitleTrack>(subs, lang,
              language: (t) => t.language, title: (t) => t.title, subtitles: true);
          if (pick != null && pick.id != _pickedSubId) {
            player.setSubtitleTrack(pick);
            _pickedSubId = pick.id;
          }
        }
      }
    }
  }

  Future<void> _loadResume() async {
    try {
      _resumeFrom = await app.tracker?.progress(a.videoId);
    } catch (_) {}
    _onDurationKnown();
  }

  void _onDurationKnown() {
    if (_dur <= 0) return;
    if (!_resumeHandled && _resumeFrom != null) {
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
          .then((s) => _skips = s);
    }
  }

  void _onTick() {
    final s = _skips;
    String? label;
    double? skipTo;
    var showNext = false;

    if (s != null && _dur > 0) {
      for (final (kind, seg, text) in [
        ('intro', s.intro, 'Skip intro'),
        ('recap', s.recap, 'Skip recap'),
      ]) {
        if (seg != null && seg.contains(_pos, _dur)) {
          final end = seg.end ?? _dur;
          if (kind == 'intro' && app.autoSkipIntro && !_autoSkipped.contains(kind)) {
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
    final outro = s?.outro;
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

    final cur = _overlay.value;
    if (cur.skipLabel != label ||
        cur.showNext != showNext ||
        cur.toast != _toast ||
        cur.failure != _failure) {
      _overlay.value = _Overlay(
          skipLabel: label, skipTo: skipTo, showNext: showNext, toast: _toast, failure: _failure);
    }
  }

  void _showToast(String msg) {
    _toast = msg;
    _toastTimer?.cancel();
    _toastTimer = Timer(const Duration(seconds: 3), () {
      _toast = null;
      _onTick();
    });
    _onTick();
  }

  Future<void> _saveProgress() async {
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
        position: _pos,
        duration: _dur,
        title: a.meta?.name ?? a.showName,
        poster: a.meta?.poster ?? a.poster,
      );
      if (status == 'watched' && !_aniSynced) {
        _aniSynced = true;
        final msgs = await reportWatched(app,
            metaId: ids.metaId, type: a.type, season: ids.season, episode: ids.episode);
        if (msgs.isNotEmpty) _showToast(msgs.join('  ·  '));
      }
    } catch (_) {}
  }

  void _onCompleted() {
    _pos = _dur;
    _saveProgress();
    if (_nextVideo != null && app.autoNextEpisode) {
      _goNext();
    }
  }

  Future<void> _goNext() async {
    final next = _nextVideo;
    if (next == null || _goingNext) return;
    _goingNext = true;
    _showToast('Finding next episode...');
    await _saveProgress();

    StreamItem? match;
    var alternatives = <StreamItem>[];
    final group = _current.bingeGroup;
    if (group != null) {
      final results = await Future.wait(app.addons.streams(app.manifests, a.type, next.id));
      // Same ranking as the Streams page: your audio language first, then
      // the same source/release as this episode, then everything else.
      alternatives = rankStreams(results.expand((r) => r.streams).toList(), app.pickPrefs,
          prefer: ReleaseMemory.of(_current));
      match = alternatives.firstOrNull;
    }
    if (!mounted) return;

    final route = match != null
        ? MaterialPageRoute(
            builder: (_) => PlayerScreen(
                  args: PlayerArgs(
                      type: a.type,
                      metaId: a.metaId,
                      videoId: next.id,
                      meta: a.meta,
                      stream: match!,
                      alternatives: alternatives),
                ))
        : MaterialPageRoute(
            builder: (_) =>
                StreamsScreen(type: a.type, metaId: a.metaId, videoId: next.id));
    // Leave fullscreen first if we're in it, then swap this player out.
    final nav = Navigator.of(context);
    final self = ModalRoute.of(context);
    if (self != null) nav.popUntil((r) => r == self);
    nav.pushReplacement(route);
  }

  void _seekTo(double seconds) =>
      player.seek(Duration(milliseconds: (seconds * 1000).round()));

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
                value: t.id,
                groupValue: current.audio.id,
                title: Text(_trackName(t.title, t.language, t.id)),
                onChanged: (_) {
                  player.setAudioTrack(t);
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
              child: Text('Saved for every episode of this season.',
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
          await t.saveSkip(ids.metaId, kind: 'intro', season: ids.season, start: start, end: now);
          _skips = (_skips ?? SkipTimes())..intro = Segment(start, now, 'you');
          _markedIntroStart = null;
          _showToast('Intro saved');
          SkipDbShare.submit(
                  metaId: ids.metaId, kind: 'intro', season: ids.season, episode: ids.episode,
                  start: start, end: now, duration: _dur)
              .then((m) {
            if (m != null) _showToast(m);
          });
        case 'outro':
          await t.saveSkip(ids.metaId, kind: 'outro', season: ids.season, start: now);
          _skips = (_skips ?? SkipTimes())..outro = Segment(now, null, 'you');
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
                        onPressed: _chooseStream,
                        icon: const Icon(Icons.list),
                        label: const Text('Choose a stream'),
                      ),
                    ]),
                  ]),
                ),
              ),
            ),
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

  MaterialDesktopVideoControlsThemeData _desktopTheme(BuildContext ctx) =>
      MaterialDesktopVideoControlsThemeData(
        modifyVolumeOnScroll: false,
        seekBarPositionColor: Theme.of(ctx).colorScheme.primary,
        seekBarThumbColor: Theme.of(ctx).colorScheme.primary,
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
          MaterialDesktopCustomButton(
            icon: const Icon(Icons.subtitles_outlined),
            onPressed: () => _showTracks(ctx),
          ),
          MaterialDesktopCustomButton(
            icon: const Icon(Icons.tune),
            onPressed: () => _showPlaybackSettings(ctx),
          ),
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
          const MaterialDesktopFullscreenButton(),
        ],
      );

  @override
  Widget build(BuildContext context) {
    if (_mini) return _miniView();
    final desktop = Platform.isWindows || Platform.isLinux || Platform.isMacOS;
    final video = Video(
      key: _videoKey,
      controller: controller,
      subtitleViewConfiguration: _subConfig(),
      // Extra keys on top of the player's built-in ones. Placed inside the
      // controls so they also work in fullscreen.
      controls: (state) => CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyC): _toggleSubtitles,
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
          child: Stack(children: [
            desktop ? MaterialDesktopVideoControls(state) : MaterialVideoControls(state),
            Positioned.fill(child: _floatingButtons()),
          ]),
        ),
      ),
    );
    return Scaffold(
      backgroundColor: Colors.black,
      body: desktop
          ? MaterialDesktopVideoControlsTheme(
              normal: _desktopTheme(context),
              fullscreen: _desktopTheme(context),
              child: video,
            )
          : video,
    );
  }

  @override
  void dispose() {
    if (_mini) Desktop.instance.exitMini();
    _saveProgress();
    _saveTimer?.cancel();
    _watchdog?.cancel();
    _stallTimer?.cancel();
    _toastTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _overlay.dispose();
    player.dispose();
    super.dispose();
  }
}
