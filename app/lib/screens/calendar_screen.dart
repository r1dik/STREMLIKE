import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../anilist.dart';
import '../nav.dart';
import '../schedule.dart';
import '../settings.dart';
import '../widgets/poster.dart';
import '../widgets/season_browser.dart';

class CalendarScreen extends StatefulWidget {
  const CalendarScreen({super.key});

  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends State<CalendarScreen> {
  DateTime _week = weekStart(DateTime.now());
  int _tab = 0; // 0 = anime simulcasts, 1 = my shows, 2 = past seasons
  bool _popularOnly = true;
  bool _myAniList = false;
  Future<Set<int>>? _aniIds, _mineShown;
  String? _aniFor;
  Future<List<Airing>>? _future;
  String? _futureKey;
  final Map<String, Future<List<Airing>>> _mineCache = {};

  static const _minPopularity = 4000;
  static const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  /// Your AniList shows: asked once per login, and again after a failure.
  Future<Set<int>> _myIds(AppState app) {
    if (_aniIds == null || _aniFor != app.anilistToken) {
      _aniFor = app.anilistToken;
      final f = _aniIds = _loadAniIds(app);
      f.then((_) {}, onError: (_) {
        if (identical(_aniIds, f)) _aniIds = null;
      });
    }
    return _aniIds!;
  }

  Future<Set<int>> _loadAniIds(AppState app) async {
    final ani = AniList(app.anilistToken);
    final lists = await Future.wait([ani.list('CURRENT'), ani.list('PLANNING')]);
    return {for (final l in lists) ...l.map((e) => e.anilistId)};
  }

  Future<List<Airing>> _load(AppState app, {bool refresh = false}) {
    if (_tab == 2) return Future.value(const <Airing>[]);
    if (_tab == 0) return AniListSchedule.week(_week, refresh: refresh);
    final key = _mineKey(app);
    if (refresh) _mineCache.remove(key);
    return _mineCache.putIfAbsent(key, () => myShowsWeek(app, _week));
  }

  /// My shows belong to the profile watching and what's in its library.
  String _mineKey(AppState app) =>
      '${app.profileId}|${(app.libraryIds.toList()..sort()).join(',')}|${_week.millisecondsSinceEpoch}';

  void _move(int weeks) => setState(() {
        _week = DateTime(_week.year, _week.month, _week.day + 7 * weeks);
      });

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);
    final key = _tab == 1 ? '1|${_mineKey(app)}' : '$_tab|${_week.millisecondsSinceEpoch}';
    if (_futureKey != key) {
      _futureKey = key;
      _future = _load(app);
    }
    final end = weekEnd(_week).subtract(const Duration(days: 1));
    final isThisWeek = _week == weekStart(DateTime.now());

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Calendar', style: theme.textTheme.headlineMedium),
              const SizedBox(width: 12),
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment(value: 0, label: Text('Anime simulcasts'), icon: Icon(Icons.live_tv)),
                  ButtonSegment(value: 1, label: Text('My shows'), icon: Icon(Icons.bookmark)),
                  ButtonSegment(value: 2, label: Text('Seasons'), icon: Icon(Icons.history)),
                ],
                selected: {_tab},
                onSelectionChanged: (s) => setState(() => _tab = s.first),
              ),
              if (_tab != 2) ...[
                IconButton(onPressed: () => _move(-1), icon: const Icon(Icons.chevron_left)),
                Text('${_months[_week.month - 1]} ${_week.day} – ${_months[end.month - 1]} ${end.day}',
                    style: theme.textTheme.titleMedium),
                IconButton(onPressed: () => _move(1), icon: const Icon(Icons.chevron_right)),
              ],
              if (!isThisWeek && _tab != 2)
                TextButton(
                    onPressed: () => setState(() => _week = weekStart(DateTime.now())),
                    child: const Text('This week')),
              if (_tab == 0 && app.anilistToken.isNotEmpty)
                FilterChip(
                  label: const Text('My AniList'),
                  selected: _myAniList,
                  onSelected: (v) => setState(() {
                    _myAniList = v;
                    _mineShown = _myIds(app);
                  }),
                ),
              if (_tab == 0 && !_myAniList)
                FilterChip(
                  label: const Text('Popular only'),
                  selected: _popularOnly,
                  onSelected: (v) => setState(() => _popularOnly = v),
                ),
              if (_tab != 2)
                IconButton(
                  tooltip: 'Refresh',
                  onPressed: () => setState(() {
                    _future = _load(app, refresh: true);
                    if (_myAniList) _mineShown = _myIds(app);
                  }),
                  icon: const Icon(Icons.refresh),
                ),
            ],
          ),
        ),
        if (_tab == 2)
          Expanded(
            child: SeasonBrowser(
              myAniList: app.anilistToken.isEmpty ? null : () => _myIds(app),
            ),
          ),
        if (_tab == 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              'Times are when episodes air in Japan, in your time zone. Streaming sites usually post them within an hour or so.',
              style: theme.textTheme.bodySmall,
            ),
          ),
        if (_tab != 2)
        Expanded(
          child: FutureBuilder<List<Airing>>(
            future: _future,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snap.hasError) {
                return Center(
                    child: Text('Couldn\'t load the schedule: ${snap.error}'.replaceAll('Exception: ', '')));
              }
              var items = snap.data ?? const <Airing>[];
              if (_tab == 0 && _myAniList) {
                return FutureBuilder<Set<int>>(
                  future: _mineShown,
                  builder: (context, ids) {
                    if (!ids.hasData) {
                      return ids.hasError
                          ? Center(child: Text('${ids.error}'.replaceFirst('Exception: ', '')))
                          : const Center(child: CircularProgressIndicator());
                    }
                    final mine = items.where((a) => ids.data!.contains(a.anilistId)).toList();
                    if (mine.isEmpty) {
                      return const Center(
                          child: Text('Nothing from your AniList Watching or Plan to Watch airs this week.'));
                    }
                    return _WeekView(
                        week: _week, items: mine, dayNames: _days, onTap: (a) => _open(app, a));
                  },
                );
              }
              if (_tab == 0 && _popularOnly) {
                items = items.where((a) => a.popularity >= _minPopularity).toList();
              }
              if (_tab == 1 && app.tracker == null) {
                return const Center(child: Text('Connect your tracker in Settings to see your shows.'));
              }
              if (items.isEmpty) {
                return Center(
                  child: Text(_tab == 1
                      ? 'No new episodes this week for shows in your library or that you\'re watching.'
                      : 'Nothing scheduled.'),
                );
              }
              return _WeekView(
                week: _week,
                items: items,
                dayNames: _days,
                onTap: (a) => _open(app, a),
              );
            },
          ),
        ),
      ],
    );
  }

  Future<void> _open(AppState app, Airing a) async {
    if (a.metaId != null) {
      final released = a.at.isBefore(DateTime.now());
      if (released && a.videoId != null) {
        await openStreams(context, type: a.type!, metaId: a.metaId!, videoId: a.videoId!);
      } else {
        await openDetails(context, a.type!, a.metaId!);
      }
      return;
    }

    await openAnime(context, app, malId: a.malId, anilistId: a.anilistId, title: a.title);
  }
}

