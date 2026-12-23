import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../anilist.dart';
import '../kids.dart';
import '../schedule.dart';
import '../settings.dart';

/// Calendar → Seasons: every anime from a past (or the current) season,
/// grouped by the day it aired, with search.
class SeasonBrowser extends StatefulWidget {
  /// AniList ids on your Watching / Plan to Watch lists (to filter by).
  final Future<Set<int>> Function()? myAniList;
  const SeasonBrowser({super.key, this.myAniList});

  @override
  State<SeasonBrowser> createState() => _SeasonBrowserState();
}

class _SeasonBrowserState extends State<SeasonBrowser> {
  late String _season;
  late int _year;
  final _search = TextEditingController();
  String _query = '';
  Timer? _debounce;
  bool _popularOnly = false;
  bool _mine = false;
  Future<Set<int>>? _myIds;

  static const _names = {'WINTER': 'Winter', 'SPRING': 'Spring', 'SUMMER': 'Summer', 'FALL': 'Fall'};
  static const _days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

  @override
  void initState() {
    super.initState();
    final now = AniListSeason.of(DateTime.now());
    _season = now.$1;
    _year = now.$2;
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _step(int by) {
    var i = AniListSeason.seasons.indexOf(_season) + by;
    var y = _year;
    while (i < 0) {
      i += 4;
      y--;
    }
    while (i > 3) {
      i -= 4;
      y++;
    }
    setState(() {
      _season = AniListSeason.seasons[i];
      _year = y;
    });
  }

  String _formatLabel(String? f) => switch (f) {
        'TV' => 'TV',
        'TV_SHORT' => 'Short',
        'ONA' => 'Web',
        'OVA' => 'OVA',
        'MOVIE' => 'Movie',
        'SPECIAL' => 'Special',
        _ => f ?? '',
      };

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);
    final now = DateTime.now();
    final years = [for (var y = now.year + 1; y >= 1990; y--) y];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
        child: Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          IconButton(tooltip: 'Previous season', onPressed: () => _step(-1), icon: const Icon(Icons.chevron_left)),
          DropdownButton<String>(
            value: _season,
            underline: const SizedBox(),
            items: [
              for (final s in AniListSeason.seasons) DropdownMenuItem(value: s, child: Text(_names[s]!)),
            ],
            onChanged: (v) => setState(() => _season = v ?? _season),
          ),
          DropdownButton<int>(
            value: _year,
            underline: const SizedBox(),
            menuMaxHeight: 400,
            items: [for (final y in years) DropdownMenuItem(value: y, child: Text('$y'))],
            onChanged: (v) => setState(() => _year = v ?? _year),
          ),
          IconButton(tooltip: 'Next season', onPressed: () => _step(1), icon: const Icon(Icons.chevron_right)),
          SizedBox(
            width: 260,
            child: TextField(
              controller: _search,
              decoration: const InputDecoration(
                isDense: true,
                prefixIcon: Icon(Icons.search),
                hintText: 'Search this season',
                border: OutlineInputBorder(),
              ),
              onChanged: (t) {
                _debounce?.cancel();
                _debounce = Timer(const Duration(milliseconds: 500), () => setState(() => _query = t));
              },
            ),
          ),
          FilterChip(
            label: const Text('Popular only'),
            selected: _popularOnly,
            onSelected: (v) => setState(() => _popularOnly = v),
          ),
          if (widget.myAniList != null)
            FilterChip(
              label: const Text('My AniList'),
              selected: _mine,
              onSelected: (v) => setState(() {
                _mine = v;
                _myIds = widget.myAniList!();
              }),
            ),
        ]),
      ),
      Expanded(
        child: FutureBuilder<List<SeasonAnime>>(
          key: ValueKey('$_season|$_year|$_query'),
          future: AniListSeason.get(_season, _year, search: _query),
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snap.hasError) {
              return Center(child: Text('Couldn\'t load the season: ${'${snap.error}'.replaceFirst('Exception: ', '')}'));
            }
            return FutureBuilder<Set<int>>(
              future: _mine ? _myIds : Future.value(const <int>{}),
              builder: (context, mine) {
                var items = snap.data ?? const <SeasonAnime>[];
                if (_mine) {
                  if (mine.hasError) {
                    return Center(child: Text('${mine.error}'.replaceFirst('Exception: ', '')));
                  }
                  if (!mine.hasData) return const Center(child: CircularProgressIndicator());
                  items = items.where((a) => mine.data!.contains(a.anilistId)).toList();
                }
                if (_popularOnly) items = items.where((a) => a.popularity >= 4000).toList();
                if (app.kidsMode) {
                  final level = app.activeProfile?.kidsLevel ?? 'young';
                  items = items.where((a) => KidsFilter.allows([...a.genres, 'Animation'], null, level: level)).toList();
                }
                if (items.isEmpty) {
                  return Center(
                      child: Text(_query.isEmpty
                          ? 'Nothing found for ${_names[_season]} $_year.'
                          : 'Nothing matching "$_query" in ${_names[_season]} $_year.'));
                }
                // Group by the day the first episode aired (your time zone).
                final groups = <String, List<SeasonAnime>>{};
                for (final a in items) {
                  final weekly = a.format == 'TV' || a.format == 'TV_SHORT' || a.format == 'ONA';
                  final key = weekly && a.firstAiring != null ? _days[a.firstAiring!.weekday - 1] : 'Movies, OVAs and specials';
                  groups.putIfAbsent(key, () => []).add(a);
                }
                final order = [..._days, 'Movies, OVAs and specials'].where(groups.containsKey).toList();
                return ListView(padding: const EdgeInsets.fromLTRB(24, 0, 24, 24), children: [
                  Text('${items.length} titles  ·  ${_names[_season]} $_year  ·  air days and times in your time zone',
                      style: theme.textTheme.bodySmall),
                  for (final day in order) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 18, bottom: 8),
                      child: Text(day, style: theme.textTheme.titleMedium),
                    ),
                    Wrap(spacing: 10, runSpacing: 10, children: [
                      for (final a in groups[day]!)
                        _SeasonCard(
                          a: a,
                          formatLabel: _formatLabel(a.format),
                          onTap: () => openAnime(context, app, malId: a.malId, anilistId: a.anilistId, title: a.title),
                        ),
                    ]),
                  ],
                ]);
              },
            );
          },
        ),
      ),
    ]);
  }
}

class _SeasonCard extends StatelessWidget {
  final SeasonAnime a;
  final String formatLabel;
  final VoidCallback onTap;
  const _SeasonCard({required this.a, required this.formatLabel, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final when = a.firstAiring;
    final info = [
      formatLabel,
      if (a.episodes != null) '${a.episodes} ep',
      if (when != null && (a.format == 'TV' || a.format == 'TV_SHORT' || a.format == 'ONA'))
        TimeOfDay.fromDateTime(when).format(context),
      if (a.score != null) '★ ${(a.score! / 10).toStringAsFixed(1)}',
    ].where((s) => s.isNotEmpty).join('  ·  ');
    return SizedBox(
      width: 300,
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              width: 64,
              height: 92,
              child: a.image == null
                  ? Container(color: theme.colorScheme.surfaceContainerHighest)
                  : Image.network(a.image!, cacheWidth: 360,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Container(color: theme.colorScheme.surfaceContainerHighest)),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(a.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                  if (a.altTitle != null)
                    Text(a.altTitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
                  const SizedBox(height: 4),
                  Text(info, style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                  if (a.genres.isNotEmpty)
                    Text(a.genres.take(3).join(', '),
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.labelSmall),
                ]),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
