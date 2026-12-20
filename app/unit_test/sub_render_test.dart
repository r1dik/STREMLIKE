import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stream_player/sub_render.dart';

// Run with: flutter test unit_test   (from app/)

void main() {
  group('mpvDrawsSubs', () {
    test('styled subtitles go to libass', () {
      expect(mpvDrawsSubs('ass'), isTrue);
      expect(mpvDrawsSubs('ssa'), isTrue);
      expect(mpvDrawsSubs(' ASS '), isTrue);
    });

    test('picture subtitles are drawn by mpv', () {
      expect(mpvDrawsSubs('hdmv_pgs_subtitle'), isTrue);
      expect(mpvDrawsSubs('dvd_subtitle'), isTrue);
      expect(mpvDrawsSubs('dvb_subtitle'), isTrue);
    });

    test('plain text keeps the app view with your settings', () {
      expect(mpvDrawsSubs('subrip'), isFalse);
      expect(mpvDrawsSubs('webvtt'), isFalse);
      expect(mpvDrawsSubs('mov_text'), isFalse);
      expect(mpvDrawsSubs('text'), isFalse);
    });

    test('no subtitles', () {
      expect(mpvDrawsSubs(null), isFalse);
      expect(mpvDrawsSubs(''), isFalse);
    });
  });

  group('pickSystemFonts', () {
    test('first family whose regular file exists, with its bold', () {
      final have = {'Roboto-Regular.ttf', 'Roboto-Bold.ttf', 'NotoSans-Regular.ttf'};
      expect(pickSystemFonts(have.contains), ['Roboto-Regular.ttf', 'Roboto-Bold.ttf']);
    });

    test('newer Android static Roboto wins', () {
      final have = {'RobotoStatic-Regular.ttf', 'Roboto-Regular.ttf'};
      expect(pickSystemFonts(have.contains), ['RobotoStatic-Regular.ttf']);
    });

    test('nothing found', () {
      expect(pickSystemFonts((_) => false), isEmpty);
    });
  });

  group('fontFamilyName', () {
    test('reads the bundled app font', () {
      final bytes = File('assets/fonts/AtkinsonHyperlegible-Regular.ttf').readAsBytesSync();
      expect(fontFamilyName(bytes), 'Atkinson Hyperlegible');
    });

    test('bold file has the same family', () {
      final bytes = File('assets/fonts/AtkinsonHyperlegible-Bold.ttf').readAsBytesSync();
      expect(fontFamilyName(bytes), 'Atkinson Hyperlegible');
    });

    test('garbage is not a font', () {
      expect(fontFamilyName(Uint8List.fromList(List.filled(40, 7))), isNull);
      expect(fontFamilyName(Uint8List(0)), isNull);
    });
  });
}
