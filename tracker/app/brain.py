"""The "brain": finds streams with a profile's addons and ranks them with
that profile's preferences, so every device (PC, phone, Fire TV) gets the
same picks without doing the work itself.

The ranking mirrors app/lib/stream_picker.dart.
"""

from __future__ import annotations

import asyncio
import json
import re
import time
from dataclasses import dataclass
from typing import Any
from urllib.parse import quote

import httpx

# ---------------------------------------------------------------- languages

# (code, iso codes, names) - same list as app/lib/languages.dart
LANGUAGES: list[tuple[str, list[str], list[str]]] = [
    ("eng", ["eng", "en"], ["english"]),
    ("jpn", ["jpn", "ja", "jp"], ["japanese", "日本語"]),
    ("spa", ["spa", "es"], ["spanish", "español", "espanol", "castellano"]),
    ("spa-la", ["es-419", "es-mx", "es-la"], ["latino", "latin american", "latinoamericano"]),
    ("fre", ["fre", "fra", "fr"], ["french", "français", "francais"]),
    ("ger", ["ger", "deu", "de"], ["german", "deutsch"]),
    ("ita", ["ita", "it"], ["italian", "italiano"]),
    ("por", ["por", "pt"], ["portuguese", "português", "portugues"]),
    ("por-br", ["pt-br"], ["brazilian", "brasil", "brazil"]),
    ("rus", ["rus", "ru"], ["russian", "русский"]),
    ("kor", ["kor", "ko"], ["korean", "한국어"]),
    ("chi", ["chi", "zho", "zh"], ["chinese", "mandarin", "中文"]),
    ("hin", ["hin", "hi"], ["hindi"]),
    ("ara", ["ara", "ar"], ["arabic"]),
    ("pol", ["pol", "pl"], ["polish", "polski"]),
    ("dut", ["dut", "nld", "nl"], ["dutch", "nederlands"]),
    ("tur", ["tur", "tr"], ["turkish", "türkçe"]),
    ("swe", ["swe", "sv"], ["swedish", "svenska"]),
    ("tha", ["tha", "th"], ["thai"]),
    ("vie", ["vie", "vi"], ["vietnamese"]),
    ("ind", ["ind", "id"], ["indonesian"]),
]

FLAGS = {
    "🇬🇧": "eng", "🇺🇸": "eng", "🇯🇵": "jpn", "🇪🇸": "spa", "🇲🇽": "spa-la",
    "🇫🇷": "fre", "🇩🇪": "ger", "🇮🇹": "ita", "🇵🇹": "por", "🇧🇷": "por-br",
    "🇷🇺": "rus", "🇰🇷": "kor", "🇨🇳": "chi", "🇹🇼": "chi", "🇮🇳": "hin",
    "🇸🇦": "ara", "🇵🇱": "pol", "🇳🇱": "dut", "🇹🇷": "tur", "🇸🇪": "swe",
    "🇹🇭": "tha", "🇻🇳": "vie", "🇮🇩": "ind",
}

_LATIN = re.compile(r"^[a-z ]+$")
_CODE_TO_LANG = {c: code for code, codes, _ in LANGUAGES for c in codes if "-" not in c}


def _text_parts(s: dict) -> list[str]:
    hints = s.get("behaviorHints") or {}
    return [plain_text(str(x)) for x in (s.get("name"), s.get("title"), s.get("description"), hints.get("filename")) if x]


# ---------------------------------------------------------------- fancy text
# Same rules as app/lib/fancy_text.dart.

