"""Scores for posters: IMDb, Rotten Tomatoes and (for anime) AniList.

IMDb / Rotten Tomatoes come from MDBList when you've added its key (it has
Rotten Tomatoes for TV shows too), otherwise from OMDb. Both are free keys
with 1,000 lookups a day. AniList needs no key. Results are saved in the
database for a week, so a normal Home screen only costs a few lookups a day.

Anime ids (kitsu: / mal: / anilist:) are mapped to the show's IMDb and
AniList ids.
"""

from __future__ import annotations

import asyncio
import re
import time
from datetime import datetime, timedelta, timezone

from sqlalchemy import select

from . import brain, seasons
from .db import SessionLocal
from .models import RatingCache

FOUND_DAYS = 7
MISSING_DAYS = 2
MAX_IDS = 80
VERSION = 2  # bump to look every saved score up again
WAIT = 2.5  # seconds to wait for new lookups before answering with what's ready

_IMDB = re.compile(r"^tt\d{5,10}")
_blocked: dict[str, tuple[float, str]] = {}  # provider -> (until, reason)
_ids_of: dict[str, tuple[str | None, list[int]]] = {}  # meta id -> (imdb id, anilist ids)
_inflight: set[str] = set()
_tasks: set[asyncio.Task] = set()

_ANILIST_QUERY = "query ($ids: [Int]) { Page(perPage: 50) { media(id_in: $ids) { id averageScore } } }"


# ---------------------------------------------------------------- parsing

def parse_omdb(data: dict) -> tuple[str | None, int | None]:
    """(imdb rating, Rotten Tomatoes percent) from an OMDb reply."""
    imdb = data.get("imdbRating")
    imdb = imdb if isinstance(imdb, str) and re.fullmatch(r"\d+(\.\d)?", imdb) else None
    rt = None
    for r in data.get("Ratings") or []:
        if isinstance(r, dict) and r.get("Source") == "Rotten Tomatoes":
            m = re.match(r"(\d+)%", str(r.get("Value") or ""))
            if m:
                rt = int(m.group(1))
    return imdb, rt


def parse_mdblist(data: dict) -> tuple[str | None, int | None]:
    """(imdb rating, Rotten Tomatoes percent) from an MDBList title."""
    imdb = rt = None
    for r in data.get("ratings") or []:
        if not isinstance(r, dict):
            continue
        src = str(r.get("source") or "").lower().replace(" ", "").replace("_", "")
        v = r.get("value")
        if v is None:
            v = r.get("score")
        if not isinstance(v, (int, float)) or v <= 0:
            continue
        if src == "imdb":
            imdb = f"{float(v):.1f}"
        elif src in ("tomatoes", "rottentomatoes", "tomatometer"):
            rt = int(round(v))
    return imdb, rt


# ---------------------------------------------------------------- database

def _aware(d: datetime) -> datetime:
    return d if d.tzinfo else d.replace(tzinfo=timezone.utc)


def _has(row: RatingCache) -> bool:
    return bool(row.imdb) or row.rt is not None or row.anilist is not None


def _fresh(row: RatingCache, now: datetime, source: str) -> bool:
    if row.source is None:
        return False  # saved before AniList scores existed: look it up again
    if row.source != source:
        # Looked up by the backup provider (or you switched providers): keep
        # it for a day, then ask the main one again.
        backup = row.source in (f"omdb:{VERSION}", f"mdblist:{VERSION}")
        return backup and source != f"none:{VERSION}" and now - _aware(row.fetched_at) < timedelta(days=1)
    days = FOUND_DAYS if _has(row) else MISSING_DAYS
    return now - _aware(row.fetched_at) < timedelta(days=days)


def _out(row: RatingCache) -> dict | None:
    v = {k: x for k, x in (("imdb", row.imdb), ("rt", row.rt), ("anilist", row.anilist)) if x is not None}
    return v or None


def _load(ids: list[str]) -> dict[str, RatingCache]:
    with SessionLocal() as db:
        rows = db.scalars(select(RatingCache).where(RatingCache.meta_id.in_(ids))).all()
        db.expunge_all()
    return {r.meta_id: r for r in rows}


def _save(found: dict[str, dict], source: str) -> None:
    now = datetime.now(timezone.utc)
    with SessionLocal() as db:
        for mid, v in found.items():
            row = db.get(RatingCache, mid) or RatingCache(meta_id=mid)
            row.imdb, row.rt, row.anilist = v.get("imdb"), v.get("rt"), v.get("anilist")
            row.source, row.fetched_at = source, now
            db.add(row)
        db.commit()


