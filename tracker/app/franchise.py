"""Fetches what a watch order needs (see watch_order.py) and puts the page
together: AniList for the titles and their links, arm.haglund.dev for their
other ids, and your history for what you've already watched.
"""

from __future__ import annotations

import asyncio
import re
import time
from typing import Any

import httpx

from . import brain, watch_order
from .watch_order import Ids, Order, Title

TTL = 24 * 3600
_SOURCES = {"kitsu": "kitsu", "mal": "myanimelist", "anilist": "anilist", "anidb": "anidb"}
_OWN = re.compile(r"^(kitsu|mal|anilist|anidb):(\d+)")
_IMDB = re.compile(r"^tt\d+")

_QUERY = """
query ($ids: [Int]) {
  Page(perPage: 50) { media(id_in: $ids, type: ANIME) {
    id idMal format status episodes duration isAdult genres
    title { english romaji }
    startDate { year month day }
    nextAiringEpisode { episode }
    coverImage { large extraLarge }
    relations { edges { relationType(version: 2) node { id type format } } }
  } }
}"""

_titles: dict[int, tuple[float, Title | None]] = {}
_orders: dict[int, tuple[float, Order]] = {}
_starts: dict[str, tuple[float, list[dict]]] = {}  # meta id -> the anime it stands for
_shows: dict[str, tuple[float, list[dict]]] = {}  # IMDb id -> its anime, with season numbers
_ids: dict[int, tuple[float, dict]] = {}  # AniList id -> its other ids
# One at a time: AniList only takes so many questions a minute, and two pages
# of the same series would ask the same ones.
_lock = asyncio.Lock()


def why(e: BaseException) -> str:
    """A problem in words (never the link)."""
    if isinstance(e, httpx.HTTPStatusError):
        site = "AniList" if "anilist" in e.request.url.host else "The anime id list"
        code = e.response.status_code
        return f"{site} is busy, try again in a minute" if code == 429 else f"{site} had a problem ({code})"
    if isinstance(e, httpx.TimeoutException):
        return "it took too long to answer"
    if isinstance(e, httpx.HTTPError):
        return "couldn't connect"
    return str(e)


def _fresh(hit: tuple[float, Any] | None) -> bool:
    return hit is not None and time.monotonic() - hit[0] < TTL


async def fetch(ids: list[int]) -> dict[int, Title]:
    """Titles by AniList id; the ones it doesn't list are left out."""
    todo = [i for i in ids if not _fresh(_titles.get(i))]
    for n in range(0, len(todo), 50):
        part = todo[n:n + 50]
        r = await brain.client().post("https://graphql.anilist.co", timeout=20,
                                      json={"query": _QUERY, "variables": {"ids": part}})
        r.raise_for_status()
        media = ((r.json().get("data") or {}).get("Page") or {}).get("media")
        if media is None:
            raise RuntimeError("AniList gave no answer")
        got = {t.id: t for t in map(watch_order.title_from, media) if t}
        for i in part:
            _titles[i] = (time.monotonic(), got.get(i))
    return {i: t for i in ids if (t := _titles[i][1])}


async def _arm(path: str, params: dict[str, str]) -> Any:
    r = await brain.client().get(f"https://arm.haglund.dev/api/v2/{path}", params=params, timeout=20)
    if r.status_code in (400, 404):
        return None  # not an id it knows
    r.raise_for_status()
    return r.json()


async def _show(imdb: str) -> list[dict]:
    """The anime an IMDb title covers: [{anilist, seasons}]; [] if none."""
    if not _fresh(_shows.get(imdb)):
        data = await _arm("imdb", {"id": imdb, "include": "anilist,themoviedb-season,thetvdb-season"})
        out = []
        for e in data if isinstance(data, list) else []:
            if isinstance(e, dict) and isinstance(e.get("anilist"), int):
                out.append({"anilist": e["anilist"], "seasons": {
                    e[k] for k in ("themoviedb-season", "thetvdb-season") if isinstance(e.get(k), int)}})
        _shows[imdb] = (time.monotonic(), out)
    return _shows[imdb][1]


async def _anime_for(meta_id: str, imdb: str | None) -> list[dict]:
    """The anime a title in the app stands for. An IMDb id is a whole show,
    so it can be several."""
    m = _OWN.match(meta_id)
    if m:
        source, raw = m.groups()
        if source == "anilist":
            return [{"anilist": int(raw), "seasons": set()}]
        if not _fresh(_starts.get(meta_id)):
            data = await _arm("ids", {"source": _SOURCES[source], "id": raw})
            al = data.get("anilist") if isinstance(data, dict) else None
            _starts[meta_id] = (time.monotonic(), [{"anilist": al, "seasons": set()}] if isinstance(al, int) else [])
        return _starts[meta_id][1]
    m = _IMDB.match(meta_id) or _IMDB.match(imdb or "")
    return await _show(m.group(0)) if m else []


