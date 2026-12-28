"""The watch order of an anime series, worked out from AniList's links.

AniList lists every season, movie and OVA as its own title and links them:
prequel / sequel for the story itself, side story, summary (recaps), spin-off
and alternative (other versions). This module follows those links and sorts
what it finds. It asks nobody itself: `collect` is given a function that
fetches titles, so all of it can be tested without the internet
(franchise.py does the asking).

Two orders come out:

- release: the order things came out. Dates are facts, so this is the default.
- story: along the prequel / sequel links. Only given when it differs. Where
  the links don't settle what comes first, the entry says so.
"""

from __future__ import annotations

import heapq
from collections.abc import Awaitable, Callable, Iterable
from dataclasses import dataclass, field
from typing import Any

MAX_TITLES = 220  # a runaway franchise stops here (and the page says so)
MAX_ROUNDS = 30

_SERIES = ("TV", "TV_SHORT", "ONA")
_RECAP = ("SUMMARY", "COMPILATION")
_FOLLOWED = ("PREQUEL", "SEQUEL", "PARENT", "SIDE_STORY", "SUMMARY", "ALTERNATIVE", "SPIN_OFF", "COMPILATION", "CONTAINS")
FORMATS = {"TV": "Season", "TV_SHORT": "Short series", "ONA": "Web series", "MOVIE": "Movie", "OVA": "OVA", "SPECIAL": "Special"}

Fetch = Callable[[list[int]], Awaitable[dict[int, "Title"]]]


@dataclass
class Title:
    id: int
    name: str
    format: str = "TV"
    status: str = "FINISHED"
    mal: int | None = None
    episodes: int | None = None
    aired: int | None = None  # episodes out so far, while it's running
    minutes: int | None = None  # per episode
    date: tuple[int | None, int | None, int | None] = (None, None, None)
    poster: str | None = None
    genres: list[str] = field(default_factory=list)
    links: list[tuple[str, int]] = field(default_factory=list)  # (kind, other title): "other is a <kind> of this"

    @property
    def is_series(self) -> bool:
        return self.format in _SERIES

    @property
    def out(self) -> bool:
        return self.status not in ("NOT_YET_RELEASED", "CANCELLED")

    @property
    def when(self) -> tuple[int, int, int, int]:
        """Sorts by release; what isn't out or dated goes last."""
        y, m, d = self.date
        return (y or 9999, m or 13, d or 32, self.id)

    @property
    def is_short(self) -> bool:
        """A few minutes of extras, not something to plan an evening around."""
        if self.format == "MOVIE" or self.minutes is None:
            return False
        return self.minutes < 15 and self.minutes * (self.episodes or 1) < 30


def title_from(m: dict) -> Title | None:
    """An AniList answer as a Title; None for what's never listed."""
    if not isinstance(m, dict) or not isinstance(m.get("id"), int) or m.get("isAdult"):
        return None
    if m.get("format") == "MUSIC" or m.get("status") == "CANCELLED":
        return None
    names = m.get("title") or {}
    sd = m.get("startDate") or {}
    cover = m.get("coverImage") or {}
    upcoming = (m.get("nextAiringEpisode") or {}).get("episode")
    links = []
    for e in (m.get("relations") or {}).get("edges") or []:
        node = (e or {}).get("node") or {}
        if (e.get("relationType") in _FOLLOWED and isinstance(node.get("id"), int)
                and node.get("type", "ANIME") == "ANIME" and node.get("format") != "MUSIC"):
            links.append((e["relationType"], node["id"]))
    return Title(
        id=m["id"], name=names.get("english") or names.get("romaji") or "Untitled",
        format=m.get("format") or "TV", status=m.get("status") or "FINISHED", mal=m.get("idMal"),
        episodes=m.get("episodes"), aired=upcoming - 1 if isinstance(upcoming, int) else None,
        minutes=m.get("duration"), date=(sd.get("year"), sd.get("month"), sd.get("day")),
        poster=cover.get("extraLarge") or cover.get("large"), genres=list(m.get("genres") or []), links=links,
    )


@dataclass
class Entry:
    title: Title
    role: str  # main / side / recap / short / spinoff / version / origin
    notes: list[str] = field(default_factory=list)
    story_note: str | None = None  # why its place in story order isn't certain
    own_order: bool = False  # a series of its own, with its own watch order


