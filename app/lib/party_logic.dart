/// Watching together: the decisions the player makes, kept apart from the
/// player so they can be tested on their own.
class PartyLogic {
  /// How much of the video has to be loaded past where you are before your
  /// player counts as ready.
  static const aheadNeeded = 3.0;

  /// How long the video has to have been open and not loading.
  static const steadyNeeded = Duration(milliseconds: 1500);

  /// How close a waiting guest has to be to where everyone starts.
  static const spotSlack = 1.5;

  /// How close a guest catching up with a playing video has to be.
  static const catchUpSlack = 5.0;

  /// The same when the player can't say how much is loaded ahead.
  static const steadyUnknown = Duration(seconds: 6);

  /// This player has the video open, loaded a few seconds ahead and, when
  /// [spot] is given (everyone is waiting to start there), is at that spot.
  /// [loading]: the player is still opening, jumping or stalled. [ahead]: the
  /// seconds loaded past [pos] (null when the player doesn't say).
  /// [cacheFull]: it has loaded all it has room for.
  static bool ready({
    required double dur,
    required bool loading,
    required double pos,
    required double? ahead,
    required Duration steadyFor,
    bool cacheFull = false,
    double? spot,
    double slack = spotSlack,
  }) {
    if (dur <= 0 || loading || steadyFor < steadyNeeded) return false;
    if (!cacheFull) {
      if (ahead == null && steadyFor < steadyUnknown) return false;
      if (ahead != null && ahead < aheadNeeded && pos + ahead < dur - 1) return false;
    }
    if (spot != null && (spot - pos).abs() > slack) return false;
    return true;
  }

  /// What a player tells the server about loading: while it plays, only real
  /// stalls count (a short dip in what's loaded ahead is fine); while it waits,
  /// it's loading until it's ready.
  static bool reportBuffering({required bool playing, required double dur, required bool buffering, required bool ready}) =>
      playing ? (dur <= 0 || buffering) : !ready;

  /// The leader's player is the one that counts. When the server's shared
  /// state doesn't match it (a press that got lost), what to send:
  /// 'play', 'pause', 'seek', or null when they agree.
  static String? leaderFix({
    required bool serverPlaying,
    required bool playing,
    required double serverPos,
    required double pos,
  }) {
    if (playing != serverPlaying) return playing ? 'play' : 'pause';
    if (!playing && (serverPos - pos).abs() > spotSlack) return 'seek';
    return null;
  }

  /// Who hasn't loaded the video yet (no check mark), the leader included.
  static List<Map> notReady(List<Map> members) => members.where((m) => m['ready'] != true).toList();

  /// Whether the leader's Play may start everyone: their own video is loaded,
  /// and so is everyone else's, unless they chose to go [withoutWaiting].
  /// Nothing starts by itself, ever: this only answers a press of Play.
  static bool mayStart(List<Map> members, {bool withoutWaiting = false}) {
    final loading = notReady(members);
    if (loading.any((m) => m['host'] == true)) return false;
    return withoutWaiting || loading.isEmpty;
  }

  /// "Sam", "Sam and Alex", "Sam, Alex and Kim".
  static String names(Iterable<Map> members) {
    final n = members.map((m) => '${m['name']}').toList();
    if (n.length < 2) return n.join();
    return '${n.sublist(0, n.length - 1).join(', ')} and ${n.last}';
  }

  /// Answers can arrive out of order: one older than what's already been
  /// followed says nothing new.
  static bool outdated(int version, int followed) => version < followed;

  /// Whether a change to the player came from the viewer: they pressed a key,
  /// clicked, touched or used a remote just before it.
  static bool byViewer(DateTime? lastInput, DateTime now) =>
      lastInput != null && now.difference(lastInput) < const Duration(seconds: 2);
}
