/// A profile on your tracker: everyone in the house can have their own
/// history, library and settings under your one login.
class Profile {
  final int id;
  final String name;
  const Profile({required this.id, required this.name});

  /// The first profile; it holds everything from before profiles existed.
  bool get isMain => id == 1;

  Map<String, dynamic> toJson() => {'id': id, 'n': name};
  factory Profile.fromJson(Map<String, dynamic> j) =>
      Profile(id: (j['id'] as num?)?.toInt() ?? 1, name: '${j['n'] ?? j['name'] ?? 'Profile'}');

  String get initial => name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();
}
