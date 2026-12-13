import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../device.dart';
import '../ratings.dart';
import '../settings.dart';
import '../theme.dart';

class PosterCard extends StatefulWidget {
  final String title;
  final String? subtitle;
  final String? imageUrl;
  final double? progress; // 0..1, shows a bar when set
  final VoidCallback onTap;
  /// Right-click (or long-press) handler; gets the pointer position.
  final void Function(Offset globalPosition)? onMenu;
  final double width;
  /// A small label on the poster, e.g. "New season" or "Completed".
  final String? tag;
  final Color? tagColor;
  /// When set, shows watched / in-library / progress badges for this title.
  final String? metaId;

  const PosterCard({
    super.key,
    required this.title,
    this.subtitle,
    this.imageUrl,
    this.progress,
    required this.onTap,
    this.onMenu,
    this.width = 150,
    this.metaId,
    this.tag,
    this.tagColor,
  });

  @override
  State<PosterCard> createState() => _PosterCardState();
}

class _PosterCardState extends State<PosterCard> {
  bool _focused = false;

  String get title => widget.title;
  String? get subtitle => widget.subtitle;
  String? get imageUrl => widget.imageUrl;
  double? get progress => widget.progress;

  /// Menu key / Shift+F10 opens the right-click menu for the focused poster.
  void _menuFromKeyboard() {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || widget.onMenu == null) return;
    widget.onMenu!(box.localToGlobal(box.size.center(Offset.zero)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onMenu = widget.onMenu;
    return SizedBox(
      width: widget.width,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.contextMenu): _menuFromKeyboard,
          const SingleActivator(LogicalKeyboardKey.f10, shift: true): _menuFromKeyboard,
        },
        child: GestureDetector(
          onSecondaryTapUp: onMenu == null ? null : (d) => onMenu(d.globalPosition),
          onLongPressStart: onMenu == null ? null : (d) => onMenu(d.globalPosition),
          child: AnimatedScale(
            scale: _focused ? 1.06 : 1.0,
            duration: const Duration(milliseconds: 120),
            child: _card(theme),
          ),
        ),
      ),
    );
  }

  Widget _badge(IconData icon, Color color, String tip) => Tooltip(
        message: tip,
        child: Container(
          padding: const EdgeInsets.all(3),
          decoration: const BoxDecoration(color: Colors.black87, shape: BoxShape.circle),
          child: Icon(icon, size: 16, color: color),
        ),
      );

  Widget _ratingBadge(Rating? r) {
    if (r == null || r.isEmpty) return const SizedBox();
    final small = widget.width < 130;
    final fs = small ? 10.0 : 11.0;
    final style = TextStyle(fontSize: fs, fontWeight: FontWeight.w600, color: Colors.white, height: 1.1);
    // Each score is its own chunk so they wrap onto a second line on narrow posters.
    final parts = <Widget>[
      if (r.imdb != null)
        Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.star_rounded, size: fs + 2, color: const Color(0xFFF5C518)),
          const SizedBox(width: 2),
          Text(r.imdb!, style: style),
        ]),
      if (r.anilist != null)
        Row(mainAxisSize: MainAxisSize.min, children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            decoration: BoxDecoration(color: const Color(0xFF02A9FF), borderRadius: BorderRadius.circular(3)),
            child: Text('AL', style: style.copyWith(fontSize: fs - 2, fontWeight: FontWeight.w800)),
          ),
          const SizedBox(width: 3),
          Text('${r.anilist}%', style: style),
        ]),
      if (r.rt != null)
        Row(mainAxisSize: MainAxisSize.min, children: [
          Text(r.rt! >= 60 ? '🍅' : '🤢', style: TextStyle(fontSize: fs, height: 1.1)),
          const SizedBox(width: 2),
          Text('${r.rt}%', style: style),
        ]),
    ];
    return Tooltip(
      message: [
        if (r.imdb != null) 'IMDb ${r.imdb}',
        if (r.rt != null) 'Rotten Tomatoes ${r.rt}%',
        if (r.anilist != null) 'AniList ${r.anilist}%',
      ].join('  ·  '),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
        decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.78), borderRadius: BorderRadius.circular(6)),
        constraints: BoxConstraints(maxWidth: widget.width - 16),
        child: Wrap(spacing: 6, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: parts),
      ),
    );
  }

  Widget _card(ThemeData theme) {
    final id = widget.metaId;
    final (inLib, done, watched, started) = id == null
        ? (false, false, false, null)
        : context.select<AppState, (bool, bool, bool, double?)>((a) => (
              a.libraryIds.contains(id),
              a.completedIds.contains(id),
              a.watchedTitles.contains(id),
              a.progressByTitle[id],
            ));
    final bar = progress ?? started;
    final showRatings = context.select<AppState, bool>((a) => a.ratingsReady);
    return InkWell(
        onTap: widget.onTap,
        onFocusChange: (f) => setState(() => _focused = f),
        borderRadius: BorderRadius.circular(12),
        // The poster's own amber ring shows focus; no grey wash over the card.
        focusColor: Colors.transparent,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AspectRatio(
                aspectRatio: 2 / 3,
                child: Container(
                  // A clear outline on the poster you've moved to with the keyboard.
                  foregroundDecoration: _focused
                      ? BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Sp.amber, width: Device.isTv ? 4 : 3),
                        )
                      : null,
                  decoration: _focused
                      ? BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          boxShadow: [BoxShadow(color: Sp.violet.withValues(alpha: 0.55), blurRadius: 28, spreadRadius: -4, offset: const Offset(0, 10))],
                        )
                      : null,
                  child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Container(color: theme.colorScheme.surfaceContainerHighest),
                      if (imageUrl != null && imageUrl!.isNotEmpty)
                        Image.network(
                          imageUrl!,
                          fit: BoxFit.cover,
                          // Phones and TV sticks have little memory: decode posters small.
                          cacheWidth: Device.android ? 360 : 480,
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
                      if (inLib)
                        Positioned(
                            top: 6,
                            left: 6,
                            child: done
                                ? _badge(Icons.task_alt, Colors.lightBlueAccent, 'Completed (in your library)')
                                : _badge(Icons.bookmark, theme.colorScheme.primary, 'In your library')),
                      if (widget.tag != null)
                        Positioned(
                          top: 6,
                          right: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: widget.tagColor ?? Sp.amber,
                              borderRadius: BorderRadius.circular(10),
                              boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 4)],
                            ),
                            child: Text(widget.tag!,
                                style: TextStyle(
                                    color: widget.tagColor == null ? Sp.ink : Sp.cream,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700)),
                          ),
                        )
                      else if (watched)
                        Positioned(
                            top: 6,
                            right: 6,
                            child: _badge(Icons.check, Colors.greenAccent, 'Watched')),
                      if (id != null && showRatings)
                        Positioned(
                          left: 4,
                          bottom: bar != null && bar > 0 ? 8 : 4,
                          child: ValueListenableBuilder<int>(
                            valueListenable: Ratings.instance.changed,
                            builder: (context, _, __) {
                              final t = context.read<AppState>().tracker;
                              return t == null ? const SizedBox() : _ratingBadge(Ratings.instance.of(id, t));
                            },
                          ),
                        ),
                      if (bar != null && bar > 0)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: LinearProgressIndicator(
                            value: bar.clamp(0.0, 1.0),
                            minHeight: 4,
                          ),
                        ),
                    ],
                  ),
                ),
                ),
              ),
              const SizedBox(height: 6),
              Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
              if (subtitle != null)
                Text(subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
          ),
        ),
      );
  }
}

