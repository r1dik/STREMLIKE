/// Languages you can pick as a preference, with the ways video files label
/// them (ISO 639-2 and 639-1 codes, plus names that show up in track titles).
class Language {
  final String code; // stored preference
  final String name;
  final List<String> codes;
  final List<String> names;
  const Language(this.code, this.name, this.codes, this.names);

  bool matches(String? lang, String? title) {
    final l = (lang ?? '').toLowerCase().trim();
    if (l.isNotEmpty) {
      // "en-US" -> "en"
      final base = l.split(RegExp(r'[-_]')).first;
      if (codes.contains(l) || codes.contains(base)) return true;
      if (names.any((n) => l == n)) return true;
    }
    final t = (title ?? '').toLowerCase();
    if (t.isEmpty) return false;
    return names.any((n) => RegExp(r'^[a-z ]+$').hasMatch(n)
        ? RegExp('\\b${RegExp.escape(n)}\\b').hasMatch(t)
        : t.contains(n));
  }
}

const languages = <Language>[
  Language('eng', 'English', ['eng', 'en'], ['english']),
  Language('jpn', 'Japanese', ['jpn', 'ja', 'jp'], ['japanese', '日本語']),
  Language('spa', 'Spanish', ['spa', 'es'], ['spanish', 'español', 'espanol', 'castellano']),
  Language('spa-la', 'Spanish (Latin America)', ['es-419', 'es-mx', 'es-la'], ['latino', 'latin american', 'latinoamericano']),
  Language('fre', 'French', ['fre', 'fra', 'fr'], ['french', 'français', 'francais']),
  Language('ger', 'German', ['ger', 'deu', 'de'], ['german', 'deutsch']),
  Language('ita', 'Italian', ['ita', 'it'], ['italian', 'italiano']),
  Language('por', 'Portuguese', ['por', 'pt'], ['portuguese', 'português', 'portugues']),
  Language('por-br', 'Portuguese (Brazil)', ['pt-br'], ['brazilian', 'brasil', 'brazil']),
  Language('rus', 'Russian', ['rus', 'ru'], ['russian', 'русский']),
  Language('kor', 'Korean', ['kor', 'ko'], ['korean', '한국어']),
  Language('chi', 'Chinese', ['chi', 'zho', 'zh'], ['chinese', 'mandarin', '中文']),
  Language('hin', 'Hindi', ['hin', 'hi'], ['hindi']),
  Language('ara', 'Arabic', ['ara', 'ar'], ['arabic']),
  Language('pol', 'Polish', ['pol', 'pl'], ['polish', 'polski']),
  Language('dut', 'Dutch', ['dut', 'nld', 'nl'], ['dutch', 'nederlands']),
  Language('tur', 'Turkish', ['tur', 'tr'], ['turkish', 'türkçe']),
  Language('swe', 'Swedish', ['swe', 'sv'], ['swedish', 'svenska']),
  Language('tha', 'Thai', ['tha', 'th'], ['thai']),
  Language('vie', 'Vietnamese', ['vie', 'vi'], ['vietnamese']),
  Language('ind', 'Indonesian', ['ind', 'id'], ['indonesian']),
];

Language? languageByCode(String code) {
  for (final l in languages) {
    if (l.code == code) return l;
  }
  return null;
}

/// Picks the best track for a preferred language. Commentary and
/// audio-description tracks are only used if nothing else matches.
/// For subtitles, full tracks beat "forced"/signs-only ones.
T? pickTrack<T>(
  List<T> tracks,
  Language lang, {
  required String? Function(T) language,
  required String? Function(T) title,
  bool subtitles = false,
}) {
  final matching = tracks.where((t) => lang.matches(language(t), title(t))).toList();
  if (matching.isEmpty) return null;
  int score(T t) {
    final ti = (title(t) ?? '').toLowerCase();
    var s = 0;
    if (ti.contains('commentary') || ti.contains('description') || ti.contains('descriptive')) s -= 10;
    if (subtitles && (ti.contains('forced') || ti.contains('signs') || ti.contains('songs'))) s -= 5;
    if (subtitles && (ti.contains('sdh') || ti.contains('cc'))) s -= 1;
    return s;
  }

  // Highest score wins; ties keep the file's own order.
  var best = matching.first;
  for (final t in matching.skip(1)) {
    if (score(t) > score(best)) best = t;
  }
  return best;
}