@dataclass
class Order:
    name: str
    entries: dict[int, Entry]
    release: list[int]
    story: list[int] | None  # only when it differs from release
    recaps: list[int]
    shorts: list[int]
    spinoffs: list[int]
    versions: list[int]
    origins: list[int]
    unsettled: bool = False  # the links leave some of the story order open
    cut: bool = False  # there was more than MAX_TITLES


class _Graph:
    def __init__(self, fetch: Fetch):
        self._fetch = fetch
        self.titles: dict[int, Title] = {}
        self._gone: set[int] = set()  # not listed: adult, cancelled, deleted
        self._rounds = 0
        self.cut = False

    async def need(self, ids: Iterable[int]) -> None:
        todo = sorted({i for i in ids if i not in self.titles and i not in self._gone})
        if not todo:
            return
        if self._rounds >= MAX_ROUNDS or len(self.titles) + len(todo) > MAX_TITLES:
            self.cut = True
            return
        self._rounds += 1
        got = await self._fetch(todo)
        self.titles.update(got)
        self._gone.update(i for i in todo if i not in got)

    def links(self, id_: int, *kinds: str) -> list[tuple[str, int]]:
        t = self.titles.get(id_)
        return [(k, o) for k, o in (t.links if t else []) if (not kinds or k in kinds) and o in self.titles and o != id_]

    def kinds(self, a: int, b: int) -> set[str]:
        """What b is to a ("SEQUEL", ...)."""
        return {k for k, o in self.links(a) if o == b}

    async def chain(self, seed: int, known: set[int] | None = None) -> set[int]:
        """Everything joined to a title by prequel / sequel links."""
        await self.need([seed])
        if seed not in self.titles:
            return set()
        chain, edge = {seed}, [seed]
        while edge:
            await self.need(o for i in edge for k, o in self.titles[i].links if k in ("PREQUEL", "SEQUEL"))
            edge = [o for o in dict.fromkeys(o for i in edge for _, o in self.links(i, "PREQUEL", "SEQUEL"))
                    if o not in chain and o not in (known or ())]
            chain.update(edge)
        return chain

    def is_recap(self, id_: int, of: Iterable[int]) -> int | None:
        """The title (one of [of]) this is a recap of."""
        for o in sorted(of, key=lambda x: self.titles[x].when):
            if o != id_ and (self.kinds(o, id_) & set(_RECAP) or "CONTAINS" in self.kinds(id_, o)):
                return o
        return None

    def own_series(self, chain: set[int], spinoff: bool) -> bool:
        """Big enough to be a series of its own (A Certain Scientific
        Railgun), not an extra of the one it hangs from."""
        n = sum(self.titles[i].is_series and not self.titles[i].is_short for i in chain)
        return n >= 2 or (spinoff and n >= 1)

    async def home(self, start: int) -> list[set[int]]:
        """The story the title belongs to, last; before it the smaller
        ones it was reached through (an OVA's own chain, ...)."""
        homes = [await self.chain(start)]
        while len(homes) < 5:
            here = homes[-1]
            parents: list[tuple[int, bool]] = []
            await self.need(o for i in here for k, o in self.titles[i].links if k in ("PARENT", "CONTAINS"))
            for i in sorted(here, key=lambda x: self.titles[x].when):
                for k, p in self.links(i, "PARENT", "CONTAINS"):
                    kinds = self.kinds(p, i)
                    if p not in here and (k == "CONTAINS" or kinds & {"SIDE_STORY", "SPIN_OFF", *_RECAP}):
                        parents.append((p, "SPIN_OFF" in kinds))
            if not parents or self.own_series(here, all(s for _, s in parents)):
                break
            up = await self.chain(parents[0][0])
            if not up or any(up & h for h in homes):
                break
            homes.append(up)
        return homes


async def collect(fetch: Fetch, start: int) -> Order | None:
    """Follows the links from one title. None if AniList doesn't list it."""
    g = _Graph(fetch)
    homes = await g.home(start)
    if not homes[0]:
        return None
    order = None
    for main in reversed(homes):
        order = await _build(g, main, start)
        if start in order.entries:
            break
    return order


