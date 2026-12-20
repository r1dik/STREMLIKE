/// A profile on your tracker: everyone in the house can have their own
/// history, library and settings under your one login.
class Profile {
  final int id;
  final String name;

  /// Locked with a PIN (this device needs to unlock it once).
  final bool hasPin;

  /// Kids profile: only family-friendly titles.
  final bool kids;

  /// 'young' (G / TV-Y / TV-G) or 'older' (PG / TV-PG / TV-Y7).
  final String kidsLevel;

  /// This device signed in with a friend's invite: it only ever sees this
  /// one profile.
  final bool friendLogin;

  /// Someone joined this profile with an invite (their devices are signed in).
  final bool hasFriendKey;

  /// An invite for this profile is waiting to be used.
  final bool invitePending;

  /// A friend's profile (someone outside the home): not in "Who's watching?",
  /// listed under Friends in Settings › Profiles.
  final bool isFriend;

  /// A friend's profile the main profile lets see uncached streams too
  /// (they download on the main profile's debrid account first).
  final bool seesUncached;

  const Profile({
    required this.id,
    required this.name,
    this.hasPin = false,
    this.kids = false,
    this.kidsLevel = 'young',
    this.friendLogin = false,
    this.hasFriendKey = false,
    this.invitePending = false,
    this.isFriend = false,
    this.seesUncached = false,
  });

  /// The first profile; it holds everything from before profiles existed.
  bool get isMain => id == 1;

  Map<String, dynamic> toJson() => {
        'id': id, 'n': name, 'pin': hasPin, 'kids': kids, 'kl': kidsLevel,
        'fl': friendLogin, 'fk': hasFriendKey, 'ip': invitePending, 'fr': isFriend,
        'uc': seesUncached,
      };
  factory Profile.fromJson(Map<String, dynamic> j) => Profile(
        id: (j['id'] as num?)?.toInt() ?? 1,
        name: '${j['n'] ?? j['name'] ?? 'Profile'}',
        hasPin: (j['pin'] ?? j['has_pin']) == true,
        kids: j['kids'] == true,
        kidsLevel: '${j['kl'] ?? j['kids_level'] ?? 'young'}',
        friendLogin: (j['fl'] ?? j['is_friend_login']) == true,
        hasFriendKey: (j['fk'] ?? j['has_friend_key']) == true,
        invitePending: (j['ip'] ?? j['invite_pending']) == true,
        isFriend: (j['fr'] ?? j['is_friend']) == true,
        seesUncached: (j['uc'] ?? j['uncached']) == true,
      );

  String get initial => name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();
}
