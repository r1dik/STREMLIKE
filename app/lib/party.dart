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

  /// How far the server's clock is ahead of this device's (ms), from the
  /// quickest check-in so far (the least network delay = the best guess).
  int _offset = 0;
  int _bestRtt = 1 << 30;

  /// The server's time now, as best this device can tell.
  int serverNow() => DateTime.now().millisecondsSinceEpoch + _offset;

  /// Check in; [action] (leader only) is play / pause / seek. Everyone says
  /// what their player is doing. [withoutWaiting]: start even though someone
  /// hasn't loaded it. Returns the shared state.
  Future<Map<String, dynamic>> sync({
    String? action,
    double? position,
    int delayMs = 0,
    bool withoutWaiting = false,
    bool? ready,
    bool? buffering,
    String? videoId,
  }) async {
    final t0 = DateTime.now().millisecondsSinceEpoch;
    final r = await _http
        .post(Uri.parse('$baseUrl/party/$id/sync'),
            headers: _headers,
            body: jsonEncode({
              if (action != null) 'action': action,
              if (position != null) 'position': position,
              if (delayMs > 0) 'delay_ms': delayMs,
              if (withoutWaiting) 'without_waiting': true,
              if (ready != null) 'ready': ready,
              if (buffering != null) 'buffering': buffering,
              if (videoId != null) 'video_id': videoId,
            }))
        .timeout(const Duration(seconds: 8));
    final t1 = DateTime.now().millisecondsSinceEpoch;
    if (r.statusCode == 404) return {'ended': true};
    if (r.statusCode != 200) throw Exception('Watch together: ${r.statusCode}');
    final m = Map<String, dynamic>.from(jsonDecode(utf8.decode(r.bodyBytes)) as Map);
    final now = (m['now'] as num?)?.toInt();
    final rtt = t1 - t0;
    // Slowly forget old samples so a changed clock is picked up too.
    _bestRtt += 20;
    if (now != null && rtt <= _bestRtt) {
      _bestRtt = rtt;
      _offset = now - (t0 + t1) ~/ 2;
    }
    return m;
  }

  /// Host only: move everyone to another episode. Returns the shared state.
  Future<Map<String, dynamic>> load({required String apiToken, required String type, required String metaId,
      required String videoId, required String title, required Map<String, dynamic> stream, int? profileId, String? profileKey}) async {
    final r = await _http
        .post(Uri.parse('$baseUrl/party/$id/load'),
            headers: {
              ..._headers,
              'Authorization': 'Bearer $apiToken',
              if (profileId != null && profileId != 1) 'X-Profile': '$profileId',
              if (profileKey != null && profileKey.isNotEmpty) 'X-Profile-Key': profileKey,
            },
            body: jsonEncode({'type': type, 'meta_id': metaId, 'video_id': videoId, 'title': title, 'stream': stream}))
        .timeout(const Duration(seconds: 40));
    if (r.statusCode != 200) throw Exception(_detail(r));
    return Map<String, dynamic>.from(jsonDecode(utf8.decode(r.bodyBytes)) as Map);
  }

  Future<void> end() async {
    try {
      await _http.post(Uri.parse('$baseUrl/party/$id/end'), headers: _headers).timeout(const Duration(seconds: 6));
    } catch (_) {}
  }

  /// Start a session as the leader (uses your login). Without a title it's a
  /// lobby: people join and wait for whatever you play next.
  static Future<(PartyClient, Map<String, dynamic>)> start(AppState app,
      {String? type, String? metaId, String? videoId, String? title, Map<String, dynamic>? stream}) async {
    final base = app.trackerUrl.replaceFirst(RegExp(r'/+$'), '');
    final r = await _http
        .post(Uri.parse('$base/party'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer ${app.trackerToken}',
              if (app.profileId != 1) 'X-Profile': '${app.profileId}',
              if (app.profileKeys[app.profileId] != null) 'X-Profile-Key': app.profileKeys[app.profileId]!,
            },
            body: jsonEncode(type == null
                ? {}
                : {'type': type, 'meta_id': metaId, 'video_id': videoId, 'title': title, 'stream': stream}))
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
  PartySession.instance.begin(client, state);
  await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PartyLobbyScreen()));
}

/// The watch-together session this app is in, kept while you move around
/// the app (the leader browses for something to play; guests wait in the
/// lobby). Players check in themselves; otherwise this does every 2 s.
class PartySession extends ChangeNotifier {
  static final instance = PartySession();

  PartyClient? client;
  Map<String, dynamic>? state;
  Timer? _poll;
  int _players = 0;

  bool get active => client != null;

  /// The leader's session, for a player they open to pick it up.
  PartyClient? get hostClient => client?.isHost == true ? client : null;

  void begin(PartyClient c, Map<String, dynamic> s) {
    client = c;
    state = s;
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 2), (_) => _check());
    notifyListeners();
  }

  void playerAttached(bool on) {
    _players = (_players + (on ? 1 : -1)).clamp(0, 99);
  }

  void update(Map<String, dynamic> s) {
    state = s;
    notifyListeners();
  }

  Future<void> _check() async {
    final c = client;
    if (c == null || _players > 0) return;
    try {
      // No player open here: whatever was loaded before doesn't count now.
      final s = await c.sync(ready: false, videoId: '');
      if (client != c) return;
      if (s['ended'] == true) {
        clear();
      } else {
        update(s);
      }
    } catch (_) {}
  }

  /// Leave (a guest) or end it for everyone (the leader).
  Future<void> leave() async {
    final c = client;
    clear();
    await c?.end();
  }

  void clear() {
    _poll?.cancel();
    client = null;
    state = null;
    _players = 0;
    notifyListeners();
  }
}

