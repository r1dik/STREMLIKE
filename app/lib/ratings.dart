import 'dart:async';

import 'package:flutter/foundation.dart';

import 'tracker_client.dart';

class Rating {
  final String? imdb; // "7.8"
  final int? rt; // Rotten Tomatoes percent
  final int? anilist; // AniList percent (anime)
  const Rating(this.imdb, this.rt, [this.anilist]);

  bool get isEmpty => imdb == null && rt == null && anilist == null;
}

/// IMDb and Rotten Tomatoes scores for posters, from your server.
/// Posters ask for their title; requests are bundled so a screen full of
/// posters is a few calls. Titles the server is still looking up are asked
/// for again a few seconds later.
class Ratings {
  Ratings._();
  static final Ratings instance = Ratings._();

  final Map<String, Rating?> _known = {};
  final Set<String> _queued = {};
  final Set<String> _asking = {};
  final Map<String, int> _tries = {};
  Timer? _timer;
  TrackerClient? _tracker;

  /// Titles to ask about again once lookups resume.
  final Set<String> _later = {};
  Timer? _laterTimer;

  /// Why scores can't be looked up right now (null when all is well).
  final ValueNotifier<String?> problem = ValueNotifier(null);

  /// Bumped when new scores arrive (posters listen to this).
  final ValueNotifier<int> changed = ValueNotifier(0);

  /// The score for a title, or null; asks the server the first time.
  Rating? of(String metaId, TrackerClient tracker) {
    _tracker = tracker;
    if (_known.containsKey(metaId)) return _known[metaId];
    if (!_asking.contains(metaId) && _queued.add(metaId)) _schedule(const Duration(milliseconds: 150));
    return null;
  }

  void _schedule(Duration d) {
    _timer ??= Timer(d, _flush);
  }

  Future<void> _flush() async {
    _timer = null;
    final t = _tracker;
    final ids = _queued.toList();
    _queued.clear();
    if (t == null || ids.isEmpty) return;
    _asking.addAll(ids);
    // A few batches at once so a big library fills in quickly.
    final batches = [for (var i = 0; i < ids.length; i += 40) ids.sublist(i, i + 40 > ids.length ? ids.length : i + 40)];
    var gotAny = false;
    await Future.wait(batches.map((batch) async {
      try {
        final (found, pending, paused) = await t.ratings(batch);
        problem.value = paused;
        final again = pending.toSet();
        for (final id in batch) {
          final v = found[id];
          if (v is Map) {
            _known[id] = Rating(v['imdb'] as String?, (v['rt'] as num?)?.toInt(), (v['anilist'] as num?)?.toInt());
            gotAny = true;
          } else if (again.contains(id) && (_tries[id] = (_tries[id] ?? 0) + 1) < 15) {
            _queued.add(id); // still being looked up
          } else if (paused != null) {
            _later.add(id); // lookups paused (daily limit): ask again later
          } else {
            _known[id] = null; // no score for this one
          }
        }
      } catch (_) {
        // Server busy: try these again in a bit (a few times).
        for (final id in batch) {
          if ((_tries[id] = (_tries[id] ?? 0) + 1) < 5) {
            _queued.add(id);
          } else {
            _known[id] = null;
          }
        }
      }
    }));
    _asking.removeAll(ids);
    if (gotAny) changed.value++;
    if (_queued.isNotEmpty) _schedule(const Duration(seconds: 4));
    if (_later.isNotEmpty) {
      _laterTimer ??= Timer(const Duration(minutes: 15), () {
        _laterTimer = null;
        _queued.addAll(_later);
        _later.clear();
        _schedule(const Duration(milliseconds: 10));
      });
    }
  }

  /// After changing the key: ask again for everything.
  void reset() {
    _known.clear();
    _tries.clear();
    changed.value++;
  }
}
