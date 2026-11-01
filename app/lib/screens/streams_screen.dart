import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../addon_client.dart';
import '../models.dart';
import '../settings.dart';
import '../widgets/poster.dart';
import 'player_screen.dart';

class StreamsScreen extends StatefulWidget {
  final String type;
  final String metaId;
  final String videoId;
  const StreamsScreen(
      {super.key, required this.type, required this.metaId, required this.videoId});

  @override
  State<StreamsScreen> createState() => _StreamsScreenState();
}

class _StreamsScreenState extends State<StreamsScreen> {
  late final AppState app;
  MetaDetail? _meta;
  final List<AddonStreams> _results = [];
  int _pending = 0;

  @override
  void initState() {
    super.initState();
    app = context.read<AppState>();
    app.addons.meta(app.manifests, widget.type, widget.metaId).then((m) {
      if (mounted) setState(() => _meta = m);
    });
    final futures = app.addons.streams(app.manifests, widget.type, widget.videoId);
    _pending = futures.length;
    for (final f in futures) {
      f.then((r) {
        if (!mounted) return;
        setState(() {
          _results.add(r);
          _pending--;
        });
      });
    }
  }

  Episode? get _video => _meta?.videos.where((v) => v.id == widget.videoId).firstOrNull;

  void _play(StreamItem s) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PlayerScreen(
        args: PlayerArgs(
          type: widget.type,
          metaId: widget.metaId,
          videoId: widget.videoId,
          meta: _meta,
          stream: s,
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
          for (final r in _results) ...[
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
                child: ListTile(
                  enabled: s.playable,
                  leading: Icon(s.playable ? Icons.play_circle_outline : Icons.block),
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
