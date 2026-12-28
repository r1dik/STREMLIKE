"""Type a category, get titles: "time travel anime", "80s horror movies",
"korean heist shows".

The words are matched against what TMDB and AniList already sort titles by:
genres on both, keywords on TMDB (needs your TMDB key) and tags on AniList (no
key). Both word lists are asked for live and saved for a day, so new tags and
keywords work without an update. TV networks ("90s Nickelodeon") are in
networks.py, because TMDB can't be asked for a network by name. Nothing is guessed: words neither of them
knows are reported back, so the app can say what it left out.
"""

from __future__ import annotations

import asyncio
import re
import time
import unicodedata
from dataclasses import dataclass, field
from datetime import date, timedelta
from typing import Any

from . import brain, browse, networks

KINDS = ("movies", "shows", "anime")
PER_KIND = 60  # titles per section, plus the newest ones
MIN_TAG_RANK = 60  # AniList: how much a tag has to apply (percent)
STRONG_TAG_RANK = 75  # what the show is really about: these come first
WORDS_TTL = 24 * 3600
RESULT_TTL = 3600

# ---------------------------------------------------------------- words

_IE = {"movie", "zombie", "cookie", "genie", "pixie", "rookie", "selfie", "hippie", "indie", "junkie", "eerie"}
_IRREGULAR = {"wolves": "wolf", "werewolves": "werewolf", "elves": "elf", "thieves": "thief", "women": "woman",
              "men": "man", "children": "child", "series": "series", "species": "species"}


def plain(text: str) -> list[str]:
    """Lower-case words without accents or punctuation ("Sci-Fi" -> sci, fi)."""
    t = unicodedata.normalize("NFKD", text.lower())
    t = "".join(c for c in t if not unicodedata.combining(c)).replace("'", "").replace("\u2019", "")
    return re.findall(r"[a-z0-9]+", t)


def singular(w: str) -> str:
    if w in _IRREGULAR:
        return _IRREGULAR[w]
    if len(w) <= 3 or not w.endswith("s") or w.endswith(("ss", "us", "is")):
        return w
    if w[:-1] in _IE:
        return w[:-1]
    if w.endswith("ies"):
        return w[:-3] + "y"
    if w.endswith(("sses", "shes", "ches", "xes", "zzes", "oes")):
        return w[:-2]
    return w[:-1]


def norm(text: str) -> str:
    """For comparing: "Vampires" and "vampire" are the same."""
    return " ".join(singular(w) for w in plain(text))


# What people type -> TMDB movie genre, TMDB show genre, AniList genre.
# None: that site has no such genre (its keywords / tags are used instead).
_GENRES: dict[str, tuple[int | None, int | None, str | None]] = {
    "action": (28, 10759, "Action"),
    "adventure": (12, 10759, "Adventure"),
    "animation": (16, 16, None),
    "comedy": (35, 35, "Comedy"),
    "crime": (80, 80, None),
    "documentary": (99, 99, None),
    "drama": (18, 18, "Drama"),
    "family": (10751, 10751, None),
    "fantasy": (14, 10765, "Fantasy"),
    "history": (36, None, None),
    "horror": (27, None, "Horror"),
    "kids": (10751, 10762, None),
    "mecha": (None, None, "Mecha"),
    "magical girl": (None, None, "Mahou Shoujo"),
    "music": (10402, None, "Music"),
    "mystery": (9648, 9648, "Mystery"),
    "psychological": (None, None, "Psychological"),
    "reality": (None, 10764, None),
    "romance": (10749, None, "Romance"),
    "science fiction": (878, 10765, "Sci-Fi"),
    "slice of life": (None, None, "Slice of Life"),
    "soap": (None, 10766, None),
    "sports": (None, None, "Sports"),
    "supernatural": (None, None, "Supernatural"),
    "thriller": (53, None, "Thriller"),
    "war": (10752, 10768, None),
    "western": (37, 37, None),
}
_GENRE_WORDS = {
    "animated": "animation", "cartoon": "animation", "funny": "comedy", "comedic": "comedy", "comedies": "comedy",
    "documentaries": "documentary", "docuseries": "documentary", "docs": "documentary", "dramatic": "drama",
    "historical": "history", "scary": "horror", "spooky": "horror", "kid": "kids", "children": "kids",
    "mystery": "mystery", "mysteries": "mystery", "mahou shoujo": "magical girl", "mahou shojo": "magical girl",
    "romantic": "romance", "love": "romance", "love story": "romance", "sci fi": "science fiction", "scifi": "science fiction",
    "sf": "science fiction", "sport": "sports", "soap opera": "soap", "reality tv": "reality",
    "cowboy": "western",
}
GENRES = {norm(k): (k, v) for k, v in _GENRES.items()}
GENRES.update({norm(w): (g, _GENRES[g]) for w, g in _GENRE_WORDS.items() if norm(w) not in GENRES})
_COMBOS = {"rom com": "romantic comedy", "romcom": "romantic comedy", "dramedy": "drama comedy",
           "k drama": "korean drama shows", "kdrama": "korean drama shows", "j horror": "japanese horror",
           "bollywood": "hindi", "docu drama": "documentary drama"}

