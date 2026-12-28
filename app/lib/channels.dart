import 'models.dart';
import 'settings.dart';
import 'stream_picker.dart';
import 'widgets/poster.dart' show episodeLabel;

/// TV channels: made and scheduled by your server (tracker/app/channels.py).
/// This side shows the guide and joins what's on.

/// One programme on a channel.
class ChannelSlot {
  final int id;
  final DateTime starts, ends; // local time
  final String videoId, metaId, type;
  final int? season, episode;
  final String show, episodeTitle;
  final String? poster;

  /// The show it was swapped in for, when that one had nothing to play.
  final String? instead;

  ChannelSlot.fromJson(Map<String, dynamic> m)
      : id = (m['id'] as num).toInt(),
        starts = _time(m['starts']),
        ends = _time(m['ends']),
        videoId = '${m['video_id'] ?? ''}',
        metaId = '${m['meta_id'] ?? ''}',
        type = '${m['type'] ?? 'series'}',
        season = (m['season'] as num?)?.toInt(),
        episode = (m['episode'] as num?)?.toInt(),
        show = '${m['name'] ?? ''}',
        episodeTitle = '${m['title'] ?? ''}',
        poster = m['poster'] as String?,
        instead = m['instead'] as String?;

  static DateTime _time(dynamic s) => DateTime.fromMillisecondsSinceEpoch(((s as num?)?.toInt() ?? 0) * 1000);

  bool isOn(DateTime now) => !now.isBefore(starts) && now.isBefore(ends);

  /// "S1E4  The Crimson Comet"
  String get line => [
        if (episode != null) episodeLabel(season, episode),
        if (episodeTitle.isNotEmpty) episodeTitle,
      ].join('  ');

  /// How much of it has gone by, 0..1.
  double part(DateTime now) {
    final all = ends.difference(starts).inSeconds;
    return all <= 0 ? 0 : (now.difference(starts).inSeconds / all).clamp(0.0, 1.0);
  }
}

/// A show on a channel, for the page where you take shows off.
class ChannelShow {
  final int id;
  final String name;
  final String? poster;
  final bool removed;
  final String status; // loading, checking, ok, none, missing
  final int episodes;

  ChannelShow.fromJson(Map<String, dynamic> m)
      : id = (m['id'] as num).toInt(),
        name = '${m['name'] ?? ''}',
        poster = m['poster'] as String?,
        removed = m['removed'] == true,
        status = '${m['status'] ?? ''}',
        episodes = (m['episodes'] as num?)?.toInt() ?? 0;

  bool get airs => !removed && (status == 'ok' || status == 'checking' || status == 'loading');

  String get note => removed
      ? 'Taken off'
      : switch (status) {
          'loading' => 'Getting episodes...',
          'checking' => 'Looking for streams...',
          'none' => 'Skipped: nothing ready to play',
          'missing' => 'Skipped: your addons don\'t have it',
          _ => episodes == 1 ? '1 episode' : '$episodes episodes',
        };
}

class TvChannel {
  final int id;
  final String name;
  final String preset, query;
  final int? listId;

  /// Anime only airs in your audio language.
  final bool myAudio;

  /// Shows that air, out of all on it (without the ones you took off).
  final int shows, of;

  /// Shows whose episodes or streams are still being looked up.
  final int loading, checking;

  /// From what's on now to about a day ahead.
  final List<ChannelSlot> slots;
  final List<ChannelShow> lineup;

  TvChannel.fromJson(Map<String, dynamic> m)
      : id = (m['id'] as num).toInt(),
        name = '${m['name'] ?? ''}',
        preset = '${m['preset'] ?? ''}',
        query = '${m['query'] ?? ''}',
        listId = (m['list_id'] as num?)?.toInt(),
        myAudio = m['my_audio'] != false,
        shows = (m['shows'] as num?)?.toInt() ?? 0,
        of = (m['of'] as num?)?.toInt() ?? 0,
        loading = (m['loading'] as num?)?.toInt() ?? 0,
        checking = (m['checking'] as num?)?.toInt() ?? 0,
        slots = [
          for (final s in (m['slots'] as List? ?? const [])) ChannelSlot.fromJson(Map<String, dynamic>.from(s as Map))
        ],
        lineup = [
          for (final s in (m['lineup'] as List? ?? const [])) ChannelShow.fromJson(Map<String, dynamic>.from(s as Map))
        ];