_SMALL_CAPS = {
    0x1D00: "A", 0x0299: "B", 0x1D04: "C", 0x1D05: "D", 0x1D07: "E", 0xA730: "F",
    0x0262: "G", 0x029C: "H", 0x026A: "I", 0x1D0A: "J", 0x1D0B: "K", 0x029F: "L",
    0x1D0D: "M", 0x0274: "N", 0x1D0F: "O", 0x1D18: "P", 0x01EB: "Q", 0x0280: "R",
    0xA731: "S", 0x1D1B: "T", 0x1D1C: "U", 0x1D20: "V", 0x1D21: "W", 0x028F: "Y",
    0x1D22: "Z",
}
_SUPERSCRIPTS = {
    0x1D43: "a", 0x1D47: "b", 0x1D9C: "c", 0x1D48: "d", 0x1D49: "e", 0x1DA0: "f",
    0x1D4D: "g", 0x02B0: "h", 0x2071: "i", 0x02B2: "j", 0x1D4F: "k", 0x02E1: "l",
    0x1D50: "m", 0x207F: "n", 0x1D52: "o", 0x1D56: "p", 0x02B3: "r", 0x02E2: "s",
    0x1D57: "t", 0x1D58: "u", 0x1D5B: "v", 0x02B7: "w", 0x02E3: "x", 0x02B8: "y",
    0x1DBB: "z",
    0x2070: "0", 0x00B9: "1", 0x00B2: "2", 0x00B3: "3", 0x2074: "4", 0x2075: "5",
    0x2076: "6", 0x2077: "7", 0x2078: "8", 0x2079: "9", 0x207B: "-",
    0x2080: "0", 0x2081: "1", 0x2082: "2", 0x2083: "3", 0x2084: "4", 0x2085: "5",
    0x2086: "6", 0x2087: "7", 0x2088: "8", 0x2089: "9",
}


def _math(cp: int) -> str | None:
    if 0x1D400 <= cp <= 0x1D6A3:
        i = (cp - 0x1D400) % 52
        return chr(0x41 + i) if i < 26 else chr(0x61 + i - 26)
    if 0x1D7CE <= cp <= 0x1D7FF:
        return chr(0x30 + (cp - 0x1D7CE) % 10)
    return None


def plain_text(s: str) -> str:
    """Small capitals -> upper case words, superscripts -> separate lower-case
    words, maths letters/digits -> plain ("ᴊᴀ · sᴜʙ (ᴇɴᶠᵒʳᶜᵉᵈ)" -> "JA · SUB (EN forced)")."""
    out: list[str] = []
    word: list[str] = []
    has_small = False
    in_super = False

    def end_word() -> None:
        nonlocal has_small
        if word:
            w = "".join(word)
            out.append(w.upper() if has_small else w)
            word.clear()
            has_small = False

    for c in s:
        cp = ord(c)
        sup = _SUPERSCRIPTS.get(cp)
        if sup is not None:
            end_word()
            if not in_super:
                out.append(" ")
            in_super = True
            out.append(sup)
            continue
        in_super = False
        small = _SMALL_CAPS.get(cp)
        if small is not None:
            word.append(small)
            has_small = True
            continue
        ch = _math(cp) or c
        if ch.isascii() and ch.isalpha():
            word.append(ch)
        else:
            end_word()
            out.append(ch)
    end_word()
    return "".join(out)


_LANG_LINE_WORDS = {"SUB", "SUBS", "DUB", "DUBS", "DUAL", "MULTI", "AUDIO"}
_LANG_LINE_NOTES = {"forced", "dub", "dubs", "sdh", "cc", "signs", "songs", "full"}


def language_line(line: str) -> tuple[set[str], set[str]] | None:
    """ "✓ JA · EN · SUB (EN)" -> ({"jpn", "eng"}, {"eng"}); None for any line
    that isn't only language codes and these words."""
    tokens = re.findall(r"[A-Za-z]+", line)
    if not tokens:
        return None
    audio: set[str] = set()
    subs: set[str] = set()
    in_subs = False
    codes = 0
    for t in tokens:
        if t == t.lower():
            if t not in _LANG_LINE_NOTES:
                return None
            continue
        if t != t.upper():
            return None
        if t in _LANG_LINE_WORDS:
            if t in ("SUB", "SUBS"):
                in_subs = True
            continue
        lang = _CODE_TO_LANG.get(t.lower())
        if lang is None:
            return None
        codes += 1
        (subs if in_subs else audio).add(lang)
    if codes == 0:
        return None
    trimmed = line.strip()
    marked = len(tokens) > 1 or re.search(r"[·|,/]", line) is not None or not re.match(r"[A-Za-z]", trimmed)
    return (audio, subs) if marked else None


@dataclass
class StreamInfo:
    height: int | None
    hevc: bool
    av1: bool
    hdr: bool
    dolby_vision: bool
    uncached: bool
    true_hd: bool = False  # Dolby TrueHD audio: the app's player can't decode it

    @property
    def dolby_vision_only(self) -> bool:
        return self.dolby_vision and not self.hdr


