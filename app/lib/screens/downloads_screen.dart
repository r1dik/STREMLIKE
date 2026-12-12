import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../downloads.dart';
import '../models.dart';
import '../settings.dart';
import '../widgets/poster.dart';
import 'player_screen.dart';

class DownloadsScreen extends StatelessWidget {
  const DownloadsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppState>();
    final dl = app.downloads;
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: dl,
      builder: (context, _) {
        final items = dl.items.reversed.toList();
        return ListView(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 32),
          children: [
            Row(children: [
              Text('Downloads', style: theme.textTheme.headlineMedium),
              const Spacer(),
              if (Platform.isWindows)
              OutlinedButton.icon(
                onPressed: () => dl.openFolder(),
                icon: const Icon(Icons.folder_open),
                label: const Text('Open folder'),
              ),
            ]),
            const SizedBox(height: 4),
            Text('Saved to ${dl.folder}. Change this in Settings → Downloads.',
                style: theme.textTheme.bodySmall),
            const SizedBox(height: 16),
            if (items.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 60),
                child: Center(
                  child: Text('Nothing downloaded yet.\n'
                      'Use the download button on a movie or episode, or right-click a season.',
                      textAlign: TextAlign.center),
                ),
              ),
            for (final i in items) _DownloadTile(item: i, dl: dl),
          ],
        );
      },
    );
  }
}

class _DownloadTile extends StatelessWidget {
  final DownloadItem item;
  final DownloadManager dl;
  const _DownloadTile({required this.item, required this.dl});

  String _bytes(int b) {
    if (b >= 1 << 30) return '${(b / (1 << 30)).toStringAsFixed(2)} GB';
    if (b >= 1 << 20) return '${(b / (1 << 20)).toStringAsFixed(0)} MB';
    return '${(b / 1024).toStringAsFixed(0)} KB';
  }

  void _play(BuildContext context) {
    final stream = StreamItem(
      addonName: 'Downloaded',
      name: 'Downloaded',
      url: item.filePath,
      filename: item.filePath.split(Platform.pathSeparator).last,
    );
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PlayerScreen(
        args: PlayerArgs(
          type: item.type,
          metaId: item.metaId,
          videoId: item.videoId,
          meta: null,
          stream: stream,
          displayTitle: item.episode == null
              ? item.name
              : '${item.name}  ${episodeLabel(item.season, item.episode)}  ${item.episodeTitle ?? ''}',
          showName: item.name,
          poster: item.poster,
          season: item.season,
          episode: item.episode,
        ),
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final i = item;
    final title = i.episode == null
        ? i.name
        : '${i.name} · ${episodeLabel(i.season, i.episode)}${(i.episodeTitle ?? '').isEmpty ? '' : ' · ${i.episodeTitle}'}';
    final status = switch (i.status) {
      DlStatus.queued => 'Waiting...',
      DlStatus.downloading =>
        '${_bytes(i.received)}${i.total > 0 ? ' of ${_bytes(i.total)}' : ''}'
            '${i.speed > 0 ? '  ·  ${_bytes(i.speed)}/s' : ''}',
      DlStatus.paused => 'Paused  ·  ${_bytes(i.received)}${i.total > 0 ? ' of ${_bytes(i.total)}' : ''}',
      DlStatus.done => 'Downloaded  ·  ${_bytes(i.total > 0 ? i.total : i.received)}',
      DlStatus.failed => 'Failed: ${i.error ?? 'unknown error'}',
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              width: 54,
              height: 80,
              child: i.poster == null
                  ? Container(color: theme.colorScheme.surfaceContainerHighest)
                  : Image.network(i.poster!, cacheWidth: 360,
                      fit: BoxFit.cover,
                      errorBuilder: (context, error, stack) =>
                          Container(color: theme.colorScheme.surfaceContainerHighest)),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: theme.textTheme.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
              if (i.quality != null && i.quality!.isNotEmpty)
                Text(i.quality!, style: theme.textTheme.bodySmall),
              const SizedBox(height: 6),
              if (i.status == DlStatus.downloading || i.status == DlStatus.paused)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: LinearProgressIndicator(value: i.progress),
                ),
              Text(status,
                  style: theme.textTheme.bodySmall?.copyWith(
                      color: i.status == DlStatus.failed ? theme.colorScheme.error : null)),
            ]),
          ),
          const SizedBox(width: 8),
          if (i.status == DlStatus.done)
            FilledButton.icon(
              onPressed: () => _play(context),
              icon: const Icon(Icons.play_arrow),
              label: const Text('Play'),
            ),
          if (i.status == DlStatus.downloading || i.status == DlStatus.queued)
            IconButton(tooltip: 'Pause', onPressed: () => dl.pause(i), icon: const Icon(Icons.pause)),
          if (i.status == DlStatus.paused || i.status == DlStatus.failed)
            IconButton(
                tooltip: i.status == DlStatus.failed ? 'Retry' : 'Resume',
                onPressed: () => dl.resume(i),
                icon: Icon(i.status == DlStatus.failed ? Icons.refresh : Icons.play_arrow)),
          if (Platform.isWindows)
          IconButton(
            tooltip: 'Show in folder',
            onPressed: () => dl.openFolder(File(i.filePath).parent.path),
            icon: const Icon(Icons.folder_outlined),
          ),
          IconButton(
            tooltip: i.status == DlStatus.done ? 'Delete' : 'Cancel',
            onPressed: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (d) => AlertDialog(
                  title: Text(i.status == DlStatus.done ? 'Delete this download?' : 'Cancel this download?'),
                  content: const Text('The file will be removed from your PC.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Keep')),
                    FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Delete')),
                  ],
                ),
              );
              if (ok == true) dl.remove(i);
            },
            icon: const Icon(Icons.delete_outline),
          ),
        ]),
      ),
    );
  }
}