async def _build(g: _Graph, main: set[int], start: int) -> Order:
    t = g.titles
    # What hangs from the story, by its strongest link.
    await g.need(o for i in main for k, o in t[i].links)
    rank = {k: n for n, k in enumerate((*_RECAP, "SIDE_STORY", "SPIN_OFF", "ALTERNATIVE", "CONTAINS", "PARENT"))}
    hangs: dict[int, tuple[str, int]] = {}
    for i in sorted(main, key=lambda x: t[x].when):
        for k, o in g.links(i):
            if k in rank and o not in main and (o not in hangs or rank[k] < rank[hangs[o][0]]):
                hangs[o] = (k, i)

    entries: dict[int, Entry] = {}
    after_recap: dict[int, int] = {}  # sequel to a recap -> that recap
    parent: dict[int, int] = {}

    for i in main:
        of = g.is_recap(i, main)
        side = next((o for o in sorted(main, key=lambda x: t[x].when)
                     if "SIDE_STORY" in g.kinds(o, i)), None) if not t[i].is_series else None
        if of is not None:
            entries[i] = Entry(t[i], "recap", [f"Recap of {t[of].name}"])
        elif side is not None:
            entries[i] = Entry(t[i], "side", [f"Side story to {t[side].name}"])
        else:
            entries[i] = Entry(t[i], "main")
    story_ids = {i for i in main if entries[i].role != "recap"}

    for o, (kind, i) in sorted(hangs.items(), key=lambda x: t[x[0]].when):
        if o in entries:
            continue
        if kind in ("SIDE_STORY", *_RECAP):
            chain = await g.chain(o, known=main)
            if g.own_series(chain, False):
                first = min((x for x in chain if t[x].is_series), key=lambda x: t[x].when)
                shown = start if start in chain else first
                role = "spinoff" if kind == "SIDE_STORY" else "version"
                for x in chain:
                    if x == shown:
                        entries[x] = Entry(t[x], role, [f"Side story to {t[i].name}" if role == "spinoff"
                                                        else f"Shorter version of {t[i].name}"], own_order=True)
                continue
            for x in sorted(chain, key=lambda y: t[y].when):
                if x in entries:
                    continue
                of = g.is_recap(x, [*main, *chain])
                if of is not None:
                    entries[x] = Entry(t[x], "recap", [f"Recap of {t[of].name}"])
                    continue
                hung = hangs.get(x, (None, i))[1]
                parent[x] = hung
                recap = next((y for k, y in g.links(x, "PREQUEL") if g.is_recap(y, main) is not None), None)
                if recap is not None:
                    after_recap[x] = recap
                    entries[x] = Entry(t[x], "side", [f"Follows on from the recap {t[recap].name}"])
                elif t[x].is_short:
                    entries[x] = Entry(t[x], "short", [f"Extra for {t[hung].name}"])
                else:
                    entries[x] = Entry(t[x], "side", [f"Side story to {t[hung].name}"])

    # Spin-offs, other versions, and what this one comes from: one card for
    # each, however many seasons it has (they have a watch order of their own).
    groups: dict[str, list[int]] = {"SPIN_OFF": [], "ALTERNATIVE": [], "CONTAINS": [], "PARENT": []}
    for o, (kind, _) in sorted(hangs.items(), key=lambda x: (x[0] != start, t[x[0]].when)):
        if o in entries or kind not in groups:
            continue
        if any(g.kinds(o, x) & {"PREQUEL", "SEQUEL"} or g.kinds(x, o) & {"PREQUEL", "SEQUEL"} for x in groups[kind]):
            continue
        groups[kind].append(o)
        i = hangs[o][1]
        own = any(k in ("PREQUEL", "SEQUEL") for k, _ in t[o].links)
        if kind == "PARENT":
            if not g.kinds(o, i) & {"SIDE_STORY", "SPIN_OFF", *_RECAP}:
                continue  # AniList's "other": nothing to do with the story
            entries[o] = Entry(t[o], "origin", ["The series this one comes from"], own_order=True)
        elif kind == "SPIN_OFF":
            entries[o] = Entry(t[o], "spinoff", [f"Spin-off of {t[i].name}"], own_order=own)
        else:
            entries[o] = Entry(t[o], "version", [f"Another version of {t[i].name}"], own_order=own)

    line = [i for i, e in entries.items() if e.role in ("main", "side")]
    release = sorted(line, key=lambda i: t[i].when)
    story, unsettled = _story(g, entries, story_ids, parent)
    _explain(g, entries, story_ids, release)

    def of_role(role: str) -> list[int]:
        return sorted((i for i, e in entries.items() if e.role == role), key=lambda i: t[i].when)

    named = [i for i in release if t[i].format == "TV"] or release or list(entries)
    return Order(
        name=t[named[0]].name, entries=entries, release=release, story=story if story != release else None,
        recaps=of_role("recap"), shorts=of_role("short"), spinoffs=of_role("spinoff"),
        versions=of_role("version"), origins=of_role("origin"), unsettled=unsettled, cut=g.cut,
    )