def parse_info(s: dict) -> StreamInfo:
    t = " ".join(_text_parts(s)).lower()

    def has(p: str) -> bool:
        return re.search(p, t) is not None

    height = None
    if has(r"2160p|\b4k\b|\buhd\b"):
        height = 2160
    elif has(r"1440p|\b2k\b"):
        height = 1440
    elif has(r"1080p|\bfhd\b"):
        height = 1080
    elif has(r"720p|\bhd\b"):
        height = 720
    elif has(r"576p|480p|\bsd\b"):
        height = 480
    return StreamInfo(
        height=height,
        hevc=has(r"hevc|x265|h\.?265"),
        av1=has(r"\bav1\b"),
        hdr=has(r"hdr"),
        dolby_vision=has(r"\bdv\b|dolby ?vision|\bdovi\b"),
        uncached="⏳" in t or has(r"uncached|not cached|\[download\]"),
        true_hd=has(r"true ?-?hd"),
    )


@dataclass
class StreamLanguages:
    audio: set[str]
    multi_audio: bool
    subs: set[str]
    multi_subs: bool

    @staticmethod
    def _same(a: str, b: str) -> bool:
        return a.split("-")[0] == b.split("-")[0]

    def audio_score(self, pref: str) -> int:
        """2 = has your language, 1 = not stated / multi, 0 = only others."""
        if not pref:
            return 1
        if any(a == pref or self._same(a, pref) for a in self.audio):
            return 2
        if not self.audio or self.multi_audio:
            return 1
        return 0

    def sub_score(self, pref: str) -> int:
        if not pref or pref == "off":
            return 1
        if any(self._same(x, pref) for x in self.subs) or self.multi_subs:
            return 2
        return 1


def parse_languages(s: dict) -> StreamLanguages:
    raw = " \n ".join(_text_parts(s))
    lower = raw.lower()
    audio: set[str] = set()
    subs: set[str] = set()

    # Language lists from formatters: "✓ JA · EN · SUB (EN)", "✓ EN · DUB".
    for line in raw.split("\n"):
        found = language_line(line)
        if found:
            audio |= found[0]
            subs |= found[1]

    for code, codes, names in LANGUAGES:
        words = [n for n in names if _LATIN.match(n)] + [c.upper() for c in codes if len(c) == 3]
        for w in words:
            is_code = w == w.upper()
            esc = re.escape(w)
            if is_code:
                sub = re.compile(f"(?<![A-Za-z]){esc}[ ._-]?[Ss][Uu][Bb]")
                word = re.compile(f"(?<![A-Za-z]){esc}(?![A-Za-z])")
                hay = raw
            else:
                sub = re.compile(f"(?<![a-z]){esc}[ ._-]?(sub|subs|subbed|subtitles?)(?![a-z])")
                word = re.compile(f"(?<![a-z]){esc}(?![a-z])")
                hay = lower
            if sub.search(hay):
                subs.add(code)
                if len(word.findall(hay)) > len(sub.findall(hay)):
                    audio.add(code)
            elif word.search(hay):
                audio.add(code)
        for n in names:
            if not _LATIN.match(n) and n in lower:
                audio.add(code)
    for flag, code in FLAGS.items():
        if flag in raw:
            audio.add(code)
    if re.search(r"(?<![a-z])esubs?(?![a-z])", lower):
        subs.add("eng")

    multi_subs = re.search(r"multi(?:ple)?[ ._-]?sub", lower) is not None
    multi_audio = (
        re.search(r"multi[ ._-]?audio", lower) is not None
        or re.search(r"(?<![a-z])multi(?![ ._-]?subs?)(?![a-z])", lower) is not None
    )
    # "Dual Audio" anime releases have English + Japanese even when only a
    # Japanese flag is shown; "Dub" means an English dub.
    if re.search(r"dual[ ._-]?audio", lower):
        audio.update(["eng", "jpn"])
    if re.search(r"(?<![a-z])(dub|dubs|dubbed|english dub)(?![a-z])", lower) and not (audio - {"eng", "jpn"}):
        audio.add("eng")
    if not subs and re.search(r"(?<![a-z])(sub|subbed)(?![a-z])", lower):
        subs.add("eng")
    return StreamLanguages(audio, multi_audio, subs, multi_subs)


