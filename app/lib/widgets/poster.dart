import 'package:flutter/material.dart';

class PosterCard extends StatelessWidget {
  final String title;
  final String? subtitle;
  final String? imageUrl;
  final double? progress; // 0..1, shows a bar when set
  final VoidCallback onTap;
  final double width;

  const PosterCard({
    super.key,
    required this.title,
    this.subtitle,
    this.imageUrl,
    this.progress,
    required this.onTap,
    this.width = 150,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      width: width,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AspectRatio(
                aspectRatio: 2 / 3,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Container(color: theme.colorScheme.surfaceContainerHighest),
                      if (imageUrl != null && imageUrl!.isNotEmpty)
                        Image.network(
                          imageUrl!,
                          fit: BoxFit.cover,
                          errorBuilder: (context, error, stack) => const SizedBox(),
                        ),
                      if (imageUrl == null || imageUrl!.isEmpty)
                        Center(
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Text(title,
                                textAlign: TextAlign.center,
                                style: theme.textTheme.titleSmall),
                          ),
                        ),
                      if (progress != null)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: LinearProgressIndicator(
                            value: progress!.clamp(0.0, 1.0),
                            minHeight: 4,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium),
              if (subtitle != null)
                Text(subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
          ),
        ),
      ),
    );
  }
}

/// A titled horizontal row of posters.
class PosterRow extends StatelessWidget {
  final String title;
  final List<Widget> children;
  final bool loading;
  final String? error;

  const PosterRow({
    super.key,
    required this.title,
    required this.children,
    this.loading = false,
    this.error,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
          child: Text(title, style: theme.textTheme.titleLarge),
        ),
        SizedBox(
          height: 290,
          child: loading
              ? const Center(child: CircularProgressIndicator())
              : error != null
                  ? Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Text(error!,
                          style: TextStyle(color: theme.colorScheme.error)),
                    )
                  : ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      children: children,
                    ),
        ),
      ],
    );
  }
}

String fmtTime(double seconds) {
  final d = Duration(seconds: seconds.round());
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
}

String episodeLabel(int? season, int? episode) {
  if (season == null && episode == null) return '';
  if (season == null) return 'E$episode';
  return 'S${season.toString().padLeft(2, '0')}E${episode.toString().padLeft(2, '0')}';
}
