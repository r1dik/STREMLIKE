import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'device.dart';

/// Casting to TVs that don't have Stream Player: Chromecast / Google TV
/// (Google Cast) and smart TVs that take DLNA (Samsung, LG, Sony, ...).
/// The TV plays the stream's link itself; this device is the remote.

enum CastKind { chromecast, dlna, roku }

class CastDevice {
  final CastKind kind;
  final String name;
  final String host;
  final int port;

  /// DLNA: the AVTransport control URL.
  final String? controlUrl;

  CastDevice({required this.kind, required this.name, required this.host, required this.port, this.controlUrl});

  String get id => '${kind.name}|$host|$port';

  String get kindLabel => switch (kind) {
        CastKind.chromecast => 'Chromecast',
        CastKind.dlna => 'Smart TV (DLNA)',
        CastKind.roku => 'Roku',
      };

  Future<CastSession> connect() => switch (kind) {
        CastKind.chromecast => _ChromecastSession.connect(this),
        CastKind.dlna => Future.value(_DlnaSession(this)),
        CastKind.roku => Future.value(_RokuSession(this)),
      };
}

class CastStatus {
  final bool playing;
  final bool buffering;
  final bool ended;
  final double? position;
  final double? duration;
  final String? error;
  const CastStatus({
    this.playing = false,
    this.buffering = false,
    this.ended = false,
    this.position,
    this.duration,
    this.error,
  });
}

abstract class CastSession {
  CastDevice get device;
  Future<void> load(String url, {required String title, String? poster, String? contentType, double startAt = 0});
  Future<void> play();
  Future<void> pause();
  Future<void> seek(double seconds);
  Future<void> stop();
  Future<CastStatus> status();
  Future<void> close();
}

// ------------------------------------------------------------------ finding

/// TVs on this network that can be cast to, as they answer (a few seconds).
Stream<CastDevice> discoverCastDevices({Duration timeout = const Duration(seconds: 4)}) {
  final out = StreamController<CastDevice>();
  final seen = <String>{};
  void add(CastDevice d) {
    if (out.isClosed || !seen.add(d.id)) return;
    out.add(d);
  }

  () async {
    await Device.multicast(true);
    final lans = await _lanAddresses();
    await Future.wait([
      _findChromecasts(timeout, add, lans).catchError((_) {}),
      _findDlna(timeout, add, lans).catchError((_) {}),
    ]);
    await Device.multicast(false);
    await out.close();
  }();
  return out.stream;
}

/// This device's home-network addresses (Wi-Fi / Ethernet), leaving out VPNs
/// like Tailscale (100.64.0.0/10), which would swallow the search for TVs.
Future<List<InternetAddress>> _lanAddresses() async {
  try {
    final list = await NetworkInterface.list(type: InternetAddressType.IPv4);
    final out = <InternetAddress>[];
    for (final i in list) {
      final n = i.name.toLowerCase();
      if (n.contains('tailscale') || n.startsWith('tun') || n.contains('vpn') || n.startsWith('utun')) continue;
      for (final a in i.addresses) {
        final b = a.rawAddress;
        final private = b[0] == 10 ||
            (b[0] == 192 && b[1] == 168) ||
            (b[0] == 172 && b[1] >= 16 && b[1] <= 31);
        if (private) out.add(a);
      }
    }
    return out;
  } catch (_) {
    return const [];
  }
}

/// Sockets that send the search out on each home network (one with no
/// address preference too, in case none was found).
Future<List<RawDatagramSocket>> castSearchSockets([List<InternetAddress>? lans]) async {
  return _searchSockets(lans ?? await _lanAddresses());
}

Future<List<RawDatagramSocket>> _searchSockets(List<InternetAddress> lans) async {
  final out = <RawDatagramSocket>[];
  for (final a in lans) {
    try {
      final s = await RawDatagramSocket.bind(a, 0);
      try {
        s.setRawOption(RawSocketOption(
            RawSocketOption.levelIPv4, RawSocketOption.IPv4MulticastInterface, Uint8List.fromList(a.rawAddress)));
      } catch (_) {}
      s.multicastHops = 4;
      out.add(s);
    } catch (_) {}
  }
  if (out.isEmpty) out.add(await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0));
  return out;
}

