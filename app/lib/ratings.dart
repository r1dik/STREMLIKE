import 'dart:async';

import 'package:flutter/foundation.dart';

import 'tracker_client.dart';

class Rating {
  final String? imdb; // "7.8"
  final int? rt; // percent
  const Rating(this.imdb, this.rt);
}

/// IMDb and Rotten Tomatoes scores for posters, from your server.
/// Posters ask for their title; requests are bundled so a Home screen full
/// of posters is one or two calls, and each title is asked for once.
class Ratings {
  Ratings._();
  static final Ratings instance = Ratings._();

  final Map<String, Rating?> _known = {};
  final Set<String> _queued = {};
  Timer? _timer;
  TrackerClient? _tracker;

  /// Bumped when new scores arrive (posters listen to this).
  final ValueNotifier<int> changed = ValueNotifier(0);

  /// The score for a title, or null; asks the server the first time.
  Rating? of(String metaId, TrackerClient tracker) {
    if (_known.containsKey(metaId)) return _known[metaId];
    if (_tracker != tracker) _tracker = tracker;
    if (_queued.add(metaId)) {
      _timer ??= Timer(const Duration(milliseconds: 150), _flush);
    }
    return null;
  }

  Future<void> _flush() async {
    _timer = null;
    final t = _tracker;
    final ids = _queued.toList();
    _queued.clear();
    if (t == null || ids.isEmpty) return;
    for (var i = 0; i < ids.length; i += 60) {
      final batch = ids.sublist(i, i + 60 > ids.length ? ids.length : i + 60);
      try {
        final r = await t.ratings(batch);
        for (final id in batch) {
          final v = r[id];
          _known[id] = v is Map
              ? Rating(v['imdb'] as String?, (v['rt'] as num?)?.toInt())
              : null;
        }
      } catch (_) {
        // Server busy or offline: no badge for these until the app restarts
        // (or the key changes), instead of asking over and over.
        for (final id in batch) {
          _known[id] = null;
        }
      }
    }
    changed.value++;
  }

  /// After changing the key: ask again for everything.
  void reset() {
    _known.clear();
    changed.value++;
  }
}