def release_group(s: dict) -> str | None:
    hints = s.get("behaviorHints") or {}
    for text in (hints.get("filename"), s.get("title"), s.get("description")):
        if not text:
            continue
        line = str(text).split("\n")[0].strip()
        m = re.match(r"^\[([^\]]{2,30})\]", line)
        if m:
            return m.group(1).strip()
        m = re.search(r"-([A-Za-z0-9]{2,15})(?:\.(?:mkv|mp4|avi|m4v|webm|ts))?$", line)
        if m:
            return m.group(1)
    return None


def affinity(s: dict, memory: dict | None) -> int:
    """3 = same source (bingeGroup), 2 = same group and quality, 1 = same group."""
    if not memory:
        return 0
    binge = (s.get("behaviorHints") or {}).get("bingeGroup")
    if memory.get("b") and binge == memory.get("b"):
        return 3
    g, want = release_group(s), memory.get("g")
    if not want or not g or g.lower() != str(want).lower():
        return 0
    return 2 if parse_info(s).height == memory.get("h") else 1


@dataclass
class Prefs:
    max_height: int = 1080
    avoid_dv_only: bool = True
    skip_uncached: bool = True
    audio: str = ""
    subs: str = ""
    avoid_truehd: bool = True  # the device's player can't decode Dolby TrueHD


# Debrid services, as AIOStreams and similar addons label their streams
# ("[RD⚡]", "[TB+]", "Real-Debrid", ...).
DEBRID_SERVICES: dict[str, re.Pattern] = {
    "tb": re.compile(r"\[TB|\bTB\b|torbox", re.IGNORECASE),
    "rd": re.compile(r"\[RD|\bRD\b|real[- ]?debrid", re.IGNORECASE),
    "ad": re.compile(r"\[AD|\bAD\b|all[- ]?debrid", re.IGNORECASE),
    "pm": re.compile(r"\[PM|\bPM\b|premiumize", re.IGNORECASE),
    "dl": re.compile(r"\[DL|debrid[- ]?link", re.IGNORECASE),
    "ed": re.compile(r"\[ED|easy[- ]?debrid", re.IGNORECASE),
    "oc": re.compile(r"\[OC|offcloud", re.IGNORECASE),
}


def stream_service(stream: dict) -> str | None:
    """Which debrid service a stream comes through ("rd", "tb", ...), if it says."""
    text = " ".join(str(stream.get(k) or "") for k in ("name", "title", "description"))
    for key, pattern in DEBRID_SERVICES.items():
        if pattern.search(text):
            return key
    return None


def rank(streams: list[dict], prefs: Prefs, memory: dict | None = None) -> list[int]:
    """Indexes of playable streams, best first (same rules as the app)."""
    keys = []
    for i, s in enumerate(streams):
        if not s.get("url"):
            continue
        info = parse_info(s)
        lang = parse_languages(s)
        audio = lang.audio_score(prefs.audio)
        if prefs.skip_uncached and info.uncached:
            group = 9
        elif audio == 0:
            group = 5
        elif prefs.avoid_dv_only and info.dolby_vision_only:
            group = 2
        elif info.true_hd and prefs.avoid_truehd:
            group = 2  # this device would play it with no sound
        elif info.height is not None and info.height > prefs.max_height:
            group = 1
        else:
            group = 0
        keys.append(((group, -audio, -affinity(s, memory), -lang.sub_score(prefs.subs), i), i))
    keys.sort()
    return [i for _, i in keys]


# ---------------------------------------------------------------- settings


def _decode(v: Any, default: Any) -> Any:
    """Settings are stored the way the app keeps them: some values are JSON
    text inside the JSON."""
    if v is None:
        return default
    if isinstance(v, str) and v[:1] in "[{":
        try:
            return json.loads(v)
        except ValueError:
            return default
    return v


def profile_setup(settings: dict, meta_id: str | None, max_height: int) -> tuple[list[str], Prefs, dict | None]:
    addons = [str(u) for u in _decode(settings.get("addonUrls"), []) if u]
    show = (_decode(settings.get("showLangs"), {}) or {}).get(meta_id or "", {}) or {}
    releases = _decode(settings.get("releaseMemory"), {}) or {}
    prefs = Prefs(
        max_height=max_height,
        avoid_dv_only=settings.get("avoidDvOnly", True) is not False,
        skip_uncached=settings.get("skipUncached", True) is not False,
        audio=str(show.get("a", settings.get("audioLang") or "")),
        subs=str(show.get("s", settings.get("subtitleLang") or "")),
    )
    return addons, prefs, releases.get(meta_id or "") if meta_id else None