# AniList calls some themes by another name (only ones it has are used).
_TAG_WORDS = {
    "time travel": ["Time Manipulation", "Time Loop"], "time loop": ["Time Loop"], "history": ["Historical"],
    "shonen": ["Shounen"], "shojo": ["Shoujo"], "robot": ["Robots"], "cooking": ["Food"], "food": ["Food"],
    "high school": ["School"], "crime": ["Crime"], "war": ["War"], "family": ["Family Life"], "kids": ["Kids"],
    "post apocalypse": ["Post-Apocalyptic"], "apocalypse": ["Post-Apocalyptic"], "video game": ["Video Games"],
    "game": ["Video Games", "E-Sports"], "sword fight": ["Swordplay"], "sword": ["Swordplay"],
    "strong female lead": ["Female Protagonist"], "female lead": ["Female Protagonist"],
    "villain": ["Anti-Hero", "Villainess"], "western": ["Wilderness"], "reincarnation": ["Reincarnation", "Isekai"],
}
# TMDB keywords under another name.
_KEYWORD_WORDS = {
    "based on book": "based on novel or book", "based on a book": "based on novel or book",
    "based on novel": "based on novel or book", "based on a novel": "based on novel or book",
    "true story": "based on true story", "based on a true story": "based on true story",
    "apocalypse": "post-apocalyptic future", "post apocalyptic": "post-apocalyptic future",
    "female lead": "female protagonist", "strong female lead": "female protagonist",
}
_TAG_WORDS = {norm(k): v for k, v in _TAG_WORDS.items()}
_KEYWORD_WORDS = {norm(k): v for k, v in _KEYWORD_WORDS.items()}

_LANGUAGES = {"korean": "ko", "japanese": "ja", "chinese": "zh", "french": "fr", "spanish": "es", "german": "de",
              "italian": "it", "hindi": "hi", "indian": "hi", "danish": "da", "swedish": "sv", "norwegian": "no",
              "turkish": "tr", "thai": "th", "portuguese": "pt", "polish": "pl", "russian": "ru"}

# Words that say nothing about the category itself.
_FILLER = {"a", "an", "the", "about", "based", "with", "where", "which", "that", "in", "on", "of", "set", "and", "or", "for",
           "to", "from", "some", "any", "good", "great", "best", "top", "popular", "favorite", "favourite", "list",
           "stuff", "thing", "kind", "category", "genre", "type", "style", "is", "are", "has", "have", "featuring",
           "new", "all", "my", "me", "give", "find", "involving", "themed", "theme", "watch", "really", "very", "i",
           "want", "please", "like", "s", "it", "their", "they", "who", "by", "at"}
_EDGE = {"a", "an", "the", "and", "or", "about", "with", "in", "to", "of", "for"}  # a phrase never starts or ends here

_KIND_WORDS = {"movie": "movies", "film": "movies", "flick": "movies", "show": "shows", "series": "shows",
               "tv": "shows", "television": "shows", "anime": "anime"}


@dataclass
class Term:
    """One theme from what was typed, and what each site calls it."""
    words: str
    genre: tuple[int | None, int | None, str | None] | None = None
    tags: list[str] = field(default_factory=list)
    keywords: list[int] = field(default_factory=list)  # exactly this theme
    related: list[int] = field(default_factory=list)  # "bank heist" for "heist"


