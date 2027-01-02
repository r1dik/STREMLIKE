import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/party_logic.dart';

// Run with: flutter test unit_test   (from app/)

void main() {
  const steady = Duration(seconds: 2);

  group('ready', () {
    test('just opened is not ready (the file is open but nothing is loaded yet)', () {
      expect(PartyLogic.ready(dur: 1400, loading: false, pos: 0, ahead: 0.5, steadyFor: steady), isFalse);
      expect(PartyLogic.ready(dur: 1400, loading: false, pos: 0, ahead: 20, steadyFor: Duration.zero), isFalse);
      expect(PartyLogic.ready(dur: 0, loading: false, pos: 0, ahead: 0, steadyFor: steady), isFalse);
      expect(PartyLogic.ready(dur: 1400, loading: true, pos: 0, ahead: 20, steadyFor: steady), isFalse);
    });

    test('loaded a few seconds ahead is ready', () {
      expect(PartyLogic.ready(dur: 1400, loading: false, pos: 0, ahead: 8, steadyFor: steady), isTrue);
      // Near the end there's less than 3 s left to load
      expect(PartyLogic.ready(dur: 1400, loading: false, pos: 1398, ahead: 1.5, steadyFor: steady), isTrue);
      // A very big picture on a TV stick: all it has room for is under 3 s
      expect(PartyLogic.ready(dur: 1400, loading: false, pos: 0, ahead: 2, cacheFull: true, steadyFor: steady), isTrue);
    });

    test('a player that doesn\'t say how much is loaded gets longer', () {
      expect(PartyLogic.ready(dur: 1400, loading: false, pos: 0, ahead: null, steadyFor: steady), isFalse);
      expect(
          PartyLogic.ready(dur: 1400, loading: false, pos: 0, ahead: null, steadyFor: const Duration(seconds: 7)), isTrue);
    });

    test('a guest has to be where everyone is', () {
      bool at(double pos, {double slack = PartyLogic.spotSlack}) =>
          PartyLogic.ready(dur: 1400, loading: false, pos: pos, ahead: 10, steadyFor: steady, spot: 300, slack: slack);
      expect(at(0), isFalse);
      expect(at(300.4), isTrue);
      expect(at(296, slack: PartyLogic.catchUpSlack), isTrue);
      expect(at(200, slack: PartyLogic.catchUpSlack), isFalse);
    });
  });

  test('reportBuffering: a short dip while playing is not a stall; waiting counts until ready', () {
    expect(PartyLogic.reportBuffering(playing: true, dur: 1400, buffering: false, ready: false), isFalse);
    expect(PartyLogic.reportBuffering(playing: true, dur: 1400, buffering: true, ready: false), isTrue);
    expect(PartyLogic.reportBuffering(playing: true, dur: 0, buffering: false, ready: false), isTrue);
    expect(PartyLogic.reportBuffering(playing: false, dur: 1400, buffering: false, ready: false), isTrue);
    expect(PartyLogic.reportBuffering(playing: false, dur: 1400, buffering: false, ready: true), isFalse);
  });

  test('leaderFix: a lost pause or play is sent again', () {
    expect(PartyLogic.leaderFix(serverPlaying: true, playing: false, serverPos: 100, pos: 100), 'pause');
    expect(PartyLogic.leaderFix(serverPlaying: false, playing: true, serverPos: 100, pos: 100), 'play');
    expect(PartyLogic.leaderFix(serverPlaying: false, playing: false, serverPos: 100, pos: 160), 'seek');
    expect(PartyLogic.leaderFix(serverPlaying: false, playing: false, serverPos: 100, pos: 100.5), isNull);
    expect(PartyLogic.leaderFix(serverPlaying: true, playing: true, serverPos: 100, pos: 103), isNull);
  });

  group('mayStart', () {
    Map m(String name, bool ready, {bool host = false}) => {'name': name, 'host': host, 'ready': ready};
    final leader = m('Jo', true, host: true);
    test('Play works once everyone has a check mark', () {
      expect(PartyLogic.mayStart([leader, m('Sam', false)]), isFalse);
      expect(PartyLogic.mayStart([leader, m('Sam', true), m('Alex', false)]), isFalse);
      expect(PartyLogic.mayStart([leader, m('Sam', true), m('Alex', true)]), isTrue);
    });
    test('nobody joined: Play is up to the leader', () => expect(PartyLogic.mayStart([leader]), isTrue));
    test('going without someone who never loads', () {
      expect(PartyLogic.mayStart([leader, m('Sam', false)], withoutWaiting: true), isTrue);
    });
    test('the leader has to be loaded either way', () {
      final l = m('Jo', false, host: true);
      expect(PartyLogic.mayStart([l, m('Sam', true)]), isFalse);
      expect(PartyLogic.mayStart([l, m('Sam', false)], withoutWaiting: true), isFalse);
    });
    test('who everyone is waiting for', () {
      expect(PartyLogic.names(PartyLogic.notReady([leader, m('Sam', false)])), 'Sam');
      expect(PartyLogic.names([m('Sam', false), m('Alex', false)]), 'Sam and Alex');
      expect(PartyLogic.names([m('Sam', false), m('Alex', false), m('Kim', false)]), 'Sam, Alex and Kim');
    });
  });

  test('an answer older than the last one is left alone', () {
    expect(PartyLogic.outdated(4, 5), isTrue);
    expect(PartyLogic.outdated(5, 5), isFalse);
  });

  test('byViewer: only a press just before counts', () {
    final now = DateTime(2026, 12, 20, 12);
    expect(PartyLogic.byViewer(null, now), isFalse);
    expect(PartyLogic.byViewer(now.subtract(const Duration(milliseconds: 300)), now), isTrue);
    expect(PartyLogic.byViewer(now.subtract(const Duration(seconds: 10)), now), isFalse);
  });
}