# ---------------------------------------------------------------- lookups

def _is_blocked(provider: str) -> bool:
    b = _blocked.get(provider)
    return bool(b and time.monotonic() < b[0])


def _block(provider: str, reason: str) -> None:
    _blocked[provider] = (time.monotonic() + 3600, reason)


async def _anilist_for_imdb(imdb_id: str) -> list[int]:
    """AniList ids for an IMDb title (one per season/movie); [] if not anime."""
    try:
        r = await brain.client().get("https://arm.haglund.dev/api/v2/imdb",
                                     params={"id": imdb_id, "include": "anilist"}, timeout=15)
        data = r.json() if r.status_code == 200 else None
    except Exception:  # noqa: BLE001
        return []
    out: list[int] = []
    for e in data if isinstance(data, list) else []:
        al = e.get("anilist") if isinstance(e, dict) else None
        if isinstance(al, int) and al not in out:
            out.append(al)
    return out


async def _ids(meta_id: str) -> tuple[str | None, list[int]]:
    """(IMDb id, AniList ids) for a title. Anime listed by IMDb id get all
    their seasons' AniList ids (the badge shows their average)."""
    if meta_id in _ids_of:
        return _ids_of[meta_id]
    m = _IMDB.match(meta_id)
    if m:
        imdb = m.group(0)
        out = (imdb, await _anilist_for_imdb(imdb))
        _ids_of[meta_id] = out
        return out
    if not seasons.is_anime_id(meta_id):
        return None, []
    prefix = next(p for p in seasons._ANIME if meta_id.startswith(p))
    raw = meta_id[len(prefix):].split(":")[0]
    data = await seasons._map_ids(seasons._ARM_SOURCE[prefix], raw)
    imdb = data.get("imdb")
    imdb = imdb if isinstance(imdb, str) and _IMDB.match(imdb) else None
    al = int(raw) if prefix == "anilist:" and raw.isdigit() else data.get("anilist")
    out = (imdb, [al] if isinstance(al, int) else [])
    if data or prefix == "anilist:":
        _ids_of[meta_id] = out
    return out


async def _omdb(key: str, imdb_id: str) -> tuple[str | None, int | None] | None:
    """None when the lookup couldn't be done (try again later)."""
    try:
        r = await brain.client().get("https://www.omdbapi.com/", params={"apikey": key, "i": imdb_id}, timeout=10)
        data = r.json()
    except Exception:  # noqa: BLE001
        return None
    if not isinstance(data, dict):
        return None
    if data.get("Response") == "False":
        err = str(data.get("Error") or "")
        if "limit" in err.lower() or "api key" in err.lower():
            _block("omdb", f"OMDb: {err}")
            return None
        return (None, None)
    return parse_omdb(data)


async def _mdblist(key: str, imdb_id: str, kinds: tuple[str, ...]) -> tuple[str | None, int | None] | None:
    """MDBList wants movie or show; try the likely one first."""
    for kind in kinds:
        try:
            r = await brain.client().get(f"https://api.mdblist.com/imdb/{kind}/{imdb_id}",
                                         params={"apikey": key}, timeout=10)
        except Exception:  # noqa: BLE001
            return None
        if r.status_code in (401, 403, 429):
            _block("mdblist", "MDBList: daily limit reached" if r.status_code == 429 else "MDBList: the key didn't work")
            return None
        if r.status_code == 404:
            continue
        try:
            data = r.json()
        except ValueError:
            return None
        if not isinstance(data, dict):
            continue
        err = str(data.get("error") or "")
        if err:
            if "limit" in err.lower() or "key" in err.lower():
                _block("mdblist", f"MDBList: {err}")
                return None
            continue
        if data.get("ratings"):
            return parse_mdblist(data)
    return (None, None)


async def _anilist_scores(ids: list[int]) -> dict[int, int]:
    out: dict[int, int] = {}
    if _is_blocked("anilist"):
        return out
    for i in range(0, len(ids), 50):
        try:
            r = await brain.client().post("https://graphql.anilist.co", timeout=15, json={
                "query": _ANILIST_QUERY, "variables": {"ids": ids[i:i + 50]}})
            if r.status_code == 429:
                _blocked["anilist"] = (time.monotonic() + 90, "AniList is busy")
                break
            media = ((r.json().get("data") or {}).get("Page") or {}).get("media") or []
        except Exception:  # noqa: BLE001
            continue
        for m in media:
            if isinstance(m, dict) and isinstance(m.get("averageScore"), int):
                out[m["id"]] = m["averageScore"]
    return out