/// A titled horizontal row of posters, with arrow buttons and an optional
/// "See all" link.
class PosterRow extends StatefulWidget {
  final String title;
  final List<Widget> children;
  final bool loading;
  final String? error;
  final VoidCallback? onSeeAll;
  /// Shown at the right of the row's title (e.g. a Clear button).
  final Widget? trailing;

  const PosterRow({
    super.key,
    required this.title,
    required this.children,
    this.loading = false,
    this.error,
    this.onSeeAll,
    this.trailing,
  });

  @override
  State<PosterRow> createState() => _PosterRowState();
}

class _PosterRowState extends State<PosterRow> {
  // Rows always start at the beginning (and never pick up a saved scroll
  // spot from the page around them).
  final _scroll = ScrollController(keepScrollOffset: false);
  bool _hover = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _page(int direction) {
    if (!_scroll.hasClients) return;
    final p = _scroll.position;
    final target = (p.pixels + direction * p.viewportDimension * 0.85)
        .clamp(p.minScrollExtent, p.maxScrollExtent);
    _scroll.animateTo(target,
        duration: const Duration(milliseconds: 350), curve: Curves.easeOutCubic);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = Text(widget.title, style: theme.textTheme.titleLarge);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
          child: widget.trailing != null
              ? Row(children: [Expanded(child: title), widget.trailing!])
              : widget.onSeeAll == null
              ? title
              : InkWell(
                  onTap: widget.onSeeAll,
                  borderRadius: BorderRadius.circular(6),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    title,
                    const SizedBox(width: 8),
                    Text('See all',
                        style: theme.textTheme.labelLarge
                            ?.copyWith(color: theme.colorScheme.primary)),
                    Icon(Icons.chevron_right, color: theme.colorScheme.primary),
                  ]),
                ),
        ),
        SizedBox(
          height: 290,
          child: widget.loading
              ? const Center(child: CircularProgressIndicator())
              : widget.error != null
                  ? Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Text(widget.error!,
                          style: TextStyle(color: theme.colorScheme.error)),
                    )
                  : MouseRegion(
                      onEnter: (_) => setState(() => _hover = true),
                      onExit: (_) => setState(() => _hover = false),
                      child: Stack(children: [
                        ListView(
                          controller: _scroll,
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          children: widget.children,
                        ),
                        if (_hover) ...[
                          _arrow(Alignment.centerLeft, Icons.chevron_left, -1),
                          _arrow(Alignment.centerRight, Icons.chevron_right, 1),
                        ],
                      ]),
                    ),
        ),
      ],
    );
  }

  Widget _arrow(Alignment align, IconData icon, int dir) {
    return Align(
      alignment: align,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 40),
        child: AnimatedBuilder(
          animation: _scroll,
          builder: (context, _) {
            if (!_scroll.hasClients || !_scroll.position.hasContentDimensions) {
              return const SizedBox();
            }
            final p = _scroll.position;
            final canGo = dir < 0 ? p.pixels > p.minScrollExtent + 1 : p.pixels < p.maxScrollExtent - 1;
            if (!canGo) return const SizedBox();
            return Material(
              color: Colors.black.withValues(alpha: 0.7),
              shape: const CircleBorder(),
              child: IconButton(
                iconSize: 36,
                color: Colors.white,
                icon: Icon(icon),
                onPressed: () => _page(dir),
              ),
            );
          },
        ),
      ),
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
