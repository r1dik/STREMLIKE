import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../cast.dart';
import '../models.dart';
import '../settings.dart';
import '../stream_finder.dart';
import '../stream_picker.dart';
import '../watch_sync.dart';

/// What to cast: a title (streams are found here) or the stream already
/// playing in this device's player.
class CastRequest {
  final String type;
  final String metaId;
  final String videoId;
  final String title;
  final String? poster;
  final List<StreamItem> streams; // empty = find them
  final double startAt;
  const CastRequest({
    required this.type,
    required this.metaId,
    required this.videoId,
    required this.title,
    this.poster,
    this.streams = const [],
    this.startAt = 0,
  });
}

/// Streams a TV can most likely play go first: no extra headers needed, no
/// TrueHD audio (most TVs can't decode it), and not Dolby Vision only.
/// Audio Rokus often play out of sync (or not at all) from a video link.
final _rokuTroubleAudio = RegExp(
    r'(?<![a-z])(dts|ddp|dd\+|e-?ac-?3|atmos|truehd|flac|opus)(?![a-z])',
    caseSensitive: false);

List<StreamItem> castFriendlyOrder(List<StreamItem> ranked, {CastKind? kind}) {
  int score(StreamItem s) {
    final i = StreamInfo.parse(s);
    var n = 0;
    if (kind == CastKind.roku) {
      final text = [s.name, s.title, s.description, s.filename].whereType<String>().join(' ');
      if (_rokuTroubleAudio.hasMatch(text)) n += 4;
    }
    if (s.url == null) n += 100;
    if (s.requestHeaders.isNotEmpty) n += 10;
    if (i.trueHd) n += 3;
    if (i.dolbyVisionOnly) n += 2;
    return n;
  }

  final list = ranked.where((s) => s.url != null).toList();
  final scored = [for (var i = 0; i < list.length; i++) (i, score(list[i]), list[i])];
  scored.sort((a, b) => a.$2 != b.$2 ? a.$2.compareTo(b.$2) : a.$1.compareTo(b.$1));
  return [for (final e in scored) e.$3];
}

/// Starts [req] on [device] and opens the remote for it.
Future<void> castTo(BuildContext context, CastDevice device, CastRequest req) async {
  await Navigator.of(context).push(MaterialPageRoute(builder: (_) => CastScreen(device: device, request: req)));
  if (context.mounted) context.read<AppState>().bumpHistory();
}

class CastScreen extends StatefulWidget {
  final CastDevice device;
  final CastRequest request;
  const CastScreen({super.key, required this.device, required this.request});

  @override
  State<CastScreen> createState() => _CastScreenState();
}

class _CastScreenState extends State<CastScreen> {
  late final AppState app = context.read<AppState>();
  CastSession? _session;
  List<StreamItem> _streams = [];
  int _index = 0;
  String _message = 'Connecting...';
  String? _error;
  CastStatus _status = const CastStatus();
  Timer? _timer;
  bool _busy = false;
  int _lastSaved = 0;
  // Where it was while it last played: a TV that stopped reports 0.
  double _pos = 0, _dur = 0;
  bool _ended = false;
  bool _watched = false;

