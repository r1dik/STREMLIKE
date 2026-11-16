import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import 'models.dart';
import 'screens/player_screen.dart';
import 'settings.dart';

/// Watch together: one person starts a session, others join with a code,
/// and play / pause / seek stay in step for everyone.
class PartyClient {
  final String baseUrl;
  final String id;
  final String token;
  final bool isHost;

  /// Joined with a guest pass from someone else's server: nothing is saved.
  final bool guest;

  PartyClient({required this.baseUrl, required this.id, required this.token, required this.isHost, this.guest = false});

  static final http.Client _http = http.Client();

  Map<String, String> get _headers => {'Content-Type': 'application/json', 'X-Party-Token': token};

  /// Check in; [action] is play / pause / seek. Returns the shared state.
  Future<Map<String, dynamic>> sync({String? action, double? position}) async {
    final r = await _http
        .post(Uri.parse('$baseUrl/party/$id/sync'),
            headers: _headers,
            body: jsonEncode({if (action != null) 'action': action, if (position != null) 'position': position}))
        .timeout(const Duration(seconds: 8));
    if (r.statusCode == 404) return {'ended': true};
    if (r.statusCode != 200) throw Exception('Watch together: ${r.statusCode}');
    return Map<String, dynamic>.from(jsonDecode(utf8.decode(r.bodyBytes)) as Map);
  }

  /// Host only: move everyone to another episode.
  Future<void> load({required String apiToken, required String type, required String metaId,
      required String videoId, required String title, required Map<String, dynamic> stream, int? profileId, String? profileKey}) async {
    await _http
        .post(Uri.parse('$baseUrl/party/$id/load'),
            headers: {
              ..._headers,
              'Authorization': 'Bearer $apiToken',
              if (profileId != null && profileId != 1) 'X-Profile': '$profileId',
              if (profileKey != null && profileKey.isNotEmpty) 'X-Profile-Key': profileKey,
            },
            body: jsonEncode({'type': type, 'meta_id': metaId, 'video_id': videoId, 'title': title, 'stream': stream}))
        .timeout(const Duration(seconds: 40));
  }

  Future<void> end() async {
    try {
      await _http.post(Uri.parse('$baseUrl/party/$id/end'), headers: _headers).timeout(const Duration(seconds: 6));
    } catch (_) {}
  }

  /// Start a session as the host (uses your login).
  static Future<(PartyClient, Map<String, dynamic>)> start(AppState app,
      {required String type, required String metaId, required String videoId, required String title,
      required Map<String, dynamic> stream}) async {
    final base = app.trackerUrl.replaceFirst(RegExp(r'/+$'), '');
    final r = await _http
        .post(Uri.parse('$base/party'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer ${app.trackerToken}',
              if (app.profileId != 1) 'X-Profile': '${app.profileId}',
              if (app.profileKeys[app.profileId] != null) 'X-Profile-Key': app.profileKeys[app.profileId]!,
            },
            body: jsonEncode({'type': type, 'meta_id': metaId, 'video_id': videoId, 'title': title, 'stream': stream}))
        .timeout(const Duration(seconds: 45));
    if (r.statusCode != 200) throw Exception(_detail(r));
    final j = Map<String, dynamic>.from(jsonDecode(utf8.decode(r.bodyBytes)) as Map);
    return (PartyClient(baseUrl: base, id: '${j['id']}', token: '${j['token']}', isHost: true), j);
  }

  /// Join with a 6-digit code (your own server) or a share code (WT1-...).
  static Future<(PartyClient, Map<String, dynamic>)> join(AppState app, String input) async {
    final share = PartyCode.decode(input);
    final own = app.trackerUrl.replaceFirst(RegExp(r'/+$'), '');
    final base = (share?.$1 ?? own).replaceFirst(RegExp(r'/+$'), '');
    final code = share?.$2 ?? input.replaceAll(RegExp(r'\D'), '');
    if (base.isEmpty) throw Exception('Use the long share code (it has the server address in it)');
    if (code.length != 6) throw Exception('The code has 6 digits');
    final r = await _http
        .post(Uri.parse('$base/party/join'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'code': code, 'name': app.activeProfile?.name ?? 'Guest'}))
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) throw Exception(_detail(r));
    final j = Map<String, dynamic>.from(jsonDecode(utf8.decode(r.bodyBytes)) as Map);
    final guest = base != own;
    return (PartyClient(baseUrl: base, id: '${j['id']}', token: '${j['token']}', isHost: false, guest: guest), j);
  }

  static String _detail(http.Response r) {
    try {
      return '${(jsonDecode(r.body) as Map)['detail']}';
    } catch (_) {
      return 'Server returned ${r.statusCode}';
    }
  }
}

/// A code to send to someone outside your house: server address + code.
class PartyCode {
  static String encode(String url, String code) =>
      'WT1-${base64Url.encode(utf8.encode(jsonEncode({'u': url, 'c': code}))).replaceAll('=', '')}';

  static (String, String)? decode(String text) {
    final t = text.trim();
    if (!t.startsWith('WT1-')) return null;
    try {
      var b = t.substring(4);
      while (b.length % 4 != 0) {
        b += '=';
      }
      final j = jsonDecode(utf8.decode(base64Url.decode(b))) as Map;
      return ('${j['u']}', '${j['c']}');
    } catch (_) {
      return null;
    }
  }
}