def _story(g: _Graph, entries: dict[int, Entry], ids: set[int], parent: dict[int, int]) -> tuple[list[int], bool]:
    """Along the prequel / sequel links; where they leave it open, by release."""
    t = g.titles
    after: dict[int, set[int]] = {i: set() for i in ids}  # i -> what follows it
    # A recap in the chain stands aside, but what it joins stays joined.
    chain = {i for i in entries if i in ids or entries[i].role == "recap"}
    direct: dict[int, set[int]] = {i: set() for i in chain}
    for i in chain:
        for k, o in g.links(i, "PREQUEL", "SEQUEL"):
            if o in chain:
                a, b = (i, o) if k == "SEQUEL" else (o, i)
                direct[a].add(b)

    def reach(i: int) -> set[int]:
        seen: set[int] = set()
        todo = list(direct[i])
        while todo:
            x = todo.pop()
            if x not in seen:
                seen.add(x)
                todo.extend(direct[x])
        return seen

    later = {i: reach(i) for i in chain}
    for i in ids:
        after[i] = {o for o in later[i] if o in ids and i not in later[o]}  # links in a circle settle nothing
    before = {i: sum(i in after[o] for o in ids) for i in ids}
    ready = [(t[i].when, i) for i in ids if before[i] == 0]
    heapq.heapify(ready)
    order: list[int] = []
    while ready:
        _, i = heapq.heappop(ready)
        order.append(i)
        for o in after[i]:
            before[o] -= 1
            if before[o] == 0:
                heapq.heappush(ready, (t[o].when, o))

    unsettled = False
    for a, b in zip(order, order[1:]):
        if b in after[a]:
            continue
        unsettled = True
        entries[b].story_note = (
            f"The links between this and {t[a].name} go in a circle, so it's placed by release"
            if b in later[a] else f"Not clear if this comes before or after {t[a].name}, so it's placed by release")

    # Side stories go after the part of the story that was out when they
    # were made (from their own part on), so they don't give anything away.
    slots: dict[int | None, list[int]] = {}
    for x in sorted((x for x in parent if entries[x].role == "side"), key=lambda x: t[x].when):
        p = parent[x]
        if p not in after:  # hangs from a recap, or a side story's own side
            p = next((o for o in order if t[o].when <= t[x].when), order[0] if order else None)
        spot = p
        for i in order:
            if p is not None and (i == p or i in after[p]) and t[i].when <= t[x].when:
                spot = i
        slots.setdefault(spot, []).append(x)
    out = list(slots.get(None, []))
    for i in order:
        out.append(i)
        out.extend(slots.get(i, []))
    return out, unsettled


def _explain(g: _Graph, entries: dict[int, Entry], ids: set[int], release: list[int]) -> None:
    """Notes on what the release order alone doesn't show."""
    t = g.titles
    for i in release:
        e = entries[i]
        if i in ids:
            nexts = [o for k, o in g.links(i, "SEQUEL") if o in ids and t[o].out and t[o].when < t[i].when
                     and "SEQUEL" not in g.kinds(o, i)]
            if nexts:
                e.notes.append(f"Set before {t[min(nexts, key=lambda o: t[o].when)].name}, but made later")
        twin = next((o for k, o in g.links(i, "ALTERNATIVE") if o in entries and entries[o].role in ("main", "side")
                     and t[o].when < t[i].when), None)
        if twin is not None:
            e.notes.append(f"Tells the same story as {t[twin].name}, so one of the two is enough")
        y, m, _ = t[i].date
        if y is None:
            e.notes.append("No release date yet, so it's listed last")
        elif m is None and any(o != i and t[o].date[0] == y for o in release):
            e.notes.append(f"Only the year is known, so its place within {y} may be off")