class _WeekView extends StatelessWidget {
  final DateTime week;
  final List<Airing> items;
  final List<String> dayNames;
  final void Function(Airing) onTap;
  const _WeekView(
      {required this.week, required this.items, required this.dayNames, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    final days = [
      for (var i = 0; i < 7; i++) DateTime(week.year, week.month, week.day + i),
    ];
    List<Airing> on(DateTime d) => items
        .where((a) => a.at.year == d.year && a.at.month == d.month && a.at.day == d.day)
        .toList()
      ..sort((x, y) => x.at.compareTo(y.at));

    Widget dayHeader(DateTime d) {
      final theme = Theme.of(context);
      final isToday = d.year == today.year && d.month == today.month && d.day == today.day;
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
        decoration: BoxDecoration(
          color: isToday ? theme.colorScheme.primaryContainer : theme.colorScheme.surfaceContainer,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text('${dayNames[d.weekday - 1]} ${d.day}${isToday ? '  · Today' : ''}',
            style: theme.textTheme.titleSmall),
      );
    }

    return LayoutBuilder(builder: (context, c) {
      // Wide window: a column per day. Narrow: one list grouped by day.
      if (c.maxWidth >= 1050) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final d in days)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Column(children: [
                      dayHeader(d),
                      const SizedBox(height: 6),
                      Expanded(
                        child: ListView(children: [
                          for (final a in on(d)) _AiringCard(a: a, compact: true, onTap: () => onTap(a)),
                        ]),
                      ),
                    ]),
                  ),
                ),
            ],
          ),
        );
      }
      return ListView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
        children: [
          for (final d in days) ...[
            const SizedBox(height: 10),
            dayHeader(d),
            const SizedBox(height: 6),
            for (final a in on(d)) _AiringCard(a: a, compact: false, onTap: () => onTap(a)),
            if (on(d).isEmpty)
              const Padding(padding: EdgeInsets.all(8), child: Text('—')),
          ],
        ],
      );
    });
  }
}

class _AiringCard extends StatelessWidget {
  final Airing a;
  final bool compact;
  final VoidCallback onTap;
  const _AiringCard({required this.a, required this.compact, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final aired = a.at.isBefore(DateTime.now());
    final ep = a.season != null
        ? episodeLabel(a.season, a.episode)
        : (a.episode != null ? 'Ep ${a.episode}' : '');
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
            width: compact ? 46 : 56,
            height: compact ? 66 : 80,
            child: a.image == null
                ? Container(color: theme.colorScheme.surfaceContainerHighest)
                : Image.network(a.image!, cacheWidth: 360,
                    fit: BoxFit.cover,
                    errorBuilder: (context, error, stack) =>
                        Container(color: theme.colorScheme.surfaceContainerHighest)),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 6, 6),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(
                  '${TimeOfDay.fromDateTime(a.at).format(context)}${ep.isEmpty ? '' : '  ·  $ep'}',
                  style: theme.textTheme.labelSmall?.copyWith(
                      color: aired ? theme.colorScheme.onSurfaceVariant : theme.colorScheme.primary),
                ),
                const SizedBox(height: 2),
                Text(a.title,
                    maxLines: compact ? 3 : 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
                if (a.episodeTitle != null && a.episodeTitle!.isNotEmpty && !compact)
                  Text(a.episodeTitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}