/// The player for a session's current stream.
PlayerScreen partyPlayer(Map<String, dynamic> state, PartyClient client) {
  final stream = StreamItem.fromJson('Watch together', Map<String, dynamic>.from(state['stream'] as Map? ?? {}));
  return PlayerScreen(
    args: PlayerArgs(
      type: '${state['type'] ?? 'movie'}',
      metaId: '${state['meta_id'] ?? ''}',
      videoId: '${state['video_id'] ?? ''}',
      meta: null,
      stream: stream,
      displayTitle: '${state['title'] ?? 'Watch together'}',
      party: client,
    ),
  );
}

/// "Join watch together": type the code someone gave you.
Future<void> showJoinParty(BuildContext context) async {
  final c = TextEditingController();
  final app = context.read<AppState>();
  final joined = await showDialog<(PartyClient, Map<String, dynamic>)>(
    context: context,
    builder: (d) {
      String? error;
      var busy = false;
      return StatefulBuilder(
        builder: (d, setLocal) => AlertDialog(
          title: const Text('Join watch together'),
          content: SizedBox(
            width: 440,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Type the 6-digit code from the person who started it, or paste the long share code '
                  '(WT1-...) if they\'re on a different server.'),
              const SizedBox(height: 12),
              TextField(
                controller: c,
                autofocus: true,
                decoration: InputDecoration(labelText: 'Code', errorText: error, border: const OutlineInputBorder()),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setLocal(() {
                        busy = true;
                        error = null;
                      });
                      try {
                        final r = await PartyClient.join(app, c.text);
                        if (d.mounted) Navigator.pop(d, r);
                      } catch (e) {
                        setLocal(() {
                          busy = false;
                          error = '$e'.replaceFirst('Exception: ', '');
                        });
                      }
                    },
              child: Text(busy ? 'Joining...' : 'Join'),
            ),
          ],
        ),
      );
    },
  );
  if (joined == null || !context.mounted) return;
  final (client, state) = joined;
  await Navigator.of(context).push(MaterialPageRoute(builder: (_) => partyPlayer(state, client)));
}

/// The host's "Watch together" panel: the codes and who's here.
Future<void> showPartyPanel(BuildContext context, PartyClient client, Map<String, dynamic> state,
    {required VoidCallback onEnd}) async {
  final share = PartyCode.encode(client.baseUrl, '${state['code']}');
  await showDialog<void>(
    context: context,
    builder: (d) => AlertDialog(
      title: const Text('Watching together'),
      content: SizedBox(
        width: 480,
        child: _PartyPanel(client: client, code: '${state['code']}', share: share, note: state['guest_note'] as String?),
      ),
      actions: [
        if (client.isHost)
          TextButton(
            onPressed: () {
              Navigator.pop(d);
              onEnd();
            },
            child: const Text('End for everyone'),
          ),
        FilledButton(onPressed: () => Navigator.pop(d), child: const Text('Close')),
      ],
    ),
  );
}

class _PartyPanel extends StatefulWidget {
  final PartyClient client;
  final String code;
  final String share;
  final String? note;
  const _PartyPanel({required this.client, required this.code, required this.share, this.note});

  @override
  State<_PartyPanel> createState() => _PartyPanelState();
}

class _PartyPanelState extends State<_PartyPanel> {
  List<Map> _members = const [];
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _refresh();
    _t = Timer.periodic(const Duration(seconds: 3), (_) => _refresh());
  }

  Future<void> _refresh() async {
    try {
      final s = await widget.client.sync();
      if (mounted) setState(() => _members = (s['members'] as List? ?? const []).cast<Map>());
    } catch (_) {}
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('On a device using your server: Settings → Join watch together → this code:'),
      const SizedBox(height: 8),
      Center(
        child: SelectableText(widget.code,
            style: theme.textTheme.displaySmall?.copyWith(letterSpacing: 10, fontWeight: FontWeight.bold)),
      ),
      const SizedBox(height: 16),
      const Text('Someone on their own server (shared with them in Tailscale) needs the share code:'),
      const SizedBox(height: 6),
      Row(children: [
        Expanded(
          child: SelectableText(widget.share,
              maxLines: 2, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
        ),
        IconButton(
          tooltip: 'Copy share code',
          icon: const Icon(Icons.copy),
          onPressed: () => Clipboard.setData(ClipboardData(text: widget.share)),
        ),
      ]),
      if (widget.note != null) ...[
        const SizedBox(height: 8),
        Text(widget.note!, style: theme.textTheme.bodySmall),
      ],
      const SizedBox(height: 12),
      Text('Watching now', style: theme.textTheme.titleSmall),
      for (final m in _members)
        ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: Icon(m['host'] == true ? Icons.star : Icons.person),
          title: Text('${m['name']}${m['host'] == true ? ' (started it)' : ''}'),
        ),
      const SizedBox(height: 4),
      Text('Guests stream on your debrid account and nothing is saved for them.',
          style: theme.textTheme.bodySmall),
    ]);
  }
}
