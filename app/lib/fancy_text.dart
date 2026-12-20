import 'languages.dart';

/// Turns the "fancy" letters addon formatters like (AIOStreams templates)
/// into plain ASCII so stream text can be read:
/// - small capitals ("ᴊᴀ · ᴇɴ · sᴜʙ") become upper case ("JA · EN · SUB");
///   a word with any small capital is upper-cased whole ("sᴜʙ" -> "SUB")
/// - superscript letters and digits ("ᴇɴᶠᵒʳᶜᵉᵈ") become a separate lower-case
///   word ("EN forced"); subscript digits too
/// - bold / italic / sans-serif maths letters and digits ("𝟭𝟬𝟴𝟬𝗽") become plain.
/// Same rules as `plain_text` in tracker/app/brain.py.
String plainText(String s) {
  final out = StringBuffer();
  final word = StringBuffer();
  var wordHasSmallCap = false;
  var inSuper = false;

  void endWord() {
    if (word.isEmpty) return;
    out.write(wordHasSmallCap ? word.toString().toUpperCase() : word.toString());
    word.clear();
    wordHasSmallCap = false;
  }

  for (final r in s.runes) {
    final small = _smallCaps[r];
    final sup = _superscripts[r];
    if (sup != null) {
      endWord();
      if (!inSuper) out.write(' ');
      inSuper = true;
      out.write(sup);
      continue;
    }
    inSuper = false;
    if (small != null) {
      word.write(small);
      wordHasSmallCap = true;
      continue;
    }
    final math = _math(r);
    final ch = math ?? String.fromCharCode(r);
    if (RegExp(r'^[A-Za-z]$').hasMatch(ch)) {
      word.write(ch);
    } else {
      endWord();
      out.write(ch);
    }
  }
  endWord();
  return out.toString();
}

/// Mathematical alphanumerics (U+1D400-U+1D6A3 letters, U+1D7CE-U+1D7FF digits).
String? _math(int r) {
  if (r >= 0x1D400 && r <= 0x1D6A3) {
    final i = (r - 0x1D400) % 52;
    return String.fromCharCode(i < 26 ? 0x41 + i : 0x61 + i - 26);
  }
  if (r >= 0x1D7CE && r <= 0x1D7FF) return String.fromCharCode(0x30 + (r - 0x1D7CE) % 10);
  return null;
}

const _smallCaps = <int, String>{
  0x1D00: 'A', 0x0299: 'B', 0x1D04: 'C', 0x1D05: 'D', 0x1D07: 'E', 0xA730: 'F',
  0x0262: 'G', 0x029C: 'H', 0x026A: 'I', 0x1D0A: 'J', 0x1D0B: 'K', 0x029F: 'L',
  0x1D0D: 'M', 0x0274: 'N', 0x1D0F: 'O', 0x1D18: 'P', 0x01EB: 'Q', 0x0280: 'R',
  0xA731: 'S', 0x1D1B: 'T', 0x1D1C: 'U', 0x1D20: 'V', 0x1D21: 'W', 0x028F: 'Y',
  0x1D22: 'Z',
};

const _superscripts = <int, String>{
  0x1D43: 'a', 0x1D47: 'b', 0x1D9C: 'c', 0x1D48: 'd', 0x1D49: 'e', 0x1DA0: 'f',
  0x1D4D: 'g', 0x02B0: 'h', 0x2071: 'i', 0x02B2: 'j', 0x1D4F: 'k', 0x02E1: 'l',
  0x1D50: 'm', 0x207F: 'n', 0x1D52: 'o', 0x1D56: 'p', 0x02B3: 'r', 0x02E2: 's',
  0x1D57: 't', 0x1D58: 'u', 0x1D5B: 'v', 0x02B7: 'w', 0x02E3: 'x', 0x02B8: 'y',
  0x1DBB: 'z',
  0x2070: '0', 0x00B9: '1', 0x00B2: '2', 0x00B3: '3', 0x2074: '4', 0x2075: '5',
  0x2076: '6', 0x2077: '7', 0x2078: '8', 0x2079: '9', 0x207B: '-',
  0x2080: '0', 0x2081: '1', 0x2082: '2', 0x2083: '3', 0x2084: '4', 0x2085: '5',
  0x2086: '6', 0x2087: '7', 0x2088: '8', 0x2089: '9',
};

const _langLineWords = {'SUB', 'SUBS', 'DUB', 'DUBS', 'DUAL', 'MULTI', 'AUDIO'};
const _langLineNotes = {'forced', 'dub', 'dubs', 'sdh', 'cc', 'signs', 'songs', 'full'};

/// Language lists like "✓ JA · EN · SUB (EN · EN forced)" (after [plainText]):
/// codes before SUB are audio, codes after it are subtitles. Only lines made
/// entirely of language codes and these words count, so a title like "IT"
/// isn't read as Italian. Returns null for any other line.
({Set<String> audio, Set<String> subs})? languageLine(String line) {
  final tokens = RegExp(r'[A-Za-z]+').allMatches(line).map((m) => m[0]!).toList();
  if (tokens.isEmpty) return null;
  final audio = <String>{};
  final subs = <String>{};
  var inSubs = false;
  var codes = 0;
  for (final t in tokens) {
    if (t == t.toLowerCase()) {
      if (!_langLineNotes.contains(t)) return null;
      continue;
    }
    if (t != t.toUpperCase()) return null;
    if (_langLineWords.contains(t)) {
      if (t == 'SUB' || t == 'SUBS') inSubs = true;
      continue;
    }
    final lang = _codeToLang[t.toLowerCase()];
    if (lang == null) return null;
    codes++;
    (inSubs ? subs : audio).add(lang);
  }
  if (codes == 0) return null;
  // One bare code needs a list mark ("✓ JA") or a separator to count.
  final trimmed = line.trim();
  final marked = tokens.length > 1 || RegExp(r'[·|,/]').hasMatch(line) ||
      !RegExp(r'^[A-Za-z]').hasMatch(trimmed);
  return marked ? (audio: audio, subs: subs) : null;
}

final _codeToLang = {
  for (final l in languages)
    for (final c in l.codes)
      if (!c.contains('-')) c: l.code,
};
