import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../addon_client.dart';
import '../models.dart';
import '../settings.dart';
import '../stream_finder.dart';
import '../stream_picker.dart';
import '../widgets/poster.dart';
import 'player_screen.dart';

class StreamsScreen extends StatefulWidget {
  final String type;
  final String metaId;
  final String videoId;
  /// False when coming back from a stream that failed, so we don't loop.
  final bool allowAutoPlay;
  /// Coming from a fullscreen episode: open the player fullscreen too.
  final bool fullscreen;
  /// Reached by auto-play from the episode before (for "Still watching?").
  final bool autoPlayed;
  const StreamsScreen(
      {super.key,
      required this.type,
      required this.metaId,
      required this.videoId,
      this.allowAutoPlay = true,
      this.fullscreen = false,
      this.autoPlayed = false});

  @override
  State<StreamsScreen> createState() => _StreamsScreenState();
}

class _StreamsScreenState extends State<StreamsScreen> {
  static const _countdownFrom = 4;

  late final AppState app;
  MetaDetail? _meta;
  bool _metaDone = false;
  final List<AddonStreams> _results = [];
  int _pending = 0;

  StreamItem? _best;
  /// Best first; null until every addon has answered.
  List<StreamItem>? _ranked;
  int? _countdown; // seconds left before auto-play, null when not counting
  Timer? _timer;
  bool _autoHandled = false; // auto-play only once per visit

  @override
  void initState() {
    super.initState();
    app = context.read<AppState>();
    app.addons.meta(app.manifests, widget.type, widget.metaId).then((m) {
      if (!mounted) return;
      setState(() {
        _meta = m;
        _metaDone = true;
      });
      _maybeAutoPlay();
    });
    if (app.usingServerBrain) {
      // Your server asks the addons and picks, with your profile's settings.
      _pending = 1;
      findStreams(app, type: widget.type, videoId: widget.videoId, metaId: widget.metaId).then((f) {
        if (!mounted) return;
        setState(() {
          _results.addAll(f.byAddon);
          _ranked = f.ranked;
          _pending = 0;
        });
        _maybeAutoPlay();
      });
      return;
    }
    final futures = app.addons.streams(app.manifests, widget.type, widget.videoId);
    _pending = futures.length;
    for (final f in futures) {
      f.then((r) {
        if (!mounted) return;
        setState(() {
          _results.add(r);
          _pending--;
        });
        _maybeAutoPlay();
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// Results in the order your addons are listed in Settings.
  List<AddonStreams> get _ordered => sortByAddonOrder(app, _results);

  void _maybeAutoPlay() {
    if (_pending > 0 || !_metaDone) return;
    _ranked ??= rankStreams(_ordered.expand((r) => r.streams).toList(), app.pickPrefsFor(widget.metaId),
        prefer: app.releaseFor(widget.metaId));
    _best = _ranked!.firstOrNull;
    if (_autoHandled || _best == null || !app.autoPlayBest || !widget.allowAutoPlay) {
      setState(() {});
      return;
    }
    _autoHandled = true;
    setState(() => _countdown = _countdownFrom);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      if (_countdown! <= 1) {
        t.cancel();
        setState(() => _countdown = null);
        _play(_best!, auto: true);
      } else {
        setState(() => _countdown = _countdown! - 1);
      }
    });
  }

  void _cancelCountdown() {
    _timer?.cancel();
    setState(() => _countdown = null);
  }

  Episode? get _video => _meta?.videos.where((v) => v.id == widget.videoId).firstOrNull;

  void _play(StreamItem s, {bool auto = false}) {
    _cancelCountdown();
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PlayerScreen(
        args: PlayerArgs(
          type: widget.type,
          metaId: widget.metaId,
          videoId: widget.videoId,
          meta: _meta,
          stream: s,
          alternatives: _ranked ?? const [],
          fullscreen: widget.fullscreen,
          // Only when it started by itself (no stream picked by hand).
          autoPlayed: widget.autoPlayed && auto,
        ),
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final v = _video;
    final title = _meta == null
        ? 'Streams'
        : v == null
            ? _meta!.name
            : '${_meta!.name}  ${episodeLabel(v.season, v.episode)}  ${v.title}';

    final noStreamAddons = _pending == 0 && _results.isEmpty;
    final best = _best;

    return Scaffold(
      appBar: AppBar(title: Text(title, overflow: TextOverflow.ellipsis)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (_pending > 0) const LinearProgressIndicator(),
          if (noStreamAddons)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text('None of your addons provide streams for this title.'),
            ),
          if (app.downloads.finished(widget.videoId) case final d?)
            Card(
              child: ListTile(
                leading: const Icon(Icons.download_done),
                title: const Text('Downloaded - play offline'),
                subtitle: Text(d.quality ?? d.filePath),
                trailing: FilledButton.icon(
                  onPressed: () => _play(StreamItem(
                      addonName: 'Downloaded', name: 'Downloaded', url: d.filePath)),
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Play'),
                ),
              ),
            ),
          if (best != null)
            Card(
              color: theme.colorScheme.primaryContainer,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(children: [
                  const Icon(Icons.auto_awesome, size: 32),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(
                        _countdown != null
                            ? 'Playing the best match in $_countdown...'
                            : (app.releaseFor(widget.metaId)?.affinity(best) ?? 0) > 0
                                ? 'Same release as last time'
                                : 'Best match for this device',
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        [describeStream(best), best.label]
                            .where((s) => s.isNotEmpty)
                            .join('  ·  '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ]),
                  ),
                  if (_countdown != null)
                    TextButton(onPressed: _cancelCountdown, child: const Text('Choose myself')),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: () => _play(best),
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('Play'),
                  ),
                ]),
              ),
            ),
          for (final r in _ordered) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 16, 8, 8),
              child: Text(
                r.error != null
                    ? '${r.addon.name} - failed: ${r.error}'
                    : '${r.addon.name} (${r.streams.length})',
                style: theme.textTheme.titleMedium?.copyWith(
                    color: r.error != null ? theme.colorScheme.error : null),
              ),
            ),
            for (final s in r.streams)
              Card(
                shape: identical(s, best)
                    ? RoundedRectangleBorder(
                        side: BorderSide(color: theme.colorScheme.primary, width: 2),
                        borderRadius: BorderRadius.circular(12))
                    : null,
                child: ListTile(
                  enabled: s.playable,
                  leading: Icon(identical(s, best)
                      ? Icons.auto_awesome
                      : s.playable
                          ? Icons.play_circle_outline
                          : Icons.block),
                  title: Text(s.label, maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                    s.playable
                        ? s.details
                        : s.infoHash != null
                            ? 'Torrent link - needs a debrid service in your addon'
                            : 'Opens outside the app',
                    maxLines: 6,
                  ),
                  onTap: s.playable ? () => _play(s) : null,
                ),
              ),
          ],
        ],
      ),
    );
  }
}
