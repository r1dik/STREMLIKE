import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../nav.dart';
import '../settings.dart';

/// Watching stats for the current profile: all time or one year.
class StatsScreen extends StatefulWidget {
  const StatsScreen({super.key});

  @override
  State<StatsScreen> createState() => _StatsScreenState();
}

class _StatsScreenState extends State<StatsScreen> {
  int? _year;
  Future<Map<String, dynamic>>? _data;
  List<int> _years = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    final t = context.read<AppState>().tracker;
    if (t == null) return;
    setState(() {
      _data = t.stats(year: _year).then((d) {
        final ys = [for (final y in (d['years'] as List? ?? const [])) (y as num).toInt()];
        if (mounted && _year == null) setState(() => _years = ys);
        return d;
      });
    });
  }

  static const _months = ['J', 'F', 'M', 'A', 'M', 'J', 'J', 'A', 'S', 'O', 'N', 'D'];
  static const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  Widget _bars(List<double> values, List<String> labels, Color color) {
    final top = values.fold<double>(0, (a, b) => b > a ? b : a);
    return SizedBox(
      height: 140,
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        for (var i = 0; i < values.length; i++)
          Expanded(
            child: Tooltip(
              message: '${values[i].toStringAsFixed(1)} h',
              child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                Container(
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  height: top <= 0 ? 0 : 110 * values[i] / top,
                  decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(4)),
                ),
                const SizedBox(height: 6),
                Text(labels[i], style: const TextStyle(fontSize: 11)),
              ]),
            ),
          ),
      ]),
    );
  }

  Widget _big(String value, String label) {
    final theme = Theme.of(context);
    return Container(
      width: 150,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(value, style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
        const SizedBox(height: 2),
        Text(label, style: theme.textTheme.bodySmall),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final theme = Theme.of(context);
    final who = app.activeProfile?.name;
    return Scaffold(
      appBar: AppBar(title: Text(who == null ? 'Your stats' : 'Stats · $who')),
      body: app.tracker == null
          ? const Center(child: Text('Connect your tracker in Settings to see stats.'))
          : FutureBuilder<Map<String, dynamic>>(
              future: _data,
              builder: (context, snap) {
                if (snap.hasError) {
                  return Center(child: Text('Couldn\'t load stats: ${snap.error}'));
                }
                if (!snap.hasData) return const Center(child: CircularProgressIndicator());
                final d = snap.data!;
                final hours = (d['hours'] as num?)?.toDouble() ?? 0;
                final top = (d['top'] as List? ?? const []).cast<Map>();
                final biggest = d['biggest_day'] as Map?;
                final months = [for (final v in (d['by_month_hours'] as List? ?? const [])) (v as num).toDouble()];
                final weekdays = [for (final v in (d['by_weekday_hours'] as List? ?? const [])) (v as num).toDouble()];
                final narrow = MediaQuery.sizeOf(context).width < 600;
                return ListView(padding: EdgeInsets.all(narrow ? 16 : 28), children: [
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    ChoiceChip(
                      label: const Text('All time'),
                      selected: _year == null,
                      onSelected: (_) {
                        _year = null;
                        _load();
                      },
                    ),
                    for (final y in _years)
                      ChoiceChip(
                        label: Text('$y'),
                        selected: _year == y,
                        onSelected: (_) {
                          _year = y;
                          _load();
                        },
                      ),
                  ]),
                  const SizedBox(height: 20),
                  if (_year != null)
                    Text('Your $_year in review', style: theme.textTheme.headlineSmall),
                  if (_year != null) const SizedBox(height: 12),
                  Wrap(spacing: 12, runSpacing: 12, children: [
                    _big('${hours >= 100 ? hours.round() : hours}', 'hours watched${d['estimated'] == true ? ' (about)' : ''}'),
                    _big('${hours >= 24 ? (hours / 24).toStringAsFixed(1) : '<1'}', 'days of your life'),
                    _big('${d['episodes'] ?? 0}', 'episodes'),
                    _big('${d['movies'] ?? 0}', 'movies'),
                    _big('${d['titles'] ?? 0}', 'different titles'),
                    _big('${d['longest_streak_days'] ?? 0}', 'days in a row (best streak)'),
                    if (biggest != null)
                      _big('${biggest['hours']} h',
                          'biggest day (${MaterialLocalizations.of(context).formatShortDate(DateTime.parse('${biggest['date']}'))})'),
                  ]),
                  if (months.length == 12) ...[
                    const SizedBox(height: 28),
                    Text('Hours by month', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    _bars(months, _months, theme.colorScheme.primary),
                  ],
                  if (weekdays.length == 7) ...[
                    const SizedBox(height: 24),
                    Text('Hours by day of the week', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    _bars(weekdays, _weekdays, theme.colorScheme.tertiary),
                  ],
                  if (top.isNotEmpty) ...[
                    const SizedBox(height: 28),
                    Text('Most watched', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 8),
                    for (var i = 0; i < top.length; i++)
                      _TopRow(rank: i + 1, item: Map<String, dynamic>.from(top[i])),
                  ],
                  if (d['estimated'] == true)
                    Padding(
                      padding: const EdgeInsets.only(top: 20),
                      child: Text(
                          'Hours for things watched before this version are estimated from similar episodes.',
                          style: theme.textTheme.bodySmall),
                    ),
                ]);
              },
            ),
    );
  }
}

class _TopRow extends StatefulWidget {
  final int rank;
  final Map<String, dynamic> item;
  const _TopRow({required this.rank, required this.item});

  @override
  State<_TopRow> createState() => _TopRowState();
}

class _TopRowState extends State<_TopRow> {
  String? _name;

  @override
  void initState() {
    super.initState();
    _name = widget.item['title'] as String?;
    if (_name == null) {
      // Episodes don't store the show's name; look it up.
      final app = context.read<AppState>();
      app.addons.meta(app.manifests, '${widget.item['type']}', '${widget.item['meta_id']}').then((m) {
        if (mounted && m != null) setState(() => _name = m.name);
      }).catchError((_) {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    final poster = it['poster'] as String?;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: SizedBox(
        width: 40,
        child: Row(children: [
          Text('${widget.rank}', style: Theme.of(context).textTheme.titleMedium),
        ]),
      ),
      title: Row(children: [
        if (poster != null)
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: Image.network(poster, width: 36, height: 54, fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => const SizedBox(width: 36)),
            ),
          ),
        Expanded(child: Text(_name ?? '...', overflow: TextOverflow.ellipsis)),
      ]),
      trailing: Text('${it['hours']} h  ·  ${it['count']} ${it['type'] == 'movie' ? 'play' : 'ep'}${it['count'] == 1 ? '' : 's'}'),
      onTap: () => openDetails(context, '${it['type']}', '${it['meta_id']}'),
    );
  }
}
