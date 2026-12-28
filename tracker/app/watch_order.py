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

from collections.abc import Awaitable, Callable, Iterable
from dataclasses import dataclass, field
from datetime import date, timedelta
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
                # Joined to this one, but it has a place of its own.
                if x in entries or hangs.get(x, ("",))[0] in ("ALTERNATIVE", "SPIN_OFF"):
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
    # each, however many seasons it has (those have a watch order of their own).
    groups: dict[str, list[tuple[int, set[int]]]] = {"SPIN_OFF": [], "ALTERNATIVE": [], "CONTAINS": [], "PARENT": []}
    rest = [(o, kind) for o, (kind, _) in hangs.items() if o not in entries and kind in groups]
    await g.need(x for o, _ in rest if not t[o].is_series for k, x in t[o].links if k in ("PREQUEL", "SEQUEL"))
    for o, kind in sorted(rest, key=lambda x: (x[0] != start, t[x[0]].when)):
        near = {o, *(x for k, x in t[o].links if k in ("PREQUEL", "SEQUEL"))}
        same = next((c for _, c in groups[kind] if c & near), None)
        if same is not None:
            same |= near
            continue
        i = hangs[o][1]
        if kind == "PARENT" and not g.kinds(o, i) & {"SIDE_STORY", "SPIN_OFF", *_RECAP}:
            continue  # AniList's "other": nothing to do with the story
        if kind != "PARENT" and t[o].is_short:
            entries[o] = Entry(t[o], "short", [f"Extra for {t[i].name}"])
            continue
        groups[kind].append((o, near))
        # Shown as its first season, when it's more than this one title.
        shown = o
        if o != start and not t[o].is_series:
            shown = min((x for x in near if x in t and x not in main and x not in entries and t[x].format == "TV"),
                        key=lambda x: t[x].when, default=o)
        own = len(near) > 1
        if kind == "PARENT":
            entries[shown] = Entry(t[shown], "origin", ["The series this one comes from"], own_order=True)
        elif kind == "SPIN_OFF":
            entries[shown] = Entry(t[shown], "spinoff", [f"Spin-off of {t[i].name}"], own_order=own)
        else:
            entries[shown] = Entry(t[shown], "version", [f"Another version of {t[i].name}"], own_order=own)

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
    twins = {i: {o for o in ids if "ALTERNATIVE" in g.kinds(i, o) | g.kinds(o, i)} for i in ids}
    ready = {i for i in ids if before[i] == 0}
    order: list[int] = []
    unsettled = False
    base: int | None = None  # the last title that isn't another version of one before it
    in_twin = False
    while ready or len(order) < len(ids):
        last = order[-1] if order else None
        # Another version of what just came goes right after it, with what
        # follows only from that version.
        pick = [o for o in ready if in_twin and "SEQUEL" in g.kinds(last, o)] if last is not None else []
        pick = pick or [o for o in ready if base is not None and o in twins[base]] or list(ready)
        i = min(pick, key=lambda x: t[x].when)
        ready.discard(i)
        order.append(i)
        for o in after[i]:
            before[o] -= 1
            if before[o] == 0:
                ready.add(o)
        twin = any(o in twins[i] for o in order[:-1])
        settled = last is None or twin or any(i in after[x] for x in (last, base) if x is not None)
        if not settled and last is not None:
            unsettled = True
            entries[i].story_note = (
                f"The links between this and {t[last].name} go in a circle, so it's placed by release"
                if i in later[last] else f"Not clear if this comes before or after {t[last].name}, so it's placed by release")
        if twin or (in_twin and last is not None and i in after[last] and not (base is not None and i in after[base])):
            in_twin = True
        else:
            base, in_twin = i, False

    # Side stories go after the part of the story that was out when they
    # were made (from their own part on), so they don't give anything away.
    slots: dict[int | None, list[int]] = {}
    early: dict[int, list[int]] = {}
    for x in sorted((x for x in parent if entries[x].role == "side"), key=lambda x: t[x].when):
        p = parent[x]
        if p not in after:  # hangs from a recap, or a side story's own side
            p = next((o for o in order if t[o].when <= t[x].when), order[0] if order else None)
        if p is not None and t[x].when < t[p].when:
            early.setdefault(p, []).append(x)  # a pilot
            continue
        spot = p
        for i in order[order.index(p) + 1:] if p is not None else ():
            if i not in after[p] or not t[p].when <= t[i].when <= t[x].when:
                break
            spot = i
        slots.setdefault(spot, []).append(x)
    out = list(slots.get(None, []))
    for i in order:
        out += [*early.get(i, []), i, *slots.get(i, [])]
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
        twin = min((o for k, o in g.links(i, "ALTERNATIVE") if o in entries and entries[o].role in ("main", "side")
                    and t[o].when < t[i].when), key=lambda o: t[o].when, default=None)
        if twin is not None:
            e.notes.append(f"Another version of {t[twin].name}")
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
    """Where an entry sits in the show IMDb lists: which of its episodes, by
    (season, episode)."""
    whole: bool = False  # the show is only this
    first: tuple[int, int] | None = None
    last: tuple[int, int] | None = None  # None: until the end of what's out
    count: int | None = None  # how many there are, where it's not AniList's count