/// Start a lobby from anywhere: share the code, then pick something to play.
Future<void> startPartyLobby(BuildContext context) async {
  final app = context.read<AppState>();
  if (app.tracker == null || !app.trackerFeatures.contains('party-lobby')) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Watch together lobbies need your server updated (Settings › Server › Update now)')));
    return;
  }
  if (!PartySession.instance.active) {
    try {
      final (c, s) = await PartyClient.start(app);
      PartySession.instance.begin(c, s);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Couldn\'t start watch together: ${'$e'.replaceFirst('Exception: ', '')}')));
      }
      return;
    }
  }
  if (!context.mounted) return;
  final c = PartySession.instance.client!;
  if (!c.isHost) {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PartyLobbyScreen()));
    return;
  }
  await showPartyPanel(context, c, PartySession.instance.state ?? const {}, onEnd: () => PartySession.instance.leave());
}

/// Where guests wait: who's here, and the leader's pick opens by itself.
class PartyLobbyScreen extends StatefulWidget {
  const PartyLobbyScreen({super.key});

  @override
  State<PartyLobbyScreen> createState() => _PartyLobbyScreenState();
}

class _PartyLobbyScreenState extends State<PartyLobbyScreen> {
  final session = PartySession.instance;
  String _opened = '';
  bool _inPlayer = false;

  @override
  void initState() {
    super.initState();
    session.addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) => _changed());
  }

  @override
  void dispose() {
    session.removeListener(_changed);
    super.dispose();
  }

  Future<void> _changed() async {
    if (!mounted) return;
    final s = session.state, c = session.client;
    if (c == null) {
      Navigator.of(context).maybePop();
      return;
    }
    setState(() {});
    final vid = '${s?['video_id'] ?? ''}';
    if (vid.isEmpty || _inPlayer || vid == _opened) return;
    // The leader picked something: open it here too.
    _opened = vid;
    _inPlayer = true;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => partyPlayer(s!, c)));
    _inPlayer = false;
    if (mounted) setState(() {});
    // The leader may have moved on while the player closed: open that.
    _changed();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = session.state ?? const {};
    final members = (s['members'] as List? ?? const []).cast<Map>();
    final leader = '${s['leader'] ?? ''}';
    final title = '${s['title'] ?? ''}';
    final playing = '${s['video_id'] ?? ''}'.isNotEmpty;
    return Scaffold(
      appBar: AppBar(title: const Text('Watch together')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: ListView(shrinkWrap: true, padding: const EdgeInsets.all(24), children: [
            const Icon(Icons.groups, size: 56),
            const SizedBox(height: 16),
            Text(
              playing
                  ? '${leader.isEmpty ? 'The leader' : leader} is playing $title'
                  : 'Waiting for ${leader.isEmpty ? 'the leader' : leader} to pick something',
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            Text(
              '${leader.isEmpty ? 'The leader' : leader} controls playback for everyone. It opens here by itself.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 24),
            Text('Here now', style: theme.textTheme.titleMedium),
            for (final m in members)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(m['host'] == true ? Icons.star : Icons.person),
                title: Text('${m['name']}${m['host'] == true ? ' (leader)' : ''}'),
              ),
            const SizedBox(height: 16),
            if (playing && !_inPlayer)
              FilledButton.icon(
                autofocus: true,
                icon: const Icon(Icons.play_arrow),
                label: const Text('Rejoin'),
                onPressed: () {
                  _opened = '';
                  _changed();
                },
              ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: () async {
                await session.leave();
                if (context.mounted) Navigator.of(context).maybePop();
              },
              child: const Text('Leave'),
            ),
          ]),
        ),
      ),
    );
  }
}

/// A strip at the top of the app while you lead a session: who's here,
/// the code, and ending it.
class PartyBanner extends StatelessWidget {
  const PartyBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: PartySession.instance,
      builder: (context, _) {
        final session = PartySession.instance;
        final c = session.hostClient;
        if (c == null) return const SizedBox.shrink();
        final s = session.state ?? const {};
        final others = (s['members'] as List? ?? const []).cast<Map>().where((m) => m['host'] != true).length;
        final theme = Theme.of(context);
        return Material(
          color: theme.colorScheme.primaryContainer,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(children: [
              Icon(Icons.groups, color: theme.colorScheme.onPrimaryContainer),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Watch together  ·  code ${s['code'] ?? ''}  ·  '
                  '${others == 0 ? 'nobody joined yet' : '$others joined'}  ·  open anything and it loads for everyone',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: theme.colorScheme.onPrimaryContainer),
                ),
              ),
              TextButton(
                onPressed: () => showPartyPanel(context, c, s, onEnd: () => session.leave()),
                child: const Text('Details'),
              ),
              TextButton(onPressed: () => session.leave(), child: const Text('End')),
            ]),
          ),
        );
      },
    );
  }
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
      const Text('You lead: what you open loads for everyone, and it starts when you press Play. '
          'Others choose Join watch together (profile menu, or Settings › Profiles) and type this code:'),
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
