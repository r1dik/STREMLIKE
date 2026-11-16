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

  const Profile({
    required this.id,
    required this.name,
    this.hasPin = false,
    this.kids = false,
    this.kidsLevel = 'young',
  });

  /// The first profile; it holds everything from before profiles existed.
  bool get isMain => id == 1;

  Map<String, dynamic> toJson() => {'id': id, 'n': name, 'pin': hasPin, 'kids': kids, 'kl': kidsLevel};
  factory Profile.fromJson(Map<String, dynamic> j) => Profile(
        id: (j['id'] as num?)?.toInt() ?? 1,
        name: '${j['n'] ?? j['name'] ?? 'Profile'}',
        hasPin: (j['pin'] ?? j['has_pin']) == true,
        kids: j['kids'] == true,
        kidsLevel: '${j['kl'] ?? j['kids_level'] ?? 'young'}',
      );

  String get initial => name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();
}