# ---------------------------------------------------------------- what you've seen

@dataclass
class Ids:
    """One entry's ids, and where IMDb style numbering puts it."""
    own: list[str]  # mal: / kitsu: / anilist: / anidb:
    imdb: str | None = None
    seasons: set[int] = field(default_factory=set)  # TMDB's and TheTVDB's season numbers for it


@dataclass
class Place:
    """Where an entry sits in the show IMDb lists: its season and episodes."""
    whole: bool = False  # the show is only this
    season: int | None = None
    first: int = 1
    last: int | None = None


def place(id_: int, titles: dict[int, Title], ids: dict[int, Ids]) -> Place | None:
    """None when it can't be told for sure (or it isn't on IMDb)."""
    me, mine = titles[id_], ids.get(id_)
    if mine is None or not mine.imdb:
        return None
    same = [i for i, x in ids.items() if x.imdb == mine.imdb and i in titles]
    if me.format == "MOVIE":
        return Place(whole=True) if len(same) == 1 else None
    regular = [i for i in same if titles[i].is_series]
    if regular == [id_] or same == [id_]:
        return Place(whole=True)
    if len(mine.seasons) != 1:
        return None  # not known, or the two sites number it differently
    season = next(iter(mine.seasons))
    if season < 1:
        return None
    sharing = [i for i in same if season in ids[i].seasons]
    if any(len(ids[i].seasons) != 1 for i in sharing):
        return None
    sharing.sort(key=lambda i: titles[i].when)
    first = 1
    for i in sharing:
        n = titles[i].episodes
        if i == id_:
            return Place(season=season, first=first,
                         last=first + n - 1 if n and len(sharing) > 1 and i != sharing[-1] else None)
        if not n:
            return None
        first += n
    return None


def seen(me: Title, mine: Ids, spot: Place | None, rows: Iterable[tuple[str, str, int | None, int | None]]) -> dict[str, Any]:
    """How much of an entry you've watched.

    rows: (meta_id, video_id, season, episode) from your history.
    {"seen": n, "total": n or None, "done": bool, "known": bool}. known is
    False when the show's own page has episodes watched but it can't be told
    which entry they belong to.
    """
    eps: set[tuple[int, int]] = set()
    whole_title = unclear = False
    for meta_id, video_id, season, episode in rows:
        if meta_id in mine.own:
            if me.format == "MOVIE" or episode is None:
                whole_title = True
            elif season is None or season == 1 or season in mine.seasons:
                eps.add((1, episode))
        elif mine.imdb and meta_id == mine.imdb:
            if spot is None:
                unclear = True
            elif me.format == "MOVIE" or episode is None:
                whole_title = True
            elif spot.whole:
                if season is None or season > 0:
                    eps.add((season or 1, episode))
            elif season == spot.season and episode >= spot.first and (spot.last is None or episode <= spot.last):
                eps.add((1, episode - spot.first + 1))
    total = 1 if me.format == "MOVIE" else me.episodes
    n = 1 if whole_title else len(eps)
    done = (whole_title and total in (None, 1)) or bool(total and n >= total and me.status == "FINISHED")
    return {"seen": min(n, total) if total else n, "total": total, "done": done, "known": not (unclear and n == 0)}


def open_ids(mine: Ids, spot: Place | None, style: str, used: set[str]) -> list[str]:
    """Its ids to look up in your addons, best first: one you already have
    history or a library entry under, then the kind of id you came from."""
    out = [i for i in mine.own if i in used]
    imdb = [mine.imdb] if mine.imdb and spot is not None else []
    if style == "tt":
        out += imdb
    out += [i for i in mine.own if i.startswith(style)]
    out += [i for i in imdb if i in used] + mine.own + imdb
    return list(dict.fromkeys(out))
