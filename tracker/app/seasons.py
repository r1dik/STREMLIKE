"""Completed shows and new seasons.

A show in your library can be "completed": it stays saved but leaves the main
list. This module checks completed shows for new episodes and brings them
back, and quietly completes shows you've finished once nothing new has aired
for a month.

Anime addons often list each season as its own title (Kitsu / MAL / AniList
ids). For those, AniList's "sequel" link tells us a new season exists, and the
new season is added to the library.
"""

from __future__ import annotations

import time
from datetime import datetime, timedelta, timezone
from typing import Any

from . import brain

FINISHED_QUIET_DAYS = 30
_ANIME = ("kitsu:", "mal:", "anilist:")
_ARM_SOURCE = {"kitsu:": "kitsu", "mal:": "myanimelist", "anilist:": "anilist"}

_sequel_cache: dict[str, tuple[float, list[dict]]] = {}


def _released(v: dict) -> datetime | None:
    try:
        d = datetime.fromisoformat(str(v.get("released") or "").replace("Z", "+00:00"))
    except ValueError:
        return None
    return d if d.tzinfo else d.replace(tzinfo=timezone.utc)


def _aware(d: datetime | None) -> datetime | None:
    if d is None:
        return None
    return d if d.tzinfo else d.replace(tzinfo=timezone.utc)


def episodes(meta: dict) -> list[tuple[dict, datetime | None]]:
    return [
        (v, _released(v))
        for v in meta.get("videos") or []
        if isinstance(v, dict) and v.get("id") and (v.get("season") if v.get("season") is not None else 1) > 0
    ]


def decide(item: dict, meta: dict, watched: set[str], now: datetime) -> dict | None:
    """What should happen to one library show (pure, for testing).

    item: {"status", "completed_at"}. Returns None or
    {"status": "watching", "note": ...} / {"status": "completed", "note": ...}.
    """
    eps = episodes(meta)
    if not eps:
        return None
    aired = [(v, d) for v, d in eps if d is not None and d <= now]
    upcoming = [v for v, d in eps if d is None or d > now]
    if item.get("status") == "completed":
        since = _aware(item.get("completed_at")) or now
        new = [(v, d) for v, d in aired if d > since and v["id"] not in watched]
        if not new:
            return None
        watched_seasons = {v.get("season") for v, _ in eps if v["id"] in watched}
        new_season = any(v.get("season") not in watched_seasons for v, _ in new)
        return {"status": "watching", "note": "New season" if new_season else "New episodes"}
    # Watching: finished everything that's out, nothing coming, quiet for a month.
    if not aired or upcoming:
        return None
    if any(v["id"] not in watched for v, _ in aired):
        return None
    last = max(d for _, d in aired)
    if now - last < timedelta(days=FINISHED_QUIET_DAYS):
        return None
    return {"status": "completed", "note": "Finished"}


def is_anime_id(meta_id: str) -> bool:
    return meta_id.startswith(_ANIME)


async def _get_json(url: str, **kw: Any) -> Any:
    r = await brain.client().get(url, timeout=20, **kw)
    r.raise_for_status()
    return r.json()


async def _map_ids(source: str, id_: str) -> dict:
    """Kitsu / MAL / AniList id conversion (arm.haglund.dev)."""
    try:
        data = await _get_json("https://arm.haglund.dev/api/v2/ids", params={"source": source, "id": id_})
        return data if isinstance(data, dict) else {}
    except Exception:  # noqa: BLE001
        return {}


_SEQUEL_QUERY = """
query ($id: Int) {
  Media(id: $id, type: ANIME) {
    relations { edges { relationType node {
      id format status startDate { year month day } title { english romaji }
    } } }
  }
}"""


async def sequels(meta_id: str) -> list[dict]:
    """Aired TV sequels of an anime season, as ids in the same style
    (kitsu:/mal:/anilist:) with a name. Cached for 6 hours."""
    hit = _sequel_cache.get(meta_id)
    if hit and time.monotonic() - hit[0] < 6 * 3600:
        return hit[1]
    prefix = next((p for p in _ANIME if meta_id.startswith(p)), None)
    if prefix is None:
        return []
    raw_id = meta_id[len(prefix):].split(":")[0]
    if prefix == "anilist:":
        anilist_id = raw_id
    else:
        anilist_id = str((await _map_ids(_ARM_SOURCE[prefix], raw_id)).get("anilist") or "")
    if not anilist_id:
        return []  # the id lookup didn't answer (or doesn't know it): ask again next time
    out: list[dict] = []
    if anilist_id.isdigit():
        try:
            r = await brain.client().post(
                "https://graphql.anilist.co",
                json={"query": _SEQUEL_QUERY, "variables": {"id": int(anilist_id)}},
                timeout=20,
            )
            r.raise_for_status()
            edges = (((r.json().get("data") or {}).get("Media") or {}).get("relations") or {}).get("edges") or []
        except Exception:  # noqa: BLE001
            return []  # AniList busy or no internet: ask again next time
        today = datetime.now(timezone.utc).date()
        for e in edges:
            node = e.get("node") or {}
            if e.get("relationType") != "SEQUEL" or node.get("format") not in ("TV", "TV_SHORT", "ONA"):
                continue
            if node.get("status") not in ("RELEASING", "FINISHED"):
                continue
            sd = node.get("startDate") or {}
            if sd.get("year"):
                try:
                    if datetime(sd["year"], sd.get("month") or 1, sd.get("day") or 1).date() > today:
                        continue
                except ValueError:
                    pass
            if prefix == "anilist:":
                new_id = f"anilist:{node['id']}"
            else:
                mapped = (await _map_ids("anilist", str(node["id"]))).get(_ARM_SOURCE[prefix])
                if not mapped:
                    continue
                new_id = f"{prefix}{mapped}"
            title = (node.get("title") or {}).get("english") or (node.get("title") or {}).get("romaji") or ""
            out.append({"meta_id": new_id, "name": title})
    _sequel_cache[meta_id] = (time.monotonic(), out)
    return out