# ---------------------------------------------------------------- addons

_client: httpx.AsyncClient | None = None
_manifests: dict[str, tuple[float, dict]] = {}
MANIFEST_TTL = 600


def client() -> httpx.AsyncClient:
    global _client
    if _client is None:
        _client = httpx.AsyncClient(timeout=25, follow_redirects=True, headers={"User-Agent": "MediaTracker"})
    return _client


def normalize_url(u: str) -> str:
    u = u.strip()
    if u.startswith("stremio://"):
        u = "https://" + u[10:]
    if not u.startswith("http"):
        u = "https://" + u
    if not u.endswith("/manifest.json"):
        u = u.rstrip("/") + "/manifest.json"
    return u


async def manifest(url: str) -> dict:
    now = time.monotonic()
    hit = _manifests.get(url)
    if hit and now - hit[0] < MANIFEST_TTL:
        return hit[1]
    r = await client().get(url)
    r.raise_for_status()
    m = r.json()
    _manifests[url] = (now, m)
    return m


def supports(m: dict, resource: str, type_: str, id_: str) -> bool:
    for r in m.get("resources") or []:
        name = r if isinstance(r, str) else (r or {}).get("name")
        if name != resource:
            continue
        types = (None if isinstance(r, str) else r.get("types")) or m.get("types") or []
        prefixes = (None if isinstance(r, str) else r.get("idPrefixes"))
        if prefixes is None:
            prefixes = m.get("idPrefixes")
        if types and type_ not in types:
            return False
        if not prefixes:
            return True
        return any(id_.startswith(p) for p in prefixes)
    return False


async def _addon_streams(url: str, type_: str, video_id: str) -> dict | None:
    try:
        m = await manifest(url)
    except Exception as e:  # noqa: BLE001 - report any addon failure
        return {"addon": url, "streams": [], "error": f"Couldn't load addon: {e}"}
    if not supports(m, "stream", type_, video_id):
        return None
    name = m.get("name") or m.get("id") or url
    base = url[: -len("/manifest.json")]
    try:
        r = await client().get(f"{base}/stream/{type_}/{quote(video_id, safe='')}.json")
        r.raise_for_status()
        streams = [s for s in (r.json().get("streams") or []) if isinstance(s, dict)]
        return {"addon": name, "streams": streams, "error": None}
    except Exception as e:  # noqa: BLE001
        return {"addon": name, "streams": [], "error": str(e) or type(e).__name__}


async def find_streams(settings: dict, type_: str, video_id: str, meta_id: str | None, max_height: int,
                       prefer: dict | None = None, truehd_ok: bool = False,
                       auto_hidden: set[str] | None = None, cached_only: bool = False) -> dict:
    """prefer: {"b", "g", "h"} release to stick to (e.g. the episode playing
    now), instead of the one saved for the show."""
    addons, prefs, memory = profile_setup(settings, meta_id, max_height)
    prefs.avoid_truehd = not truehd_ok
    if prefer:
        memory = prefer
    results = await asyncio.gather(*(_addon_streams(normalize_url(u), type_, video_id) for u in addons))
    groups = [r for r in results if r is not None]
    # Streams from services you hid (Settings > Playback), or whose account
    # has run out, aren't offered at all.
    hidden = {str(x) for x in _decode(settings.get("hiddenDebrid"), []) or []} | (auto_hidden or set())
    hidden_count: dict[str, int] = {}
    # Friends' profiles only get streams that play instantly (cached): an
    # uncached one makes the debrid account download it.
    if hidden or cached_only:
        kept_groups = []
        for g in groups:
            kept = []
            for st in g.get("streams") or []:
                svc = stream_service(st)
                if svc in hidden:
                    hidden_count[svc] = hidden_count.get(svc, 0) + 1
                elif cached_only and parse_info(st).uncached:
                    hidden_count["uncached"] = hidden_count.get("uncached", 0) + 1
                else:
                    kept.append(st)
            kept_groups.append({**g, "streams": kept})
        groups = kept_groups
    flat: list[tuple[int, int]] = []
    all_streams: list[dict] = []
    for gi, g in enumerate(groups):
        for si, s in enumerate(g["streams"]):
            flat.append((gi, si))
            all_streams.append(s)
    order = rank(all_streams, prefs, memory)
    return {
        "addons": groups,
        # [addon index, stream index] pairs, best first
        "ranked": [list(flat[i]) for i in order],
        "prefs": {"audio": prefs.audio, "subs": prefs.subs, "max_height": prefs.max_height},
        "hidden": hidden_count,
    }