final _mdnsGroup = InternetAddress('224.0.0.251');
final _ssdpGroup = InternetAddress('239.255.255.250');

Future<void> _findChromecasts(Duration timeout, void Function(CastDevice) add, List<InternetAddress> lans) async {
  final sockets = await _searchSockets(lans);
  // PTR query for _googlecast._tcp.local, asking for a unicast answer (QU),
  // so the answers come straight back to this socket.
  final q = BytesBuilder()
    ..add([0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0])
    ..add(_dnsName('_googlecast._tcp.local'))
    ..add([0, 12, 0x80, 1]);
  final query = q.toBytes();
  final subs = [
    for (final socket in sockets)
      socket.listen((e) {
        if (e != RawSocketEvent.read) return;
        final dg = socket.receive();
        if (dg == null) return;
        try {
          final d = _parseCastAnswer(dg.data, dg.address);
          if (d != null) add(d);
        } catch (_) {}
      }),
  ];
  for (var i = 0; i < 3; i++) {
    for (final socket in sockets) {
      try {
        socket.send(query, _mdnsGroup, 5353);
      } catch (_) {}
    }
    await Future.delayed(timeout ~/ 3);
  }
  for (final s in subs) {
    await s.cancel();
  }
  for (final s in sockets) {
    s.close();
  }
}

List<int> _dnsName(String name) => [
      for (final label in name.split('.')) ...[label.length, ...ascii.encode(label)],
      0,
    ];

/// Reads a DNS name at [o] (following compression); returns (name, next offset).
(String, int) _readName(Uint8List b, int o) {
  final labels = <String>[];
  var next = -1;
  var guard = 0;
  while (guard++ < 64) {
    final len = b[o];
    if (len == 0) {
      o += 1;
      break;
    }
    if (len & 0xC0 == 0xC0) {
      if (next < 0) next = o + 2;
      o = ((len & 0x3F) << 8) | b[o + 1];
      continue;
    }
    labels.add(utf8.decode(b.sublist(o + 1, o + 1 + len), allowMalformed: true));
    o += 1 + len;
  }
  return (labels.join('.'), next >= 0 ? next : o);
}

CastDevice? _parseCastAnswer(Uint8List b, InternetAddress from) {
  final bd = ByteData.sublistView(b);
  final qd = bd.getUint16(4), an = bd.getUint16(6), ns = bd.getUint16(8), ar = bd.getUint16(10);
  var o = 12;
  for (var i = 0; i < qd; i++) {
    o = _readName(b, o).$2 + 4;
  }
  String? name;
  int? port;
  String? ipv4;
  var isCast = false;
  for (var i = 0; i < an + ns + ar; i++) {
    final (rname, after) = _readName(b, o);
    final type = bd.getUint16(after);
    final len = bd.getUint16(after + 8);
    final data = after + 10;
    if (rname.toLowerCase().contains('_googlecast._tcp')) isCast = true;
    if (type == 16) {
      // TXT: fn=<friendly name>
      var p = data;
      while (p < data + len) {
        final l = b[p];
        final s = utf8.decode(b.sublist(p + 1, p + 1 + l), allowMalformed: true);
        if (s.startsWith('fn=')) name = s.substring(3);
        p += 1 + l;
      }
    } else if (type == 33) {
      port = bd.getUint16(data + 4);
    } else if (type == 1 && len == 4) {
      ipv4 = b.sublist(data, data + 4).join('.');
    }
    o = data + len;
  }
  if (!isCast) return null;
  return CastDevice(
    kind: CastKind.chromecast,
    name: name ?? 'Chromecast',
    host: ipv4 ?? from.address,
    port: port ?? 8009,
  );
}

