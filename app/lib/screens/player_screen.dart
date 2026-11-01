import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:provider/provider.dart';

import '../languages.dart';
import '../models.dart';
import '../settings.dart';
import '../skip_service.dart';
import '../widgets/poster.dart';
import 'streams_screen.dart';

class PlayerArgs {
  final String type;
  final String metaId;
  final String videoId;
  final MetaDetail? meta;
  final StreamItem stream;
  PlayerArgs({
    required this.type,
    required this.metaId,
    required this.videoId,
    required this.meta,
    required this.stream,
  });
}

/// What the floating buttons over the video should show right now.
class _Overlay {
  final String? skipLabel; // "Skip intro", "Skip recap", "Skip credits"
  final double? skipTo;
  final bool showNext;
  final String? toast;
  const _Overlay({this.skipLabel, this.skipTo, this.showNext = false, this.toast});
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
  SkipTimes? _skips;
  bool _skipsRequested = false;
  final Set<String> _autoSkipped = {};
  double? _markedIntroStart;
  bool _goingNext = false;
  bool _audioPicked = false;
  bool _subsPicked = false;
  String? _toast;
  Timer? _toastTimer;

  PlayerArgs get a => widget.args;
  ({String metaId, int? season, int? episode}) get _ids {
    final v = _currentVideo;
    if (v != null) return (metaId: a.metaId, season: v.season, episode: v.episode);
    final p = parseVideoId(a.videoId, a.type);
    return (metaId: a.metaId, season: p.season, episode: p.episode);
  }

  Episode? get _currentVideo =>
      a.meta?.videos.where((v) => v.id == a.videoId).firstOrNull;

  Episode? get _nextVideo {
    final v = _currentVideo;
    if (v == null || a.meta == null) return null;
    return a.meta!.nextAfter(v.season ?? 1, v.episode ?? 0);
  }

  String get _title {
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
      _onTick();
    }));
    _subs.add(player.stream.duration.listen((d) {
      _dur = d.inMilliseconds / 1000.0;
      _onDurationKnown();
    }));
    _subs.add(player.stream.playing.listen((p) {
      if (_playing && !p) _saveProgress();
      _playing = p;
    }));
    _subs.add(player.stream.completed.listen((done) {
      if (done) _onCompleted();
    }));
    _subs.add(player.stream.error.listen((e) => _showToast('Playback error: $e')));
    _subs.add(player.stream.tracks.listen(_applyLanguagePrefs));

    _saveTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_playing) _saveProgress();
    });

    _loadResume();
    player.open(Media(a.stream.url!, httpHeaders: a.stream.requestHeaders));
  }

  /// Switch to your preferred audio/subtitle language once the file's
  /// tracks are known. Runs once per video, so a manual pick isn't undone.
  void _applyLanguagePrefs(Tracks tracks) {
    final audio = tracks.audio.where((t) => t.id != 'auto' && t.id != 'no').toList();
    if (!_audioPicked && audio.isNotEmpty) {
      _audioPicked = true;
      final lang = languageByCode(app.audioLang);
      if (lang != null && audio.length > 1) {
        final pick = pickTrack<AudioTrack>(audio, lang,
            language: (t) => t.language, title: (t) => t.title);
        if (pick != null) {
          player.setAudioTrack(pick);
        } else {
          _showToast('No ${lang.name} audio in this video');
        }
      }
    }

    final subs = tracks.subtitle.where((t) => t.id != 'auto' && t.id != 'no').toList();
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
          if (pick != null) player.setSubtitleTrack(pick);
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
    if (cur.skipLabel != label || cur.showNext != showNext || cur.toast != _toast) {
      _overlay.value =
          _Overlay(skipLabel: label, skipTo: skipTo, showNext: showNext, toast: _toast);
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
    if (t == null || _dur <= 0 || _pos < 5) return;
    final ids = _ids;
    try {
      await t.saveProgress(
        videoId: a.videoId,
        type: a.type,
        metaId: ids.metaId,
        season: ids.season,
        episode: ids.episode,
        position: _pos,
        duration: _dur,
        title: a.meta?.name,
        poster: a.meta?.poster,
      );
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
    final group = a.stream.bingeGroup;
    if (group != null) {
      final results = await Future.wait(app.addons.streams(app.manifests, a.type, next.id));
      match = results
          .expand((r) => r.streams)
          .where((s) => s.playable && s.bingeGroup == group)
          .firstOrNull;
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
                      stream: match!),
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
        filename: a.stream.filename);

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
        case 'outro':
          await t.saveSkip(ids.metaId, kind: 'outro', season: ids.season, start: now);
          _skips = (_skips ?? SkipTimes())..outro = Segment(now, null, 'you');
          _showToast('Credits saved');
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
            icon: const Icon(Icons.more_time),
            onPressed: () => _showMarkSkip(ctx),
          ),
          const MaterialDesktopFullscreenButton(),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final desktop = Platform.isWindows || Platform.isLinux || Platform.isMacOS;
    final video = Video(
      controller: controller,
      controls: (state) => Stack(children: [
        desktop ? MaterialDesktopVideoControls(state) : MaterialVideoControls(state),
        Positioned.fill(child: _floatingButtons()),
      ]),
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
    _saveProgress();
    _saveTimer?.cancel();
    _toastTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _overlay.dispose();
    player.dispose();
    super.dispose();
  }
}