# ---------------------------------------------------------------- addon proxy
#
# Devices send their addon requests through the server. Answers are cached
# (shared by everyone; addon links already contain their own config) and
# home-screen catalogs are refreshed in the background, so Home opens fast.

_cache: dict[str, tuple[float, Any]] = {}
CACHE_MAX = 3000


def _ttl(url: str) -> int:
    if url.endswith("/manifest.json"):
        return 600
    if "/catalog/" in url:
        return 60 * 60 if "search=" in url else 20 * 60
    if "/meta/" in url:
        return 60 * 60  # new episodes show up within the hour
    if "/subtitles/" in url:
        return 60 * 60
    return 0  # streams: always fresh (debrid links expire)


def allowed(url: str, addon_urls: list[str]) -> bool:
    """Only proxy addons in this profile's own list (not an open proxy)."""
    for a in addon_urls:
        base = normalize_url(a)[: -len("/manifest.json")]
        if url == base + "/manifest.json" or url.startswith(base + "/"):
            return True
    return False


async def fetch_json(url: str, fresh: bool = False) -> Any:
    now = time.monotonic()
    ttl = _ttl(url)
    hit = _cache.get(url)
    if hit and not fresh and ttl and now - hit[0] < ttl:
        return hit[1]
    r = await client().get(url)
    if r.status_code != 200:
        raise httpx.HTTPStatusError(f"HTTP {r.status_code}", request=r.request, response=r)
    data = r.json()
    if ttl:
        if len(_cache) >= CACHE_MAX:
            for k in sorted(_cache, key=lambda k: _cache[k][0])[: CACHE_MAX // 5]:
                _cache.pop(k, None)
        _cache[url] = (now, data)
        if url.endswith("/manifest.json"):
            _manifests[url] = (now, data)
    return data


def home_catalog_urls(m: dict, base: str) -> list[str]:
    """Catalogs that show on Home: those that don't need a search/genre."""
    urls = []
    for c in m.get("catalogs") or []:
        extra = c.get("extra") or []
        if any(e.get("isRequired") for e in extra if isinstance(e, dict)) or c.get("extraRequired"):
            continue
        cid = quote(str(c.get("id", "")), safe="!~*'()")
        urls.append(f"{base}/catalog/{c.get('type')}/{cid}.json")
    return urls


async def warm(addon_lists: list[list[str]]) -> int:
    """Refresh manifests and home catalogs for every profile's addons."""
    urls = {normalize_url(u) for lst in addon_lists for u in lst}
    sem = asyncio.Semaphore(6)
    done = 0

    async def one(u: str, fresh: bool) -> Any:
        nonlocal done
        async with sem:
            try:
                data = await fetch_json(u, fresh=fresh)
                done += 1
                return data
            except Exception:  # noqa: BLE001 - an addon being down is normal
                return None

    manifests = await asyncio.gather(*(one(u, True) for u in urls))
    catalogs = [
        cu
        for u, m in zip(urls, manifests)
        if isinstance(m, dict)
        for cu in home_catalog_urls(m, u[: -len("/manifest.json")])
    ]
    await asyncio.gather(*(one(c, True) for c in catalogs))
    return done



# ---------------------------------------------------------------- new episodes

async def meta_for(addon_urls: list[str], type_: str, meta_id: str) -> dict | None:
    """A title's details from the first of the profile's addons that has it."""
    for u in addon_urls:
        url = normalize_url(u)
        try:
            m = await fetch_json(url)
        except Exception:  # noqa: BLE001
            continue
        if not isinstance(m, dict) or not supports(m, "meta", type_, meta_id):
            continue
        base = url[: -len("/manifest.json")]
        try:
            mid = quote(meta_id, safe="!~*'()")
            data = await fetch_json(f"{base}/meta/{type_}/{mid}.json")
        except Exception:  # noqa: BLE001
            continue
        meta = data.get("meta") if isinstance(data, dict) else None
        if isinstance(meta, dict) and meta.get("videos") is not None:
            return meta
    return None
