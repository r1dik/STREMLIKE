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

  /// This player has the video open, loaded a few seconds ahead and, when
  /// [spot] is given (everyone is waiting to start there), is at that spot.
  /// [bufferedTo] is how far the video is loaded (0 when the player doesn't
  /// say: then the steady time alone counts).
  static bool ready({
    required double dur,
    required bool buffering,
    required double pos,
    required double bufferedTo,
    required Duration steadyFor,
    double? spot,
  }) {
    if (dur <= 0 || buffering || steadyFor < steadyNeeded) return false;
    if (bufferedTo > 0 && bufferedTo - pos < aheadNeeded && bufferedTo < dur - 1) return false;
    if (spot != null && (spot - pos).abs() > spotSlack) return false;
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

  /// The leader can start everyone: their own video is ready, everyone who
  /// joined is ready, and (when they started it for someone to join) at
  /// least one person has joined.
  static bool canStart(List<Map> members, {required bool leaderReady, required bool needSomeone}) {
    if (!leaderReady) return false;
    final others = members.where((m) => m['host'] != true).toList();
    if (needSomeone && others.isEmpty) return false;
    return others.every((m) => m['ready'] == true);
  }

  /// Whether a change to the player came from the viewer: they pressed a key,
  /// clicked, touched or used a remote just before it.
  static bool byViewer(DateTime? lastInput, DateTime now) =>
      lastInput != null && now.difference(lastInput) < const Duration(seconds: 2);
}