Future<void> _findDlna(Duration timeout, void Function(CastDevice) add, List<InternetAddress> lans) async {
  final sockets = await _searchSockets(lans);
  final locations = <String>{};
  final fetches = <Future<void>>[];
  final subs = [
    for (final socket in sockets)
      socket.listen((e) {
        if (e != RawSocketEvent.read) return;
        final dg = socket.receive();
        if (dg == null) return;
        final text = utf8.decode(dg.data, allowMalformed: true);
        final loc = RegExp(r'^location:\s*(\S+)', caseSensitive: false, multiLine: true).firstMatch(text)?.group(1);
        if (loc != null && locations.add(loc)) {
          final roku = text.toLowerCase().contains('roku:ecp') || text.toLowerCase().contains('server: roku');
          fetches.add((roku ? _rokuDevice(loc) : _dlnaDevice(loc)).then((d) {
            if (d != null) add(d);
          }).catchError((_) {}));
        }
      }),
  ];
  // Sent twice: UDP on Wi-Fi drops packets now and then.
  for (var round = 0; round < 2; round++) {
    for (final st in [
      'urn:schemas-upnp-org:service:AVTransport:1',
      'urn:schemas-upnp-org:device:MediaRenderer:1',
      'roku:ecp',
      'ssdp:all',
    ]) {
      final msg = 'M-SEARCH * HTTP/1.1\r\n'
          'HOST: 239.255.255.250:1900\r\n'
          'MAN: "ssdp:discover"\r\n'
          'MX: 2\r\n'
          'ST: $st\r\n\r\n';
      for (final socket in sockets) {
        try {
          socket.send(utf8.encode(msg), _ssdpGroup, 1900);
        } catch (_) {}
      }
    }
    await Future.delayed(timeout ~/ 2);
  }
  for (final s in subs) {
    await s.cancel();
  }
  for (final s in sockets) {
    s.close();
  }
  await Future.wait(fetches).timeout(const Duration(seconds: 3), onTimeout: () => []);
}

Future<CastDevice?> _dlnaDevice(String location) async {
  final uri = Uri.parse(location);
  final xml = await _httpGet(uri);
  String? tag(String src, String name) =>
      RegExp('<(?:\\w+:)?$name>([^<]*)</(?:\\w+:)?$name>', caseSensitive: false).firstMatch(src)?.group(1)?.trim();
  final services = RegExp(r'<(?:\w+:)?service>([\s\S]*?)</(?:\w+:)?service>', caseSensitive: false).allMatches(xml);
  String? control;
  for (final s in services) {
    final type = tag(s.group(1)!, 'serviceType') ?? '';
    if (type.contains('AVTransport')) {
      control = tag(s.group(1)!, 'controlURL');
      break;
    }
  }
  if (control == null) return null;
  final base = tag(xml, 'URLBase');
  final controlUri = (base != null && base.isNotEmpty ? Uri.parse(base) : uri).resolve(_xmlUnescape(control));
  return CastDevice(
    kind: CastKind.dlna,
    name: _xmlUnescape(tag(xml, 'friendlyName') ?? uri.host),
    host: uri.host,
    port: uri.port,
    controlUrl: controlUri.toString(),
  );
}

/// A Roku (Roku TVs from TCL, Hisense, ... and Roku sticks), from its
/// remote-control address (port 8060).
Future<CastDevice?> _rokuDevice(String location) async {
  final uri = Uri.parse(location);
  if (uri.port != 8060) return null;
  String name = 'Roku';
  try {
    final xml = await _httpGet(uri.resolve('/query/device-info'));
    String? tag(String n) => RegExp('<$n>([^<]*)</$n>').firstMatch(xml)?.group(1)?.trim();
    name = _xmlUnescape([tag('user-device-name'), tag('friendly-device-name'), tag('friendly-model-name'), tag('model-name')]
            .firstWhere((x) => x != null && x.isNotEmpty, orElse: () => null) ??
        'Roku');
  } catch (_) {}
  return CastDevice(kind: CastKind.roku, name: name, host: uri.host, port: 8060);
}

Future<String> _httpGet(Uri uri) async {
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 4);
  try {
    final r = await (await c.getUrl(uri)).close().timeout(const Duration(seconds: 5));
    return await r.transform(utf8.decoder).join();
  } finally {
    c.close(force: true);
  }
}

String _xmlEscape(String s) =>
    s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');