  CastRequest get r => widget.request;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _saveProgress();
    _session?.close();
    super.dispose();
  }

  Future<void> _start() async {
    try {
      _session = await widget.device.connect();
      if (!mounted) return;
      if (r.streams.isNotEmpty) {
        _streams = castFriendlyOrder(r.streams, kind: widget.device.kind);
      } else {
        setState(() => _message = 'Finding streams...');
        final found = await findStreams(app,
            type: r.type, videoId: r.videoId, metaId: r.metaId);
        _streams = castFriendlyOrder(found.ranked, kind: widget.device.kind);
      }
      if (_streams.isEmpty) throw Exception('No streams found');
      await _play(0, r.startAt > 0 ? r.startAt : await _resumeAt());
    } catch (e) {
      if (mounted) setState(() => _error = '$e'.replaceFirst('Exception: ', ''));
    }
  }

  Future<double> _resumeAt() async {
    try {
      final p = await app.tracker?.progress(r.videoId);
      final pos = (p?['position'] as num?)?.toDouble() ?? 0;
      final dur = (p?['duration'] as num?)?.toDouble() ?? 0;
      return dur > 0 && pos / dur < 0.9 ? pos : 0;
    } catch (_) {
      return 0;
    }
  }

  Future<void> _play(int i, double startAt) async {
    final s = _streams[i];
    setState(() {
      _index = i;
      _error = null;
      _message = 'Starting on ${widget.device.name}...';
    });
    final url = await resolveCastUrl(s.url!, headers: s.requestHeaders);
    await _session!.load(url,
        title: r.title, poster: r.poster, contentType: castContentType(url, filename: s.filename), startAt: startAt);
    if (!mounted) return;
    setState(() => _message = '');
    // From the first stream the TV takes (not always the first one tried).
    _timer ??= Timer.periodic(const Duration(seconds: 1), (_) => _poll());
  }

  Future<void> _poll() async {
    final s = _session;
    if (s == null || _busy) return;
    try {
      final st = await s.status();
      if (!mounted) return;
      setState(() {
        _status = st;
        if (st.error != null) _error = st.error;
      });
      if (st.ended) {
        // Some TVs say the same when it finished and when someone pressed
        // stop halfway: it only counts as finished near the end.
        if (!_ended) {
          _ended = true;
          await _saveProgress(end: _dur > 0 && (_pos >= _dur * 0.85 || _dur - _pos < 60));
        }
        return;
      }
      if ((st.position ?? 0) > 0 && (st.duration ?? 0) > 0) {
        _pos = st.position!;
        _dur = st.duration!;
        _ended = false;
      }
      if ((_pos - _lastSaved).abs() >= 30) await _saveProgress();
    } catch (_) {}
  }

  Future<void> _saveProgress({bool end = false}) async {
    final t = app.tracker;
    final dur = _dur, pos = end ? _dur : _pos;
    if (t == null || dur <= 0 || pos < 5 || _watched) return;
    _lastSaved = pos.round();
    final ids = parseVideoId(r.videoId, r.type);
    try {
      final status = await t.saveProgress(
        videoId: r.videoId,
        type: r.type,
        metaId: r.metaId,
        season: ids.season,
        episode: ids.episode,
        position: pos,
        duration: dur,
        title: r.title,
        poster: r.poster,
      );
      if (status == 'watched' && !_watched) {
        _watched = true;
        await reportWatched(app, metaId: r.metaId, type: r.type, season: ids.season, episode: ids.episode);
      }
    } catch (_) {}
  }

  Future<void> _do(Future<void> Function(CastSession s) f) async {
    final s = _session;
    if (s == null) return;
    setState(() => _busy = true);
    try {
      await f(s);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'.replaceFirst('Exception: ', ''))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    _poll();
  }

  Future<void> _otherStream() async {
    if (_streams.length < 2) return;
    final at = _pos;
    await _do((_) => _play((_index + 1) % _streams.length, at));
  }

  static String _fmt(num? s) {
    if (s == null) return '--:--';
    final d = Duration(seconds: s.round());
    final h = d.inHours, m = d.inMinutes % 60, sec = d.inSeconds % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final st = _status;
    final pos = st.position, dur = st.duration;
    final frac = (pos != null && dur != null && dur > 0) ? (pos / dur).clamp(0.0, 1.0).toDouble() : 0.0;
    final ready = _session != null && _message.isEmpty;
    final stream = _streams.isEmpty ? null : _streams[_index];
    Widget big(IconData icon, String tip, VoidCallback onTap, {double size = 36}) => IconButton.filledTonal(
          tooltip: tip,
          iconSize: size,
          padding: const EdgeInsets.all(16),
          onPressed: ready && !_busy ? onTap : null,
          icon: Icon(icon),
        );
    return Scaffold(
      appBar: AppBar(title: Text(widget.device.name)),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(children: [
            const Spacer(),
            Icon(widget.device.kind == CastKind.chromecast ? Icons.cast_connected : Icons.tv,
                size: 56, color: theme.colorScheme.primary),
            const SizedBox(height: 16),
            Text(r.title, textAlign: TextAlign.center, style: theme.textTheme.titleLarge),
            if (stream != null) ...[
              const SizedBox(height: 6),
              Text(
                [StreamInfo.parse(stream).height != null ? '${StreamInfo.parse(stream).height}p' : null,
                  releaseGroupOf(stream), stream.addonName]
                    .whereType<String>()
                    .join(' · '),
                style: theme.textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 12),
            if (_error != null)
              Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: theme.colorScheme.error))
            else if (_message.isNotEmpty)
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 10),
                Text(_message),
              ])
            else if (st.buffering)
              const Text('Buffering...'),
            const SizedBox(height: 24),
            LinearProgressIndicator(value: frac),
            const SizedBox(height: 8),
            Row(children: [Text(_fmt(pos)), const Spacer(), Text(_fmt(dur))]),
            const SizedBox(height: 32),
            Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              big(Icons.replay_10, 'Back 10 seconds', () => _do((s) => s.seek((pos ?? 0) - 10))),
              big(st.playing ? Icons.pause : Icons.play_arrow, st.playing ? 'Pause' : 'Play',
                  () => _do((s) => st.playing ? s.pause() : s.play()),
                  size: 48),
              big(Icons.forward_30, 'Forward 30 seconds', () => _do((s) => s.seek((pos ?? 0) + 30))),
            ]),
            const SizedBox(height: 24),
            Wrap(spacing: 12, runSpacing: 12, alignment: WrapAlignment.center, children: [
              if (_streams.length > 1)
                OutlinedButton.icon(
                  onPressed: _session != null && !_busy ? _otherStream : null,
                  icon: const Icon(Icons.swap_horiz),
                  label: const Text('Other stream'),
                ),
              OutlinedButton.icon(
                onPressed: _session == null
                    ? null
                    : () async {
                        await _saveProgress();
                        try {
                          await _session?.stop();
                        } catch (_) {}
                        if (context.mounted) Navigator.of(context).pop();
                      },
                icon: const Icon(Icons.stop),
                label: const Text('Stop'),
              ),
            ]),
            const Spacer(),
            Text(
              'The TV plays the stream itself. If it won\'t start, try Other stream: '
              'TVs can\'t play every format.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ]),
        ),
      ),
    );
  }
}