def _providers(keys: dict[str, str]) -> list[str]:
    """MDBList first (Rotten Tomatoes for shows too), OMDb as the backup."""
    return [p for p in ("mdblist", "omdb") if keys.get(p)]


async def _fetch(keys: dict[str, str], provider: str, source: str, todo: list[str]) -> None:
    """Look titles up and save them (runs in the background). When MDBList's
    daily limit runs out, OMDb (if you added it too) takes over."""
    sem = asyncio.Semaphore(8)
    found: dict[str, dict] = {}
    used: dict[str, str] = {}  # meta id -> provider that answered
    anime: dict[str, list[int]] = {}

    async def one(mid: str) -> None:
        async with sem:
            try:
                imdb_id, al = await _ids(mid)
                if al:
                    anime[mid] = al
                v: dict = {}
                if imdb_id and provider != "none":
                    r = None
                    for p in _providers(keys):
                        if _is_blocked(p):
                            continue
                        if p == "mdblist":
                            hint = browse_kind(imdb_id)
                            if hint == "movie":
                                kinds: tuple[str, ...] = ("movie",)
                            elif hint == "tv" or al or seasons.is_anime_id(mid):
                                kinds = ("show", "movie")
                            else:
                                kinds = ("movie", "show")
                            r = await _mdblist(keys["mdblist"], imdb_id, kinds)
                        else:
                            r = await _omdb(keys["omdb"], imdb_id)
                        if r is not None:
                            used[mid] = p
                            break
                    if r is None:
                        return  # every provider is out for now: try again later
                    v = {k: x for k, x in (("imdb", r[0]), ("rt", r[1])) if x is not None}
                found[mid] = v
            except Exception:  # noqa: BLE001
                pass

    try:
        await asyncio.gather(*(one(m) for m in todo))
        if anime:
            scores = await _anilist_scores(sorted({a for ids in anime.values() for a in ids}))
            for mid, ids in anime.items():
                got = [scores[a] for a in ids if a in scores]
                if got:
                    found.setdefault(mid, {})["anilist"] = round(sum(got) / len(got))
        if found:
            # Saved under the provider that answered (a backup answer gets
            # replaced by MDBList's after a day).
            groups: dict[str, dict[str, dict]] = {}
            for mid, v in found.items():
                src = f"{used[mid]}:{VERSION}" if mid in used else source
                groups.setdefault(src, {})[mid] = v
            for src, part in groups.items():
                await asyncio.to_thread(_save, part, src)
    finally:
        _inflight.difference_update(todo)


async def lookup(keys: dict[str, str], ids: list[str]) -> tuple[dict[str, dict], list[str]]:
    """Scores for these titles, and the ids still being looked up.

    keys: {"mdblist": ..., "omdb": ...} (either may be empty). Saved scores
    come back right away; new ones are looked up in the background and the
    app asks again for the pending ones.
    """
    ids = list(dict.fromkeys(i for i in ids if i))[:MAX_IDS]
    if not ids:
        return {}, []
    provider = "mdblist" if keys.get("mdblist") else ("omdb" if keys.get("omdb") else "none")
    # The version makes scores saved by older servers get looked up again.
    source = f"{provider}:{VERSION}"
    saved = await asyncio.to_thread(_load, ids)
    now = datetime.now(timezone.utc)
    stale = [m for m in ids if m not in saved or not _fresh(saved[m], now, source)]
    if stale:
        new = [m for m in stale if m not in _inflight]
        if new:
            _inflight.update(new)
            t = asyncio.create_task(_fetch(keys, provider, source, new))
            _tasks.add(t)
            t.add_done_callback(_tasks.discard)
        if _tasks:
            await asyncio.wait(list(_tasks), timeout=WAIT)
        saved = await asyncio.to_thread(_load, ids)
    out = {mid: v for mid in ids if mid in saved and (v := _out(saved[mid]))}
    pending = [m for m in ids if m in _inflight]
    return out, pending


def browse_kind(imdb_id: str) -> str | None:
    """"movie" / "tv" when Browse already knows (saves a lookup)."""
    from . import browse  # avoids a circular import at load time

    return browse.KIND_OF.get(imdb_id)


def status(keys: dict[str, str] | None = None) -> str | None:
    """Why scores can't be looked up right now: only when every provider you
    set up is out (e.g. MDBList's and OMDb's daily limits are both used up)."""
    provs = _providers(keys) if keys is not None else [p for p in _blocked if p != "anilist"]
    if not provs or not all(_is_blocked(p) for p in provs):
        return None
    reasons = [_blocked[p][1] for p in provs if p in _blocked]
    return " · ".join(reasons) or None