String _xmlUnescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');

// ------------------------------------------------------------------ links

/// The TV can't reach addresses only this device can (Tailscale, a self-hosted
/// addon's redirect) and can't send extra headers, so follow the stream link's
/// redirects here and hand the TV the final link.
Future<String> resolveCastUrl(String url, {Map<String, String> headers = const {}}) async {
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    var uri = Uri.parse(url);
    for (var i = 0; i < 6; i++) {
      final req = await c.getUrl(uri);
      req.followRedirects = false;
      headers.forEach(req.headers.set);
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
      final r = await req.close().timeout(const Duration(seconds: 15));
      final loc = r.headers.value(HttpHeaders.locationHeader);
      await r.drain<void>().catchError((_) {});
      if (r.isRedirect && loc != null) {
        uri = uri.resolve(loc);
        continue;
      }
      break;
    }
    return uri.toString();
  } catch (_) {
    return url;
  } finally {
    c.close(force: true);
  }
}

/// Best guess at the file type, for TVs that want to know.
String castContentType(String url, {String? filename}) {
  final name = (filename ?? Uri.tryParse(url)?.path ?? url).toLowerCase();
  if (name.endsWith('.mkv')) return 'video/x-matroska';
  if (name.endsWith('.webm')) return 'video/webm';
  if (name.endsWith('.m3u8')) return 'application/x-mpegURL';
  if (name.endsWith('.ts')) return 'video/mp2t';
  if (name.endsWith('.avi')) return 'video/x-msvideo';
  return 'video/mp4';
}

// ------------------------------------------------------------------ DLNA

class _DlnaSession implements CastSession {
  @override
  final CastDevice device;
  _DlnaSession(this.device);

  static const _ns = 'urn:schemas-upnp-org:service:AVTransport:1';

  Future<String> _soap(String action, String args) async {
    final body = '<?xml version="1.0" encoding="utf-8"?>'
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
        's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>'
        '<u:$action xmlns:u="$_ns"><InstanceID>0</InstanceID>$args</u:$action>'
        '</s:Body></s:Envelope>';
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final req = await c.postUrl(Uri.parse(device.controlUrl!));
      req.headers.set(HttpHeaders.contentTypeHeader, 'text/xml; charset="utf-8"');
      req.headers.set('SOAPACTION', '"$_ns#$action"');
      final bytes = utf8.encode(body);
      req.contentLength = bytes.length;
      req.add(bytes);
      final r = await req.close().timeout(const Duration(seconds: 10));
      final text = await r.transform(utf8.decoder).join();
      if (r.statusCode >= 400) {
        final code = RegExp(r'<errorDescription>([^<]*)<').firstMatch(text)?.group(1);
        throw Exception('The TV refused $action${code != null ? ': $code' : ' (${r.statusCode})'}');
      }
      return text;
    } finally {
      c.close(force: true);
    }
  }

  static String _hms(double s) {
    final d = Duration(milliseconds: (s * 1000).round());
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.inHours}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
  }

  static double? _secs(String? t) {
    if (t == null || !t.contains(':')) return null;
    final p = t.split(':');
    if (p.length != 3) return null;
    final v = (int.tryParse(p[0]) ?? 0) * 3600 + (int.tryParse(p[1]) ?? 0) * 60 + (double.tryParse(p[2]) ?? 0);
    return v.toDouble();
  }

  @override
  Future<void> load(String url, {required String title, String? poster, String? contentType, double startAt = 0}) async {
    final type = contentType ?? castContentType(url);
    final meta = '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">'
        '<item id="0" parentID="-1" restricted="1"><dc:title>${_xmlEscape(title)}</dc:title>'
        '<upnp:class>object.item.videoItem</upnp:class>'
        '<res protocolInfo="http-get:*:$type:*">${_xmlEscape(url)}</res></item></DIDL-Lite>';
    try {
      await _soap('Stop', '');
    } catch (_) {}
    await _soap('SetAVTransportURI',
        '<CurrentURI>${_xmlEscape(url)}</CurrentURI><CurrentURIMetaData>${_xmlEscape(meta)}</CurrentURIMetaData>');
    await _soap('Play', '<Speed>1</Speed>');
    if (startAt > 5) {
      // Many TVs only take a seek once playback has started.
      for (var i = 0; i < 10; i++) {
        await Future.delayed(const Duration(seconds: 1));
        try {
          await seek(startAt);
          break;
        } catch (_) {}
      }
    }
  }

  @override
  Future<void> play() => _soap('Play', '<Speed>1</Speed>');
  @override
  Future<void> pause() => _soap('Pause', '');
  @override
  Future<void> seek(double seconds) =>
      _soap('Seek', '<Unit>REL_TIME</Unit><Target>${_hms(seconds < 0 ? 0 : seconds)}</Target>');
  @override
  Future<void> stop() => _soap('Stop', '');

  @override
  Future<CastStatus> status() async {
    final t = await _soap('GetTransportInfo', '');
    final state = RegExp(r'<CurrentTransportState>([^<]*)<').firstMatch(t)?.group(1) ?? '';
    final p = await _soap('GetPositionInfo', '');
    String? get(String n) => RegExp('<$n>([^<]*)<').firstMatch(p)?.group(1);
    return CastStatus(
      playing: state == 'PLAYING',
      buffering: state == 'TRANSITIONING',
      ended: state == 'STOPPED' || state == 'NO_MEDIA_PRESENT',
      position: _secs(get('RelTime')),
      duration: _secs(get('TrackDuration')),
    );
  }

  @override
  Future<void> close() async {}
}