@dataclass
class Category:
    kinds: list[str]
    terms: list[Term] = field(default_factory=list)
    missed: list[str] = field(default_factory=list)
    years: tuple[int, int] | None = None
    language: str | None = None
    language_word: str = ""
    anime_only: str | None = None  # "movie" / "series": just that kind of anime
    networks: list[networks.Network] = field(default_factory=list)
    network_ids: list[int] = field(default_factory=list)  # TMDB's numbers for them
    movies_on: str | None = None  # "Nickelodeon movies": TMDB can't tell

    @property
    def empty(self) -> bool:
        """Nothing usable, though something was typed besides "movies"."""
        return self.unknown and not self.years

    @property
    def unknown(self) -> bool:
        """No theme, network or language in it that anybody knows."""
        return bool(self.missed) and not (self.terms or self.networks or self.language)


def _years(text: str) -> tuple[str, tuple[int, int] | None]:
    """Takes "80s", "1990s", "2012" or "2010 to 2015" out of the text."""
    found: list[int] = []

    def decade(m: re.Match) -> str:
        two = int(m.group(2))
        start = int(m.group(1)) * 100 + two if m.group(1) else (1900 if two >= 30 else 2000) + two
        found.extend((start, start + 9))
        return " "

    def year(m: re.Match) -> str:
        found.append(int(m.group(1)))
        return " "

    text = re.sub(r"(?<!\d)(19|20)?(\d0)\s?['\u2019]?s\b", decade, text)
    left = re.sub(r"(?<!\d)(19[2-9]\d|20[0-4]\d)(?!\d)", year, text)
    if not found:
        return text, None
    return left, (min(found), max(found))


def split_kinds(words: list[str]) -> tuple[list[str], list[str], str | None]:
    """Which kinds were asked for, and the words left. "anime movies" is only
    anime films; "shows and anime" is both."""
    kinds: list[str] = []
    rest: list[str] = []
    joined = False
    for i, w in enumerate(words):
        kind = _KIND_WORDS.get(singular(w))
        if kind is None:
            rest.append(w)
            continue
        if kind not in kinds:
            kinds.append(kind)
        if i and words[i - 1] in ("and", "or") and any(_KIND_WORDS.get(singular(x)) for x in words[max(0, i - 3):i - 1]):
            joined = True
    if "anime" in kinds and len(kinds) == 2 and not joined:
        return ["anime"], rest, "movie" if "movies" in kinds else "series"
    return [k for k in KINDS if k in kinds] or list(KINDS), rest, None


# ---------------------------------------------------------------- what the sites know

_tags: tuple[float, list[dict]] | None = None
_keywords: dict[str, tuple[float, list[tuple[int, str]]]] = {}


async def _anilist(query: str, variables: dict[str, Any]) -> dict:
    r = await brain.client().post("https://graphql.anilist.co", timeout=20, json={"query": query, "variables": variables})
    r.raise_for_status()
    return r.json().get("data") or {}


async def anilist_tags() -> list[dict]:
    """Every AniList tag: [{"name", "description"}] (adult ones left out)."""
    global _tags
    if _tags and time.monotonic() - _tags[0] < WORDS_TTL:
        return _tags[1]
    data = await _anilist("query { MediaTagCollection { name description isAdult } }", {})
    tags = [t for t in data.get("MediaTagCollection") or [] if isinstance(t, dict) and t.get("name") and not t.get("isAdult")]
    if tags:
        _tags = (time.monotonic(), tags)
    return tags


async def tmdb_keywords(key: str, words: str) -> list[tuple[int, str]]:
    """TMDB keywords that look like these words: [(id, name)]."""
    hit = _keywords.get(words)
    if hit and time.monotonic() - hit[0] < WORDS_TTL:
        return hit[1]
    data = await browse._tmdb(key, "/search/keyword", {"query": words})
    out = [(k["id"], str(k.get("name") or "")) for k in data.get("results") or [] if isinstance(k, dict) and k.get("id")]
    if len(_keywords) > 2000:
        _keywords.clear()
    _keywords[words] = (time.monotonic(), out)
    return out


