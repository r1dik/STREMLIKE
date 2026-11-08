import 'dart:convert';

/// A person's login saved on this device.
class Profile {
  final String name;
  final String url;
  final String token;
  final bool isOwner;
  const Profile({required this.name, required this.url, required this.token, this.isOwner = false});

  Map<String, dynamic> toJson() => {'n': name, 'u': url, 't': token, 'o': isOwner};
  factory Profile.fromJson(Map<String, dynamic> j) => Profile(
        name: '${j['n'] ?? 'Profile'}',
        url: '${j['u'] ?? ''}',
        token: '${j['t'] ?? ''}',
        isOwner: j['o'] == true,
      );

  Profile copyWith({String? name, bool? isOwner}) =>
      Profile(name: name ?? this.name, url: url, token: token, isOwner: isOwner ?? this.isOwner);

  bool sameLogin(Profile o) => o.url == url && o.token == token;
  String get initial => name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();
}

/// Invite codes bundle the server address, a login token and a name, so a
/// friend only has to paste one thing.
class InviteCode {
  static const _prefix = 'SP1-';

  static String encode({required String url, required String token, required String name}) =>
      _prefix + base64Url.encode(utf8.encode(jsonEncode({'u': url, 't': token, 'n': name}))).replaceAll('=', '');

  /// Null when the text isn't an invite code.
  static Profile? decode(String text) {
    var t = text.trim().replaceAll(RegExp(r'\s'), '');
    if (!t.startsWith(_prefix)) return null;
    t = t.substring(_prefix.length);
    t = t.padRight((t.length + 3) ~/ 4 * 4, '=');
    try {
      final j = jsonDecode(utf8.decode(base64Url.decode(t))) as Map<String, dynamic>;
      if (j['u'] == null || j['t'] == null) return null;
      return Profile(name: '${j['n'] ?? 'Me'}', url: '${j['u']}', token: '${j['t']}');
    } catch (_) {
      return null;
    }
  }
}