def shows_to_ask(titles: dict[int, Title], ids: dict[int, Ids]) -> list[str]:
    """IMDb shows that are more than one entry: their episode lists say
    which episodes are whose."""
    return sorted({x.imdb for i, x in ids.items() if x.imdb and len(_sharing(x.imdb, titles, ids)) > 1})


def _sharing(imdb: str, titles: dict[int, Title], ids: dict[int, Ids]) -> list[int]:
    """The seasons (not the specials and movies) under one IMDb id."""
    return sorted((i for i, x in ids.items() if x.imdb == imdb and i in titles and titles[i].format != "MOVIE"
                   and (titles[i].is_series or any(n > 0 for n in x.seasons))), key=lambda i: titles[i].when)


def by_dates(videos: list[dict], mine: list[Title]) -> dict[int, Place]:
    """Which episodes of a show are which AniList season, by when they aired.
    Season numbers differ from site to site; dates don't. Only what fits:
    about as many episodes as AniList counts (a site may leave out a recap or
    list a double episode once), in one unbroken run."""
    eps = []
    for v in videos:
        s, e = v.get("season"), v.get("episode", v.get("number"))
        try:
            day = date.fromisoformat(str(v.get("released") or v.get("firstAired") or "")[:10])
        except ValueError:
            continue
        if isinstance(s, int) and isinstance(e, int) and s > 0:
            eps.append(((s, e), day))
    eps.sort()
    starts: list[tuple[date, Title]] = []
    for t in mine:
        y, m, d = t.date
        if y and m and d:  # one that isn't out yet still ends the one before
            starts.append((date(y, m, d) - timedelta(days=3), t))
        elif t.out:
            return {}
    out: dict[int, Place] = {}
    for n, (begin, t) in enumerate(starts):
        end = starts[n + 1][0] if n + 1 < len(starts) else date.max
        run = [at for at, (_, day) in enumerate(eps) if begin <= day < end]
        if not run or run != list(range(run[0], run[-1] + 1)):
            continue
        off = abs((t.episodes or 0) - len(run))
        if t.status == "FINISHED" and (off == 0 or (off <= 3 and len(run) >= 10)):
            out[t.id] = Place(first=eps[run[0]][0], last=eps[run[-1]][0], count=len(run))
        elif t.status == "RELEASING" and not any(o.out for _, o in starts[n + 1:]):
            out[t.id] = Place(first=eps[run[0]][0])
    return out


def places(titles: dict[int, Title], ids: dict[int, Ids], videos: dict[str, list[dict]]) -> dict[int, Place]:
    """Where each entry sits in its IMDb show. Left out when it can't be told
    for sure (or isn't on IMDb). videos: IMDb id -> the show's episodes, for
    shows_to_ask."""
    out: dict[int, Place] = {}
    for imdb in {x.imdb for x in ids.values() if x.imdb}:
        same = [i for i, x in ids.items() if x.imdb == imdb and i in titles]
        if len(same) == 1:
            out[same[0]] = Place(whole=True)
            continue
        regular = _sharing(imdb, titles, ids)
        if len(regular) == 1:
            out[regular[0]] = Place(whole=True)
            continue
        if videos.get(imdb):
            out.update(by_dates(videos[imdb], [titles[i] for i in regular]))
            continue
        # No episode list: the season numbers, if everyone agrees on them.
        if any(len(ids[i].seasons) != 1 for i in regular):
            continue
        used: dict[int, int | None] = {}  # season -> episodes taken so far
        for i in regular:
            season, n = next(iter(ids[i].seasons)), titles[i].episodes
            before = used.get(season, 0)
            if season < 1 or before is None:
                continue
            split = sum(season in ids[o].seasons for o in regular) > 1
            if not split or n:
                out[i] = Place(first=(season, before + 1), last=(season, before + n) if split and n else (season, 9999))
            used[season] = before + n if n else None
    return out


def seen(me: Title, mine: Ids, spot: Place | None, rows: Iterable[tuple[str, str, int | None, int | None]]) -> dict[str, Any]:
    """How much of an entry you've watched.

    rows: (meta_id, video_id, season, episode) from your history.
    {"seen": n, "total": n or None, "done": bool, "known": bool}. known is
    False when the show's own page has episodes watched but it can't be told
    which entry they belong to.
    """
    eps: set[tuple[int, int]] = set()
    whole_title = unclear = on_show = False
    for meta_id, _, season, episode in rows:
        if meta_id in mine.own:
            if me.format == "MOVIE" or episode is None:
                whole_title = True
            elif season is None or season == 1 or season in mine.seasons:
                eps.add((0, episode))
        elif mine.imdb and meta_id == mine.imdb:
            if spot is None:
                unclear = True
            elif me.format == "MOVIE" or episode is None:
                whole_title = whole_title or spot.whole
            elif spot.whole:
                if season is None or season > 0:
                    eps.add((season or 1, episode))
            else:
                at = (1 if season is None else season, episode)
                if spot.first and spot.first <= at and (spot.last is None or at <= spot.last):
                    eps.add(at)
                    on_show = True
    total = 1 if me.format == "MOVIE" else spot.count if on_show and spot and spot.count else me.episodes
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