def match_tags(words: str, tags: list[dict], loose: bool) -> tuple[list[str], bool]:
    """AniList tags for these words, and whether it's a sure match (by name).
    [loose] also takes tags with the words in their name or description."""
    n = norm(words)
    by_name = {norm(t["name"]): t["name"] for t in tags}
    known = {t["name"] for t in tags}
    sure = [t for t in _TAG_WORDS.get(n, []) if t in known]
    if n in by_name and by_name[n] not in sure:
        sure.insert(0, by_name[n])
    if sure:
        return sure, True
    if not loose or len(n) < 4:
        return [], False
    named = [t["name"] for t in tags if f" {n} " in f" {norm(t['name'])} "]
    if named:
        return named[:4], False
    if len(n) < 5:
        return [], False
    # "time travel" is in "prominently features time-traveling ..."
    described = [t["name"] for t in tags if f" {n}" in f" {' '.join(plain(t.get('description') or ''))}"]
    return described[:3], False


class _Matcher:
    def __init__(self, tmdb_key: str, tags: list[dict]):
        self.key, self.tags = tmdb_key, tags

    async def keywords(self, words: str) -> tuple[list[int], list[int]]:
        """(exact, related) TMDB keyword ids."""
        if not self.key:
            return [], []
        other = _KEYWORD_WORDS.get(norm(words))
        n = norm(other or words)
        exact: list[int] = []
        related: list[int] = []
        asked = [other] if other else list(dict.fromkeys([words, " ".join(singular(w) for w in words.split())]))
        for q in asked:
            for id_, name in await tmdb_keywords(self.key, q):
                k = norm(name)
                if k == n:
                    exact.append(id_)
                elif len(n) >= 4 and f" {n} " in f" {k} ":
                    related.append(id_)
            if exact:
                break
        return list(dict.fromkeys(exact)), list(dict.fromkeys(related))[:10]

    async def term(self, words: str, loose: bool) -> Term | None:
        """What these words are on each site, or None if nobody knows them."""
        genre = GENRES.get(norm(words))
        tags, sure = match_tags(words, self.tags, loose or genre is not None)
        # Shows have no Horror, Romance... genre on TMDB: its keyword fills in.
        need_words = genre is None or genre[1][0] is None or genre[1][1] is None
        name = genre[0] if genre else words
        exact, related = await self.keywords(name) if need_words else ([], [])
        if genre is None and not sure and not exact and not (loose and (tags or related)):
            return None
        if not tags:
            tags = match_tags(words, self.tags, True)[0]
        return Term(words, genre[1] if genre else None, tags, exact, related)


def _separate(part: list[str]) -> bool:
    """"romantic comedy" and "korean drama" are two things, not one keyword."""
    phrase = norm(" ".join(part))
    return phrase not in GENRES and phrase != "korean war" and all(
        norm(w) in GENRES or w in _LANGUAGES for w in part)


def _called(words: list[str], i: int) -> bool:
    """The end of "fishing channel" says what to make, not what it's about."""
    return 0 < i == len(words) - 1 and words[i] in ("channel", "network")


async def parse(tmdb_key: str, text: str, tags: list[dict]) -> Category:
    left, years = _years(text.lower()[:100])
    # Before anything else: "Food Network" and "TV Land" aren't food and TV.
    on, rest = networks.take(left)
    movies_on = None
    if on and split_kinds(plain(rest))[0] == ["movies"]:
        on, movies_on = [], on[0].name  # maybe it's a theme too
    words = plain(rest if on else left)
    joined = " ".join(words)
    for short, full in _COMBOS.items():
        joined = re.sub(rf"\b{short}s?\b", full, joined)
    kinds, words, anime_only = split_kinds(joined.split())
    if on and kinds == list(KINDS):
        kinds = ["shows"]  # networks have shows; TMDB doesn't say it for movies
    cat = Category(kinds=kinds, years=years, anime_only=anime_only, networks=on, movies_on=movies_on)
    m = _Matcher(tmdb_key, tags)
    words = words[:10]
    i = 0
    while i < len(words):
        # The longest run of words somebody knows: "slice of life" before "life".
        for n in range(min(5, len(words) - i), 0, -1):
            part = words[i:i + n]
            if part[0] in _EDGE or part[-1] in _EDGE or all(singular(w) in _FILLER for w in part):
                continue
            if n == 1 and _called(words, i):
                continue
            if n > 1 and _separate(part):
                continue
            if n == 1 and part[0] in _LANGUAGES and cat.language is None:
                cat.language, cat.language_word = _LANGUAGES[part[0]], part[0]
                break
            term = await m.term(" ".join(part), loose=False)
            if term is None and n == 1 and len(part[0]) >= 4:
                term = await m.term(part[0], loose=True)
            if term is not None:
                if all(norm(t.words) != norm(term.words) for t in cat.terms):
                    cat.terms.append(term)
                break
        else:
            if singular(words[i]) not in _FILLER and not _called(words, i):
                cat.missed.append(words[i])
            i += 1
            continue
        i += n
    return cat


