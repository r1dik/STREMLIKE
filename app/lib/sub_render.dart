import 'dart:convert';
import 'dart:typed_data';

/// Who draws the subtitles on screen.
///
/// Styled subtitles (ASS/SSA, used by most anime releases) carry their own
/// fonts, positions, sign translations and karaoke, and picture subtitles
/// (Blu-ray PGS, DVD) are images. mpv draws both itself with libass, so they
/// look the way the release made them. Everything else (SRT, WebVTT...) is
/// plain text that the app draws with your size, height and background
/// settings.
///
/// [codec] is mpv's `current-tracks/sub/codec` ('' or null when subtitles
/// are off).
bool mpvDrawsSubs(String? codec) {
  final c = (codec ?? '').trim().toLowerCase();
  if (c.isEmpty) return false;
  return _mpvCodecs.contains(c);
}

const _mpvCodecs = {
  // styled text
  'ass', 'ssa',
  // pictures
  'hdmv_pgs_subtitle', 'pgssub', 'dvd_subtitle', 'dvdsub', 'dvb_subtitle',
  'dvbsub', 'xsub', 'hdmv_text_subtitle',
};

/// System fonts tried (in this order) as the fallback font on Android, where
/// libass can't see the system fonts by itself. Names are file names inside
/// /system/fonts. Regular first, then the bold to go with it.
const androidSystemFonts = [
  ['RobotoStatic-Regular.ttf', 'RobotoStatic-Bold.ttf'],
  ['Roboto-Regular.ttf', 'Roboto-Bold.ttf'],
  ['NotoSans-Regular.ttf', 'NotoSans-Bold.ttf'],
  ['DroidSans.ttf', 'DroidSans-Bold.ttf'],
];

/// First set from [androidSystemFonts] whose regular file exists, as the
/// files that exist (regular first). Empty when none does.
List<String> pickSystemFonts(bool Function(String name) exists) {
  for (final set in androidSystemFonts) {
    if (!exists(set.first)) continue;
    return set.where(exists).toList();
  }
  return const [];
}

/// The font family name stored in a TrueType/OpenType file (its `name`
/// table, name ID 1), which is what libass matches fonts by. Null if the
/// file can't be read.
String? fontFamilyName(Uint8List bytes) {
  try {
    final d = ByteData.sublistView(bytes);
    var base = 0;
    // A font collection (.ttc): use the first font.
    if (bytes.length >= 16 && ascii.decode(bytes.sublist(0, 4), allowInvalid: true) == 'ttcf') {
      base = d.getUint32(12);
    }
    final tables = d.getUint16(base + 4);
    int? nameAt;
    for (var i = 0; i < tables; i++) {
      final rec = base + 12 + i * 16;
      final tag = ascii.decode(bytes.sublist(rec, rec + 4), allowInvalid: true);
      if (tag == 'name') {
        nameAt = d.getUint32(rec + 8);
        break;
      }
    }
    if (nameAt == null) return null;
    final count = d.getUint16(nameAt + 2);
    final strings = nameAt + d.getUint16(nameAt + 4);
    String? best, other;
    for (var i = 0; i < count; i++) {
      final r = nameAt + 6 + i * 12;
      final platform = d.getUint16(r);
      final encoding = d.getUint16(r + 2);
      final language = d.getUint16(r + 4);
      final nameId = d.getUint16(r + 6);
      final length = d.getUint16(r + 8);
      final offset = d.getUint16(r + 10);
      if (nameId != 1) continue;
      final raw = bytes.sublist(strings + offset, strings + offset + length);
      String text;
      if (platform == 3 || platform == 0) {
        // UTF-16 big endian
        final units = <int>[];
        for (var j = 0; j + 1 < raw.length; j += 2) {
          units.add((raw[j] << 8) | raw[j + 1]);
        }
        text = String.fromCharCodes(units);
      } else if (platform == 1 && encoding == 0) {
        text = latin1.decode(raw);
      } else {
        continue;
      }
      text = text.trim();
      if (text.isEmpty) continue;
      if (platform == 3 && language == 0x409) {
        best = text;
        break;
      }
      other ??= text;
    }
    return best ?? other;
  } catch (_) {
    return null;
  }
}