def _first(anime: list[dict], titles: dict[int, Title], type_: str) -> int | None:
    """Where to start from: the movie itself, or a show's first season."""
    known = [titles[a["anilist"]] for a in anime if a["anilist"] in titles]
    if not known:
        return None
    fits = [t for t in known if (t.format == "MOVIE") == (type_ == "movie")]
    if type_ != "movie":
        fits = [t for t in known if t.format == "TV"] or fits
    return min(fits or known, key=lambda t: t.when).id


async def available(meta_id: str, imdb: str | None, type_: str) -> bool:
    """Whether there's more than one title to put in order. Asks AniList at
    most once, so title pages can check as they open."""
    anime = await _anime_for(meta_id, imdb)
    if not anime:
        return False
    if len({a["anilist"] for a in anime}) > 1:
        return True
    async with _lock:
        titles = await fetch([anime[0]["anilist"]])
        t = titles.get(anime[0]["anilist"])
        return bool(t and t.links and await fetch(sorted({o for _, o in t.links})[:50]))


async def order_for(meta_id: str, imdb: str | None, type_: str) -> tuple[int, Order] | None:
    """(the title opened, its series in order); None if it isn't an anime."""
    anime = await _anime_for(meta_id, imdb)
    if not anime:
        return None
    async with _lock:
        titles = await fetch(sorted({a["anilist"] for a in anime}))
        start = _first(anime, titles, type_)
        if start is None:
            return None
        if not _fresh(_orders.get(start)):
            order = await watch_order.collect(fetch, start)
            if order is None:
                return None
            _orders[start] = (time.monotonic(), order)
        return start, _orders[start][1]


async def ids_for(order: Order) -> dict[int, Ids]:
    """Every entry's ids. One that can't be looked up now keeps its AniList
    and MAL ids."""
    sem = asyncio.Semaphore(10)

    async def one(id_: int) -> None:
        if _fresh(_ids.get(id_)):
            return
        async with sem:
            try:
                data = await _arm("ids", {"source": "anilist", "id": str(id_)})
            except Exception:  # noqa: BLE001
                return
        _ids[id_] = (time.monotonic(), data if isinstance(data, dict) else {})

    await asyncio.gather(*(one(i) for i in order.entries))
    out: dict[int, Ids] = {}
    for i, e in order.entries.items():
        data = _ids[i][1] if i in _ids else {}
        mal = e.title.mal or data.get("myanimelist")
        own = [f"mal:{mal}"] if mal else []
        own += [f"{k}:{data[k]}" for k in ("kitsu", "anidb") if data.get(k)]
        imdb = data.get("imdb")
        if isinstance(imdb, list):
            imdb = imdb[0] if len(imdb) == 1 else None
        out[i] = Ids(own=[*own, f"anilist:{i}"], imdb=imdb if isinstance(imdb, str) and _IMDB.match(imdb) else None)

    async def seasons(imdb: str) -> None:
        async with sem:
            try:
                show = await _show(imdb)
            except Exception:  # noqa: BLE001
                return
        for a in show:
            if a["anilist"] in out and out[a["anilist"]].imdb == imdb:
                out[a["anilist"]].seasons = a["seasons"]

    await asyncio.gather(*(seasons(x) for x in {x.imdb for x in out.values() if x.imdb}))
    return out


def page(start: int, order: Order, ids: dict[int, Ids], meta_id: str,
         rows: list[tuple[str, str, int | None, int | None]], library: set[str]) -> dict:
    """What the app shows."""
    titles = {i: e.title for i, e in order.entries.items()}
    used = library | {r[0] for r in rows}
    m = _OWN.match(meta_id)
    style = f"{m.group(1)}:" if m else "tt" if _IMDB.match(meta_id) else "mal:"

    def item(i: int) -> dict:
        e, t = order.entries[i], titles[i]
        spot = watch_order.place(i, titles, ids)
        y, mo, d = t.date
        return {
            "key": i, "name": t.name, "role": e.role, "format": watch_order.FORMATS.get(t.format, "Anime"),
            "type": "movie" if t.format == "MOVIE" else "series",
            "date": "-".join([f"{y}", *([f"{mo:02}"] if mo else []), *([f"{d:02}"] if mo and d else [])]) if y else None,
            "status": "upcoming" if not t.out else "airing" if t.status == "RELEASING" else "out",
            "episodes": t.episodes, "aired": t.aired, "minutes": t.minutes, "poster": t.poster,
            "genres": ["Anime", *t.genres], "notes": e.notes, "story_note": e.story_note, "own_order": e.own_order,
            "ids": watch_order.open_ids(ids[i], spot, style, used),
            "season": spot.season if spot else None, "first": spot.first if spot else 1, "last": spot.last if spot else None,
            "watched": watch_order.seen(t, ids[i], spot, rows),
        }

    sections = [("recaps", order.recaps), ("shorts", order.shorts), ("spinoffs", order.spinoffs),
                ("versions", order.versions), ("origins", order.origins)]
    return {
        "name": order.name, "start": start, "release": order.release, "story": order.story,
        "unsettled": order.unsettled, "cut": order.cut,
        "sections": {k: v for k, v in sections if v},
        "entries": [item(i) for i in order.entries],
    }
