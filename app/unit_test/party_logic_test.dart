import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/party_logic.dart';

// Run with: flutter test unit_test   (from app/)

void main() {
  const steady = Duration(seconds: 2);

  group('ready', () {
    test('just opened is not ready (the file is open but nothing is loaded yet)', () {
      expect(PartyLogic.ready(dur: 1400, buffering: false, pos: 0, bufferedTo: 0.5, steadyFor: steady), isFalse);
      expect(PartyLogic.ready(dur: 1400, buffering: false, pos: 0, bufferedTo: 20, steadyFor: Duration.zero), isFalse);
      expect(PartyLogic.ready(dur: 0, buffering: false, pos: 0, bufferedTo: 0, steadyFor: steady), isFalse);
      expect(PartyLogic.ready(dur: 1400, buffering: true, pos: 0, bufferedTo: 20, steadyFor: steady), isFalse);
    });

    test('loaded a few seconds ahead is ready', () {
      expect(PartyLogic.ready(dur: 1400, buffering: false, pos: 0, bufferedTo: 8, steadyFor: steady), isTrue);
      // Near the end there's less than 3 s left to load
      expect(PartyLogic.ready(dur: 1400, buffering: false, pos: 1398, bufferedTo: 1399.5, steadyFor: steady), isTrue);
      // A player that doesn't say how much is loaded: steady is enough
      expect(PartyLogic.ready(dur: 1400, buffering: false, pos: 0, bufferedTo: 0, steadyFor: steady), isTrue);
    });

    test('a guest waiting to start has to be at the spot', () {
      expect(PartyLogic.ready(dur: 1400, buffering: false, pos: 0, bufferedTo: 8, steadyFor: steady, spot: 300), isFalse);
      expect(
          PartyLogic.ready(dur: 1400, buffering: false, pos: 300.4, bufferedTo: 310, steadyFor: steady, spot: 300), isTrue);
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

  group('canStart', () {
    final host = {'name': 'Bryan', 'host': true, 'ready': true};
    test('started for someone to join: waits until they join and load', () {
      expect(PartyLogic.canStart([host], leaderReady: true, needSomeone: true), isFalse);
      expect(PartyLogic.canStart([host, {'name': 'Sam', 'ready': false}], leaderReady: true, needSomeone: true), isFalse);
      expect(PartyLogic.canStart([host, {'name': 'Sam', 'ready': true}], leaderReady: true, needSomeone: true), isTrue);
    });
    test('the leader has to be loaded too', () {
      expect(PartyLogic.canStart([host, {'name': 'Sam', 'ready': true}], leaderReady: false, needSomeone: false), isFalse);
    });
    test('a lobby pick with nobody there starts right away', () {
      expect(PartyLogic.canStart([host], leaderReady: true, needSomeone: false), isTrue);
    });
  });

  test('byViewer: only a press just before counts', () {
    final now = DateTime(2026, 12, 20, 12);
    expect(PartyLogic.byViewer(null, now), isFalse);
    expect(PartyLogic.byViewer(now.subtract(const Duration(milliseconds: 300)), now), isTrue);
    expect(PartyLogic.byViewer(now.subtract(const Duration(seconds: 10)), now), isFalse);
  });
}
