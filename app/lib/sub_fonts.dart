import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

import 'app_log.dart';
import 'device.dart';
import 'sub_render.dart';

/// Fallback font for styled (ASS) subtitles on Android and Fire TV.
///
/// mpv's libass can't see Android's system fonts, so a styled subtitle that
/// asks for a font the video doesn't carry (Arial, Trebuchet...) would show
/// nothing. Fonts inside the video file still load as usual; this only
/// gives libass something to fall back to: the system's Roboto when the
/// device has it, else the app's own Atkinson Hyperlegible.
class SubFonts {
  static Future<({String dir, String family})?>? _ready;

  /// Folder of fallback fonts plus the family name to ask for, or null if
  /// none could be set up. Done once per run.
  static Future<({String dir, String family})?> android() => _ready ??= _prepare();

  static const _bundled = [
    'assets/fonts/AtkinsonHyperlegible-Regular.ttf',
    'assets/fonts/AtkinsonHyperlegible-Bold.ttf',
    'assets/fonts/AtkinsonHyperlegible-Italic.ttf',
  ];

  static Future<({String dir, String family})?> _prepare() async {
    try {
      final base = Device.supportDir.isNotEmpty ? Device.supportDir : Device.cacheDir;
      if (base.isEmpty) return null;
      final dir = Directory('$base/subfonts');
      if (!await dir.exists()) await dir.create(recursive: true);

      // Keep only the fonts we put there this run (libass loads every file
      // in the folder).
      final wanted = <String, List<int> Function()>{};
      const system = '/system/fonts';
      final picked = pickSystemFonts((n) => File('$system/$n').existsSync());
      for (final n in picked) {
        wanted[n] = () => File('$system/$n').readAsBytesSync();
      }
      final fromAssets = <String, ByteData>{};
      if (picked.isEmpty) {
        for (final a in _bundled) {
          try {
            fromAssets[a.split('/').last] = await rootBundle.load(a);
          } catch (_) {}
        }
      }
      if (picked.isEmpty && fromAssets.isEmpty) return null;

      await for (final f in dir.list()) {
        final name = f.uri.pathSegments.last;
        if (!picked.contains(name) && !fromAssets.containsKey(name)) {
          try {
            await f.delete();
          } catch (_) {}
        }
      }
      String? family;
      for (final e in wanted.entries) {
        final bytes = Uint8List.fromList(e.value());
        final out = File('${dir.path}/${e.key}');
        if (!out.existsSync() || out.lengthSync() != bytes.length) await out.writeAsBytes(bytes);
        family ??= fontFamilyName(bytes);
      }
      for (final e in fromAssets.entries) {
        final bytes = e.value.buffer.asUint8List(e.value.offsetInBytes, e.value.lengthInBytes);
        final out = File('${dir.path}/${e.key}');
        if (!out.existsSync() || out.lengthSync() != bytes.length) await out.writeAsBytes(bytes);
        family ??= fontFamilyName(bytes);
      }
      family ??= picked.isNotEmpty ? 'Roboto' : 'Atkinson Hyperlegible';
      AppLog.add('Subtitles: fallback font $family (${picked.isNotEmpty ? 'system' : 'app'})');
      return (dir: dir.path, family: family);
    } catch (e) {
      AppLog.add('Subtitles: no fallback font ($e)');
      return null;
    }
  }
}