  /// Nothing can play yet: the server is still loading its episode lists.
  bool get settingUp => slots.isEmpty && loading > 0;

  /// What's left of the schedule at [now] (the first one is on).
  List<ChannelSlot> from(DateTime now) => [for (final s in slots) if (s.ends.isAfter(now)) s];

  String status() {
    if (settingUp) return 'Setting up: ${of - loading} of $of shows';
    if (slots.isEmpty) return 'Nothing to play on this channel yet';
    if (checking > 0) return 'Looking for streams: ${of - checking} of $of shows';
    return shows == 1 ? '1 show' : '$shows shows';
  }
}

/// What the server says to play on a channel.
class Tuned {
  final ChannelSlot slot;
  final ChannelSlot? next;
  final List<StreamItem> streams;
  final String? problem;

  /// The server's clock minus this device's.
  final Duration clock;

  Tuned(this.slot, this.next, this.streams, this.problem, this.clock);

  factory Tuned.fromJson(Map<String, dynamic> m, {DateTime? now}) {
    final at = ((m['now'] as num?)?.toDouble() ?? 0) * 1000;
    final mine = now ?? DateTime.now();
    return Tuned(
      ChannelSlot.fromJson(Map<String, dynamic>.from(m['slot'] as Map)),
      m['next'] is Map ? ChannelSlot.fromJson(Map<String, dynamic>.from(m['next'] as Map)) : null,
      [
        for (final s in (m['streams'] as List? ?? const []))
          if (s is Map && s['stream'] is Map)
            StreamItem.fromJson('${s['addon'] ?? ''}', Map<String, dynamic>.from(s['stream'] as Map)),
      ],
      m['problem'] as String?,
      at <= 0 ? Duration.zero : DateTime.fromMillisecondsSinceEpoch(at.round()).difference(mine),
    );
  }

  /// A programme you're this little late for starts from its beginning (the
  /// one before it just ended, or it takes a moment to load).
  static const grace = 90;

  /// Seconds into the programme to join at.
  double joinAt([DateTime? now]) {
    final late = (now ?? DateTime.now()).add(clock).difference(slot.starts).inMilliseconds / 1000;
    return late < grace ? 0 : late;
  }
}

/// Watching a channel: what the player needs to know about it.
class ChannelPlay {
  final TvChannel channel;

  /// All your channels, for changing channel from the player.
  final List<TvChannel> all;
  final Tuned tuned;

  /// Times in a row a programme here wouldn't play on this device.
  final int failures;

  const ChannelPlay({required this.channel, required this.all, required this.tuned, this.failures = 0});

  TvChannel channelBy(int step) => channelAfter(all, channel, step);
}

/// The channel [step] places further, round and round.
TvChannel channelAfter(List<TvChannel> all, TvChannel from, int step) {
  final i = all.indexWhere((c) => c.id == from.id);
  if (all.isEmpty || i < 0) return from;
  return all[(i + step) % all.length];
}

/// Asks the server what to play. [after]: the programme following that one;
/// [failed]: that one wouldn't play here, so put something else on.
Future<Tuned> tuneTo(AppState app, TvChannel channel, {int? after, int? failed}) async {
  final t = app.tracker;
  if (t == null) throw Exception('Connect your server in Settings to watch channels');
  final j = await t.tuneChannel(channel.id,
      maxHeight: app.pickPrefs.effectiveMaxHeight, trueHdOk: canPlayTrueHd, after: after, failed: failed);
  final r = Tuned.fromJson(j);
  return Tuned(r.slot, r.next, demoteBadReleases(app.badReleases, r.streams), r.problem, r.clock);
}
