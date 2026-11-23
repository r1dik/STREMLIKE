"""IMDb and Rotten Tomatoes scores for posters, from OMDb (free key at
omdbapi.com, 1,000 lookups a day). Results are saved in the database for a
week, so a normal Home screen only costs a few lookups a day.

Anime ids (kitsu: / mal: / anilist:) are mapped to the show's IMDb id.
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

_IMDB = re.compile(r"^tt\d{5,10}")
_blocked_until = 0.0  # set when OMDb says the key is bad or the daily limit is used up
_blocked_reason = ""
_imdb_of: dict[str, str | None] = {}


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


def _aware(d: datetime) -> datetime:
    return d if d.tzinfo else d.replace(tzinfo=timezone.utc)


def _fresh(row: RatingCache, now: datetime) -> bool:
    days = FOUND_DAYS if (row.imdb or row.rt is not None) else MISSING_DAYS
    return now - _aware(row.fetched_at) < timedelta(days=days)


def _out(row: RatingCache) -> dict | None:
    if row.imdb is None and row.rt is None:
        return None
    return {k: v for k, v in (("imdb", row.imdb), ("rt", row.rt)) if v is not None}


def _load(ids: list[str]) -> dict[str, RatingCache]:
    with SessionLocal() as db:
        rows = db.scalars(select(RatingCache).where(RatingCache.meta_id.in_(ids))).all()
        db.expunge_all()
    return {r.meta_id: r for r in rows}


def _save(found: dict[str, tuple[str | None, int | None]]) -> None:
    now = datetime.now(timezone.utc)
    with SessionLocal() as db:
        for mid, (imdb, rt) in found.items():
            row = db.get(RatingCache, mid) or RatingCache(meta_id=mid)
            row.imdb, row.rt, row.fetched_at = imdb, rt, now
            db.add(row)
        db.commit()


async def _imdb_id(meta_id: str) -> str | None:
    m = _IMDB.match(meta_id)
    if m:
        return m.group(0)
    if not seasons.is_anime_id(meta_id):
        return None
    if meta_id in _imdb_of:
        return _imdb_of[meta_id]
    prefix = next(p for p in seasons._ANIME if meta_id.startswith(p))
    raw = meta_id[len(prefix):].split(":")[0]
    found = (await seasons._map_ids(seasons._ARM_SOURCE[prefix], raw)).get("imdb")
    out = found if isinstance(found, str) and _IMDB.match(found) else None
    _imdb_of[meta_id] = out
    return out


async def _omdb(key: str, imdb_id: str) -> tuple[str | None, int | None] | None:
    """None when the lookup couldn't be done (try again later)."""
    global _blocked_until, _blocked_reason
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
            _blocked_until = time.monotonic() + 3600
            _blocked_reason = err
            return None
        return (None, None)  # not found: remember that for a while
    return parse_omdb(data)


_inflight: set[str] = set()
_tasks: set[asyncio.Task] = set()
WAIT = 2.5  # seconds to wait for new lookups before answering with what's ready


async def _fetch(key: str, todo: list[str]) -> None:
    """Look titles up on OMDb and save them (runs in the background)."""
    sem = asyncio.Semaphore(8)
    found: dict[str, tuple[str | None, int | None]] = {}

    async def one(mid: str) -> None:
        async with sem:
            try:
                imdb_id = await _imdb_id(mid)
                if imdb_id is None:
                    found[mid] = (None, None)
                    return
                if time.monotonic() < _blocked_until:
                    return
                r = await _omdb(key, imdb_id)
                if r is not None:
                    found[mid] = r
            except Exception:  # noqa: BLE001
                pass

    try:
        await asyncio.gather(*(one(m) for m in todo))
        if found:
            await asyncio.to_thread(_save, found)
    finally:
        _inflight.difference_update(todo)


async def lookup(key: str, ids: list[str]) -> tuple[dict[str, dict], list[str]]:
    """Scores for these titles, and the ids still being looked up.

    Saved scores come back right away; new ones are looked up in the
    background and the app asks again for the pending ones.
    """
    ids = list(dict.fromkeys(i for i in ids if i))[:MAX_IDS]
    if not ids:
        return {}, []
    saved = await asyncio.to_thread(_load, ids)
    now = datetime.now(timezone.utc)
    stale = [m for m in ids if m not in saved or not _fresh(saved[m], now)]
    can_fetch = bool(key) and time.monotonic() >= _blocked_until
    if stale and can_fetch:
        new = [m for m in stale if m not in _inflight]
        if new:
            _inflight.update(new)
            t = asyncio.create_task(_fetch(key, new))
            _tasks.add(t)
            t.add_done_callback(_tasks.discard)
        # Give quick lookups a moment so most come back in one go.
        waiting = [t for t in _tasks]
        if waiting:
            await asyncio.wait(waiting, timeout=WAIT)
        saved = await asyncio.to_thread(_load, ids)
    out: dict[str, dict] = {}
    for mid in ids:
        row = saved.get(mid)
        v = _out(row) if row is not None else None
        if v:
            out[mid] = v
    pending = [m for m in ids if m in _inflight] if can_fetch else []
    return out, pending


def status() -> str | None:
    return _blocked_reason if time.monotonic() < _blocked_until else None