// ------------------------------------------------------------------ Chromecast

class _ChromecastSession implements CastSession {
  @override
  final CastDevice device;
  final SecureSocket _socket;
  final _buf = BytesBuilder();
  Timer? _ping;
  int _req = 1;
  final _waiting = <int, Completer<Map<String, dynamic>>>{};
  String? _transportId;
  String? _sessionId;
  int? _mediaSessionId;
  Map<String, dynamic>? _lastMedia;
  String? _error;
  bool _closed = false;

  static const _receiverNs = 'urn:x-cast:com.google.cast.receiver';
  static const _mediaNs = 'urn:x-cast:com.google.cast.media';
  static const _defaultReceiver = 'CC1AD845';

  _ChromecastSession(this.device, this._socket);

  static Future<_ChromecastSession> connect(CastDevice d) async {
    final s = await SecureSocket.connect(d.host, d.port,
        onBadCertificate: (_) => true, timeout: const Duration(seconds: 6));
    final c = _ChromecastSession(d, s);
    s.listen(c._onData, onDone: () => c._closed = true, onError: (_) => c._closed = true);
    c._send('receiver-0', 'urn:x-cast:com.google.cast.tp.connection', {'type': 'CONNECT'});
    c._ping = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!c._closed) c._send('receiver-0', 'urn:x-cast:com.google.cast.tp.heartbeat', {'type': 'PING'});
    });
    return c;
  }

  // CastMessage protobuf: 1 protocol_version, 2 source_id, 3 destination_id,
  // 4 namespace, 5 payload_type, 6 payload_utf8.
  static List<int> _varint(int v) {
    final out = <int>[];
    while (v > 0x7F) {
      out.add((v & 0x7F) | 0x80);
      v >>= 7;
    }
    out.add(v);
    return out;
  }

  static List<int> _str(int field, String s) {
    final b = utf8.encode(s);
    return [(field << 3) | 2, ..._varint(b.length), ...b];
  }

  void _send(String dest, String ns, Map<String, dynamic> payload) {
    if (_closed) throw Exception('The connection to ${device.name} closed');
    final msg = <int>[
      0x08, 0, // protocol_version CASTV2_1_0
      ..._str(2, 'sender-0'),
      ..._str(3, dest),
      ..._str(4, ns),
      0x28, 0, // payload_type STRING
      ..._str(6, jsonEncode(payload)),
    ];
    final len = ByteData(4)..setUint32(0, msg.length);
    _socket.add([...len.buffer.asUint8List(), ...msg]);
  }

  Future<Map<String, dynamic>> _request(String dest, String ns, Map<String, dynamic> payload,
      {Duration timeout = const Duration(seconds: 10)}) {
    final id = _req++;
    final c = Completer<Map<String, dynamic>>();
    _waiting[id] = c;
    _send(dest, ns, {...payload, 'requestId': id});
    return c.future.timeout(timeout, onTimeout: () {
      _waiting.remove(id);
      throw TimeoutException('${device.name} didn\'t answer');
    });
  }

  void _onData(Uint8List data) {
    _buf.add(data);
    var bytes = _buf.takeBytes();
    var o = 0;
    while (bytes.length - o >= 4) {
      final len = ByteData.sublistView(bytes, o, o + 4).getUint32(0);
      if (bytes.length - o - 4 < len) break;
      _onMessage(bytes.sublist(o + 4, o + 4 + len));
      o += 4 + len;
    }
    if (o < bytes.length) _buf.add(bytes.sublist(o));
  }

  void _onMessage(Uint8List m) {
    String? ns, payload;
    var o = 0;
    while (o < m.length) {
      final key = m[o++];
      final field = key >> 3, wire = key & 7;
      if (wire == 0) {
        while (m[o++] & 0x80 != 0) {}
      } else if (wire == 2) {
        var len = 0, shift = 0;
        while (true) {
          final b = m[o++];
          len |= (b & 0x7F) << shift;
          if (b & 0x80 == 0) break;
          shift += 7;
        }
        final s = utf8.decode(m.sublist(o, o + len), allowMalformed: true);
        if (field == 4) ns = s;
        if (field == 6) payload = s;
        o += len;
      } else {
        return;
      }
    }
    if (payload == null) return;
    Map<String, dynamic> j;
    try {
      j = Map<String, dynamic>.from(jsonDecode(payload) as Map);
    } catch (_) {
      return;
    }
    final type = j['type'];
    if (ns == 'urn:x-cast:com.google.cast.tp.heartbeat' && type == 'PING') {
      _send('receiver-0', ns!, {'type': 'PONG'});
      return;
    }
    if (type == 'CLOSE') _closed = true;
    if (type == 'MEDIA_STATUS') {
      final list = (j['status'] as List?) ?? const [];
      if (list.isNotEmpty) {
        final st = Map<String, dynamic>.from(list.first as Map);
        _mediaSessionId = (st['mediaSessionId'] as num?)?.toInt() ?? _mediaSessionId;
        _lastMedia = {...?_lastMedia, ...st};
        if (st['idleReason'] == 'ERROR') _error = 'The TV couldn\'t play this stream';
      }
    }
    if (type == 'LOAD_FAILED' || type == 'LOAD_CANCELLED' || type == 'INVALID_REQUEST') {
      _error = 'The TV couldn\'t play this stream';
    }
    final id = (j['requestId'] as num?)?.toInt();
    if (id != null && id != 0) _waiting.remove(id)?.complete(j);
  }

  @override
  Future<void> load(String url, {required String title, String? poster, String? contentType, double startAt = 0}) async {
    _error = null;
    _lastMedia = null;
    if (_transportId == null) {
      final r = await _request('receiver-0', _receiverNs, {'type': 'LAUNCH', 'appId': _defaultReceiver},
          timeout: const Duration(seconds: 20));
      final apps = ((r['status'] as Map?)?['applications'] as List?) ?? const [];
      final app = apps.cast<Map>().where((a) => a['appId'] == _defaultReceiver).firstOrNull;
      if (app == null) throw Exception('${device.name} didn\'t start its player');
      _transportId = '${app['transportId']}';
      _sessionId = '${app['sessionId']}';
      _send(_transportId!, 'urn:x-cast:com.google.cast.tp.connection', {'type': 'CONNECT'});
    }
    final r = await _request(
        _transportId!,
        _mediaNs,
        {
          'type': 'LOAD',
          'sessionId': _sessionId,
          'autoplay': true,
          'currentTime': startAt,
          'media': {
            'contentId': url,
            'contentUrl': url,
            'streamType': 'BUFFERED',
            'contentType': contentType ?? castContentType(url),
            'metadata': {
              'metadataType': 0,
              'title': title,
              if (poster != null) 'images': [
                {'url': poster}
              ],
            },
          },
        },
        timeout: const Duration(seconds: 30));
    if (r['type'] != 'MEDIA_STATUS') throw Exception(_error ?? 'The TV couldn\'t play this stream');
  }

  Future<void> _media(String type, [Map<String, dynamic> extra = const {}]) async {
    if (_transportId == null || _mediaSessionId == null) return;
    await _request(_transportId!, _mediaNs, {'type': type, 'mediaSessionId': _mediaSessionId, ...extra});
  }

  @override
  Future<void> play() => _media('PLAY');
  @override
  Future<void> pause() => _media('PAUSE');
  @override
  Future<void> seek(double seconds) => _media('SEEK', {'currentTime': seconds < 0 ? 0 : seconds});
  @override
  Future<void> stop() async {
    if (_sessionId != null) {
      try {
        await _request('receiver-0', _receiverNs, {'type': 'STOP', 'sessionId': _sessionId});
      } catch (_) {}
    }
    _transportId = null;
    _sessionId = null;
    _mediaSessionId = null;
  }

  @override
  Future<CastStatus> status() async {
    if (_closed) return const CastStatus(ended: true, error: 'The connection to the TV closed');
    if (_transportId != null) {
      try {
        await _request(_transportId!, _mediaNs, {'type': 'GET_STATUS'}, timeout: const Duration(seconds: 5));
      } catch (_) {}
    }
    final st = _lastMedia ?? const {};
    final state = st['playerState'];
    final media = st['media'] as Map?;
    return CastStatus(
      playing: state == 'PLAYING',
      buffering: state == 'BUFFERING' || state == 'LOADING',
      ended: state == 'IDLE' && st['idleReason'] == 'FINISHED',
      position: (st['currentTime'] as num?)?.toDouble(),
      duration: (media?['duration'] as num?)?.toDouble(),
      error: _error,
    );
  }

  @override
  Future<void> close() async {
    _ping?.cancel();
    try {
      await _socket.close();
    } catch (_) {}
    _closed = true;
  }
}