# ---------------------------------------------------------------- titles

def _keyword_filter(terms: list[Term], tv: bool) -> tuple[list[int], list[Term]] | None:
    """TMDB genres, and the terms that need keywords. None: TMDB doesn't know
    one of the terms for this kind."""
    genres: list[int] = []
    rest: list[Term] = []
    for t in terms:
        g = t.genre[1 if tv else 0] if t.genre else None
        if g is not None:
            genres.append(g)
        elif t.keywords or t.related:
            rest.append(t)
        else:
            return None
    return list(dict.fromkeys(genres)), rest


async def _discover(key: str, cat: Category, kind: str, anime: bool = False) -> list[dict]:
    """Movies ("movie") or shows ("tv") from TMDB: the best known ones, then
    the newest."""
    tv = kind == "tv"
    plan = _keyword_filter(cat.terms, tv)
    if plan is None or (cat.networks and not tv):
        return []
    genres, rest = plan
    if anime:
        genres = list(dict.fromkeys([16, *genres]))
    when = "first_air_date" if tv else "primary_release_date"
    base: dict[str, str] = {"include_adult": "false"}
    if genres:
        base["with_genres"] = ",".join(map(str, genres))
    if tv and not {10764, 10767} & set(genres):
        base["without_genres"] = "10767,10763"  # talk shows and news
    lang = "ja" if anime else cat.language
    if lang:
        base["with_original_language"] = lang
    if cat.years:
        base[f"{when}.gte"], base[f"{when}.lte"] = f"{cat.years[0]}-01-01", f"{cat.years[1]}-12-31"
    today = date.today()
    if not cat.years or cat.years[1] >= today.year:
        base[f"{when}.lte"] = today.isoformat()  # nothing that isn't out yet

    # Reality and documentary series get few votes on TMDB.
    votes = "1" if cat.networks else "5" if tv or anime else "20"

    async def get(kw: str, page: int = 1, **q: str) -> dict:
        params = {**base, "sort_by": "vote_count.desc", "vote_count.gte": votes, "page": str(page), **q}
        if kw:
            params["with_keywords"] = kw
        if not cat.networks:
            return await browse._tmdb(key, f"/discover/{kind}", params)
        # TMDB documents one network per question.
        parts = await asyncio.gather(*(
            browse._tmdb(key, f"/discover/{kind}", {**params, "with_networks": str(i)}) for i in cat.network_ids))
        by = "vote_count" if params["sort_by"].startswith("vote_count") else when
        return {
            "results": sorted((r for d in parts for r in d.get("results") or [] if isinstance(r, dict)),
                              key=lambda r: r.get(by) or (0 if by == "vote_count" else ""), reverse=True),
            "total_results": sum(int(d.get("total_results") or 0) for d in parts),
            "total_pages": max(int(d.get("total_pages") or 1) for d in parts),
        }

    # One theme: any of its keywords. Several: titles that have them all.
    if len(rest) > 1:
        kw = ",".join(str((t.keywords or t.related)[0]) for t in rest)
        first = await get(kw)
    elif rest:
        t = rest[0]
        kw = "|".join(map(str, t.keywords or t.related))
        first = await get(kw)
        if t.keywords and t.related and int(first.get("total_results") or 0) < 20:
            kw = "|".join(map(str, [*t.keywords, *t.related]))
            first = await get(kw)
    else:
        kw = ""
        first = await get(kw)
    pages = min(int(first.get("total_pages") or 1), PER_KIND // 20)
    more = [get(kw, p) for p in range(2, pages + 1)]
    if not cat.years:
        more.append(get(kw, sort_by=f"{when}.desc", **{f"{when}.gte": (today - timedelta(days=540)).isoformat(),
                                                       "vote_count.gte": votes if cat.networks else "5"}))
    raw: dict[int, dict] = {}
    for data in [first, *await asyncio.gather(*more)]:
        for r in data.get("results") or []:
            if isinstance(r, dict) and r.get("id"):
                raw.setdefault(r["id"], r)
    return await browse._tmdb_items(key, kind, list(raw.values()))


_ANIME_QUERY = """
query ($page: Int, $sort: [MediaSort], $genre: [String], $tag: [String], $rank: Int, $formats: [MediaFormat],
       $from: FuzzyDateInt, $to: FuzzyDateInt, $popularity: Int) {
  Page(page: $page, perPage: 50) {
    pageInfo { hasNextPage }
    media(type: ANIME, isAdult: false, sort: $sort, genre_in: $genre, tag_in: $tag, minimumTagRank: $rank,
          format_in: $formats, startDate_greater: $from, startDate_lesser: $to, popularity_greater: $popularity) {
      id idMal format status popularity seasonYear genres
      title { english romaji }
      coverImage { large extraLarge }
      tags { name rank }
    }
  }
}"""


def fits(media: dict, terms: list[Term]) -> bool:
    """Whether an AniList title has every theme (it only filters by one well)."""
    genres = set(media.get("genres") or [])
    tags = {t.get("name") for t in media.get("tags") or [] if isinstance(t, dict) and (t.get("rank") or 0) >= MIN_TAG_RANK}
    return all((t.genre and t.genre[2] in genres) or tags & set(t.tags) for t in terms)


async def _anime(cat: Category) -> list[dict] | None:
    """Anime from AniList. None: AniList can't tell (no tag or genre for a
    term, or it's about a TV network)."""
    if cat.networks or any(not (t.genre and t.genre[2]) and not t.tags for t in cat.terms):
        return None
    base: dict[str, Any] = {"formats": {"movie": ["MOVIE"], "series": ["TV", "TV_SHORT", "ONA", "OVA"]}.get(
        cat.anime_only or "", ["TV", "TV_SHORT", "MOVIE", "OVA", "ONA", "SPECIAL"])}
    genre = next((t.genre[2] for t in cat.terms if t.genre and t.genre[2]), None)
    if genre:
        base["genre"] = [genre]
    by_tag = next((t.tags for t in cat.terms if not (t.genre and t.genre[2])), None)
    today = date.today()
    if cat.years:
        base["from"], base["to"] = cat.years[0] * 10000, (cat.years[1] + 1) * 10000
    asks = []
    options = (by_tag or [None])[:3]
    for tag in options:
        v = {**base, **({"tag": [tag], "rank": MIN_TAG_RANK} if tag else {})}
        # One question per tag and page; AniList allows few a minute.
        asks += [{**v, "sort": ["POPULARITY_DESC"], "page": p} for p in ((1, 2) if len(options) == 1 else (1,))]
        if not cat.years:
            recent = today - timedelta(days=540)
            asks.append({**v, "sort": ["START_DATE_DESC"], "page": 1, "popularity": 1000,
                         "from": recent.year * 10000 + recent.month * 100 + recent.day,
                         "to": today.year * 10000 + today.month * 100 + today.day + 1})
    best: dict[int, dict] = {}
    newest: dict[int, dict] = {}
    for v, data in zip(asks, await asyncio.gather(*(_anilist(_ANIME_QUERY, v) for v in asks))):
        for m in (data.get("Page") or {}).get("media") or []:
            if isinstance(m, dict) and m.get("id") and m.get("status") != "NOT_YET_RELEASED" and fits(m, cat.terms):
                (newest if "START_DATE_DESC" in v["sort"] else best).setdefault(m["id"], m)
    # Shows that are about it first (Food Wars! before ONE PIECE for cooking),
    # then ones with some of it; the best known first in each.
    wanted = set(by_tag or [])

    def strong(m: dict) -> bool:
        return not wanted or any(
            t.get("name") in wanted and (t.get("rank") or 0) >= STRONG_TAG_RANK
            for t in m.get("tags") or [] if isinstance(t, dict))

    top = sorted(best.values(), key=lambda m: (not strong(m), -(m.get("popularity") or 0)))[:PER_KIND]
    have = {m["id"] for m in top}
    items = await browse._anime_items(top + [m for i, m in newest.items() if i not in have][:20])
    return one_per_show(items)


def one_per_show(items: list[dict]) -> list[dict]:
    """AniList has every season on its own; a list needs the show once. They
    share one IMDb id, and the best known season comes first."""
    out, seen = [], set()
    for i in items:
        tt = next((a for a in i.get("aliases") or [] if a.startswith("tt")), None)
        if tt and i["type"] != "movie":
            if tt in seen:
                continue
            seen.add(tt)
        out.append(i)
    return out


# ---------------------------------------------------------------- entry

_results: dict[tuple, tuple[float, dict]] = {}


async def find(tmdb_key: str, text: str, kind: str = "all") -> dict:
    """{"movies", "shows", "anime": [items], "matched", "missed", "problem"}.

    kind: "all" (whatever the words say) or one of KINDS. Items look like
    Browse items, so they open, play and track the same way.
    """
    q = " ".join(text.split())[:100]
    ck = (q.lower(), kind, bool(tmdb_key))
    hit = _results.get(ck)
    if hit and time.monotonic() - hit[0] < RESULT_TTL:
        return hit[1]
    out: dict[str, Any] = {"movies": [], "shows": [], "anime": [], "matched": [], "missed": [], "unknown": False, "problem": None}
    if len(q) < 2:
        return out
    problems: list[str] = []
    no_tags = ""
    try:
        tags = await anilist_tags()
    except Exception as e:  # noqa: BLE001
        tags = []
        no_tags = f"Anime couldn't load: {browse.why(e)}"
    cat = await parse(tmdb_key, q, tags)
    if kind in KINDS:
        cat.kinds = [kind]
        if kind != "anime":
            cat.anime_only = None
    if no_tags and "anime" in cat.kinds:
        problems.append(no_tags)
    out["matched"] = [*(n.name for n in cat.networks), *(t.words for t in cat.terms)]
    if cat.language:
        out["matched"].append(cat.language_word)
    if cat.years:
        a, b = cat.years
        out["matched"].append(str(a) if a == b else f"{a}-{b}")
    out["missed"] = cat.missed
    out["unknown"] = cat.unknown
    if cat.unknown and cat.movies_on:
        out["problem"] = f"{cat.movies_on} only works for shows: TMDB doesn't say which network a movie is from"
        return out
    if cat.networks and tmdb_key:
        try:
            for n in cat.networks:
                ids = await networks.numbers(n, lambda path: browse._tmdb(tmdb_key, path))
                if not ids:
                    out["problem"] = f"TMDB doesn't say which shows are from {n.name}"
                    return out
                cat.network_ids += ids
        except Exception as e:  # noqa: BLE001
            out["problem"] = str(e) if isinstance(e, PermissionError) else f"Shows couldn't load: {browse.why(e)}"
            out["failed"] = True
            return out
    if cat.empty:
        out["problem"] = problems[0] if problems else None
        return out

    async def anime() -> list[dict]:
        got = await _anime(cat)
        if got is not None or not tmdb_key:
            return got or []
        # No AniList tag for it (say "heist"): Japanese animation on TMDB.
        parts = await asyncio.gather(*(
            _discover(tmdb_key, cat, k, anime=True)
            for k in ("tv", "movie") if cat.anime_only in (None, "movie" if k == "movie" else "series")))
        return [i for p in parts for i in p]

    async def nothing() -> list[dict]:
        return []

    got = await asyncio.gather(
        _discover(tmdb_key, cat, "movie") if "movies" in cat.kinds and tmdb_key else nothing(),
        _discover(tmdb_key, cat, "tv") if "shows" in cat.kinds and tmdb_key else nothing(),
        # A language other than Japanese can't be anime.
        anime() if "anime" in cat.kinds and cat.language in (None, "ja") else nothing(),
        return_exceptions=True,
    )
    for name, g in zip(KINDS, got):
        if isinstance(g, BaseException):
            problems.append(str(g) if isinstance(g, PermissionError) else f"{name.capitalize()} couldn't load: {browse.why(g)}")
        else:
            out[name] = [{**i, "kind": name} for i in g]
    for name in KINDS:
        # Japanese animation is left to the Anime results when there are any.
        if name != "anime" and out["anime"]:
            out[name] = [i for i in out[name] if not i.get("jp_animation")]
        for i in out[name]:
            i.pop("jp_animation", None)
    if not tmdb_key and {"movies", "shows"} & set(cat.kinds):
        out["problem"] = "Add your TMDB key (Settings > Connected services) to find movies and shows"
    if problems:
        out["problem"] = "; ".join(problems)[:200]
        out["failed"] = True
    else:
        if len(_results) > 200:
            _results.clear()
        _results[ck] = (time.monotonic(), out)
    return out
