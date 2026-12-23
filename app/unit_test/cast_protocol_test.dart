import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/cast.dart';

import 'support/fakes.dart';

// Run with: flutter test unit_test   (from app/)
// Casting to a pretend smart TV (DLNA) and a pretend Roku over real HTTP.

void main() {
  useLocalServers();
  setUp(() => HttpOverrides.global = null);

  test('a smart TV gets the video, starts where you were, and reports back', () async {
    var state = 'STOPPED', at = 0;
    String? uri;
    final asked = <String>[];
    final tv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    tv.listen((r) async {
      final body = await utf8.decodeStream(r);
      final action = r.headers.value('soapaction')!.split('#').last.replaceAll('"', '');
      asked.add(action);
      var out = '';
      switch (action) {
        case 'SetAVTransportURI':
          uri = RegExp('<CurrentURI>(.*?)</CurrentURI>').firstMatch(body)![1];
        case 'Play':
          state = 'PLAYING';
        case 'Pause':
          state = 'PAUSED_PLAYBACK';
        case 'Stop':
          state = 'STOPPED';
        case 'Seek':
          final p = RegExp(r'<Target>(\d+):(\d+):(\d+)<').firstMatch(body)!;
          at = int.parse(p[1]!) * 3600 + int.parse(p[2]!) * 60 + int.parse(p[3]!);
        case 'GetTransportInfo':
          out = '<CurrentTransportState>$state</CurrentTransportState>';
        case 'GetPositionInfo':
          out = '<TrackDuration>0:24:00</TrackDuration><RelTime>0:${(at ~/ 60).toString().padLeft(2, '0')}:${(at % 60).toString().padLeft(2, '0')}</RelTime>';
      }
      r.response.write('<s:Envelope><s:Body>$out</s:Body></s:Envelope>');
      await r.response.close();
    });
    addTearDown(() => tv.close(force: true));
    final s = await CastDevice(
            kind: CastKind.dlna, name: 'TV', host: '127.0.0.1', port: tv.port, controlUrl: 'http://127.0.0.1:${tv.port}/ctl')
        .connect();
    await s.load('http://host.example/v.mkv?a=1&b=2', title: 'Tom & <Jerry>', startAt: 605);
    expect(uri, 'http://host.example/v.mkv?a=1&amp;b=2');
    var st = await s.status();
    expect((st.playing, st.position, st.duration, st.ended), (true, 605, 1440, false));
    await s.pause();
    st = await s.status();
    expect(st.playing || st.ended, isFalse);
    await s.seek(-5);
    expect((await s.status()).position, 0);
    await s.stop();
    expect((await s.status()).ended, isTrue);
  });

  test('a Roku gets the video, and says how to fix a missing player', () async {
    final asked = <String>[];
    var hasPlayer = true, playing = 'play';
    final roku = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    roku.listen((r) async {
      asked.add('${r.method} ${r.uri.path}');
      final p = r.uri.path;
      if (p == '/query/apps') r.response.write('<apps><app id="12">Netflix</app></apps>');
      if (p == '/query/media-player') {
        r.response.write('<player error="false" state="$playing"><position>61000 ms</position><duration>1440000 ms</duration></player>');
      }
      if (p == '/keypress/Play') playing = playing == 'play' ? 'pause' : 'play';
      if ((p.startsWith('/input/') || p == '/launch/15985') && !hasPlayer) r.response.statusCode = 404;
      if (p == '/input/15985' && hasPlayer) expect(r.uri.queryParameters['u'], 'http://host.example/v.mkv?a=1&b=2');
      await r.response.close();
    });
    addTearDown(() => roku.close(force: true));
    final s = await CastDevice(kind: CastKind.roku, name: 'Roku', host: '127.0.0.1', port: roku.port).connect();
    await s.load('http://host.example/v.mkv?a=1&b=2', title: 'Movie');
    expect(asked, contains('POST /input/15985'));
    final st = await s.status();
    expect((st.playing, st.position, st.duration), (true, 61, 1440));
    await s.pause();
    expect((await s.status()).playing, isFalse);
    await s.pause(); // already paused: not a toggle back on
    expect((await s.status()).playing, isFalse);
    await s.play();
    expect((await s.status()).playing, isTrue);
    hasPlayer = false;
    await expectLater(s.load('http://host.example/v.mkv', title: 'Movie'),
        throwsA(predicate((e) => '$e'.contains('Media Assistant'))));
    expect(asked, contains('POST /install/782875'));
  });
}