// ------------------------------------------------------------------ Roku

/// Rokus play a link with their built-in "Play on Roku" player (the one
/// phone apps cast to), driven through Roku's remote-control API.
class _RokuNotFound implements Exception {}

class _RokuSession implements CastSession {
  @override
  final CastDevice device;
  _RokuSession(this.device);

  static const _playOnRoku = '15985';
  /// "Media Assistant", a free Roku app that plays a video link the same way.
  /// Used when it's installed, and on Rokus that lost "Play on Roku".
  static const _mediaAssistant = '782875';

  Uri _u(String path, [Map<String, String>? q]) =>
      Uri(scheme: 'http', host: device.host, port: device.port, path: path, queryParameters: q);

  Future<String> _req(String method, Uri uri) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final req = method == 'POST' ? await c.postUrl(uri) : await c.getUrl(uri);
      if (method == 'POST') req.contentLength = 0;
      final r = await req.close().timeout(const Duration(seconds: 10));
      final text = await r.transform(utf8.decoder).join();
      if (r.statusCode == 403) {
        throw Exception('The Roku blocked it. On the Roku: Settings > System > Advanced system settings > '
            'Control by mobile apps > Network access: Default or Permissive');
      }
      // No "Play on Roku" player on this Roku: handing it a video, or opening
      // the player, both answer 404.
      if (r.statusCode == 404 &&
          (uri.path.startsWith('/input/') || uri.path == '/launch/$_playOnRoku' || uri.path == '/launch/$_mediaAssistant')) {
        throw _RokuNotFound();
      }
      if (r.statusCode >= 400) throw Exception('The Roku refused it (${r.statusCode})');
      return text;
    } finally {
      c.close(force: true);
    }
  }

  Future<void> _key(String key) => _req('POST', _u('/keypress/$key'));

  @override
  Future<void> load(String url, {required String title, String? poster, String? contentType, double startAt = 0}) async {
    final type = contentType ?? castContentType(url);
    final format = type.contains('matroska')
        ? 'mkv'
        : type.contains('mpegURL')
            ? 'hls'
            : type.contains('mp2t')
                ? 'ts'
                : 'mp4';
    // Media Assistant first when it's installed: it keeps working on Rokus
    // where "Play on Roku" is missing or turned off.
    if (await _hasApp(_mediaAssistant)) {
      await _sendTo(_mediaAssistant, url, title, poster, format, running: await _activeApp() == _mediaAssistant);
      return;
    }
    try {
      try {
        await _sendTo(_playOnRoku, url, title, poster, format, running: true);
      } on _RokuNotFound {
        // Start the player first, then hand it the video.
        await _req('POST', _u('/launch/$_playOnRoku'));
        await Future.delayed(const Duration(seconds: 3));
        await _sendTo(_playOnRoku, url, title, poster, format, running: true);
      }
    } on _RokuNotFound {
      // No "Play on Roku" on this TV: show Media Assistant's page in the
      // Roku Channel Store so it can be added with the remote.
      try {
        await _req('POST', _u('/install/$_mediaAssistant'));
      } catch (_) {
        try {
          await _req('POST', _u('/launch/11', {'contentID': _mediaAssistant}));
        } catch (_) {}
      }
      throw Exception('This Roku can\'t take videos from apps on its own. The TV is now showing '
          '"Media Assistant" (free) in the Roku Channel Store: press Add app with the Roku remote, '
          'then cast again.');
    }
  }

  Future<bool> _hasApp(String id) async {
    try {
      return (await _req('GET', _u('/query/apps'))).contains('id="$id"');
    } catch (_) {
      return false;
    }
  }

  Future<String?> _activeApp() async {
    try {
      return RegExp(r'<app[^>]*\sid="([^"]+)"').firstMatch(await _req('GET', _u('/query/active-app')))?.group(1);
    } catch (_) {
      return null;
    }
  }

  /// Hands the video to a player app: straight in when it's open, or by
  /// starting it with the video.
  Future<void> _sendTo(String app, String url, String title, String? poster, String format,
      {required bool running}) async {
    await _req(
        'POST',
        _u(running ? '/input/$app' : '/launch/$app', {
          't': 'v',
          'u': url,
          'videoName': title,
          'videoFormat': format,
          if (poster != null) 'k': poster,
        }));
  }

  Future<Map<String, String?>> _player() async {
    final xml = await _req('GET', _u('/query/media-player'));
    String? attr(String n) => RegExp('<player[^>]*\\s$n="([^"]*)"').firstMatch(xml)?.group(1);
    String? tag(String n) => RegExp('<$n[^>]*>([^<]*)</$n>').firstMatch(xml)?.group(1);
    return {'state': attr('state'), 'position': tag('position'), 'duration': tag('duration')};
  }

  static double? _ms(String? v) {
    final n = double.tryParse((v ?? '').replaceAll(RegExp(r'[^0-9.]'), ''));
    return n == null ? null : n / 1000;
  }

  @override
  Future<void> play() async {
    if ((await _player())['state'] != 'play') await _key('Play');
  }

  @override
  Future<void> pause() async {
    if ((await _player())['state'] == 'play') await _key('Play');
  }

  @override
  Future<void> seek(double seconds) async {
    final now = _ms((await _player())['position']) ?? 0;
    if (seconds < now) {
      // Roku's own "instant replay": back a few seconds.
      await _key('InstantReplay');
    } else {
      throw Exception('Rokus can\'t jump ahead from here: use the Roku remote\'s fast-forward');
    }
  }

  @override
  Future<void> stop() => _key('Back');

  @override
  Future<CastStatus> status() async {
    final p = await _player();
    final state = p['state'];
    return CastStatus(
      playing: state == 'play',
      buffering: state == 'buffer' || state == 'startup',
      ended: state == 'close' || state == 'stop',
      position: _ms(p['position']),
      duration: _ms(p['duration']),
      error: state == 'error' ? 'The Roku couldn\'t play this stream' : null,
    );
  }

  @override
  Future<void> close() async {}
}
