"""Browse: your own catalogs, so the app doesn't depend on a catalog addon.

- One tab per streaming service (what's on it in your region, from TMDB's
  "where to watch" data, so it needs your free TMDB key).
- An Anime tab from AniList (no key).

TMDB titles are turned into IMDb ids (saved in the database) so they play
and track exactly like titles from your addons. Rows are cached for a few
hours.
"""

from __future__ import annotations

import asyncio
import time
from datetime import date, timedelta
from typing import Any

from sqlalchemy import select

from . import brain, seasons
from .db import SessionLocal
from .models import IdMap

REGION = "US"
TTL = 6 * 3600
PAGE_ANIME = 30

# TMDB watch provider ids (US). "|" means any of them.
SERVICES: list[dict[str, str]] = [
    {"key": "netflix", "name": "Netflix", "providers": "8"},
    {"key": "hbomax", "name": "HBO Max", "providers": "1899|384"},
    {"key": "disney", "name": "Disney+", "providers": "337"},
    {"key": "prime", "name": "Prime Video", "providers": "9"},
    {"key": "hulu", "name": "Hulu", "providers": "15"},
    {"key": "apple", "name": "Apple TV+", "providers": "350"},
    {"key": "paramount", "name": "Paramount+", "providers": "531|2303|2616"},
    {"key": "peacock", "name": "Peacock", "providers": "386|387"},
    {"key": "crunchyroll", "name": "Crunchyroll", "providers": "283"},
]

SERVICE_ROWS: list[dict[str, Any]] = [
    {"key": "popular_tv", "title": "Popular shows", "kind": "tv", "q": {"sort_by": "popularity.desc"}},
    {"key": "popular_movies", "title": "Popular movies", "kind": "movie", "q": {"sort_by": "popularity.desc"}},
    {"key": "new_tv", "title": "New shows", "kind": "tv", "new": True,
     "q": {"sort_by": "first_air_date.desc", "vote_count.gte": "5"}},
    {"key": "new_movies", "title": "New movies", "kind": "movie", "new": True,
     "q": {"sort_by": "primary_release_date.desc", "vote_count.gte": "10"}},
    {"key": "top_tv", "title": "Top rated shows", "kind": "tv",
     "q": {"sort_by": "vote_average.desc", "vote_count.gte": "400"}},
    {"key": "top_movies", "title": "Top rated movies", "kind": "movie",
     "q": {"sort_by": "vote_average.desc", "vote_count.gte": "800"}},
]

ANIME_ROWS: list[dict[str, Any]] = [
    {"key": "trending", "title": "Trending now", "vars": {"sort": ["TRENDING_DESC"]}},
    {"key": "airing", "title": "Airing now", "vars": {"sort": ["POPULARITY_DESC"], "status": "RELEASING"}},
    {"key": "season", "title": "Popular this season", "vars": {"sort": ["POPULARITY_DESC"]}, "this_season": True},
    {"key": "upcoming", "title": "Coming soon", "vars": {"sort": ["POPULARITY_DESC"], "status": "NOT_YET_RELEASED"}},
    {"key": "popular", "title": "All-time popular", "vars": {"sort": ["POPULARITY_DESC"]}},
    {"key": "top", "title": "Top rated", "vars": {"sort": ["SCORE_DESC"], "popularity": 20000}},
    {"key": "movies", "title": "Anime movies", "vars": {"sort": ["POPULARITY_DESC"], "format": "MOVIE"}},
    {"key": "isekai", "title": "Isekai", "vars": {"sort": ["POPULARITY_DESC"], "tag": ["Isekai"]}},
    {"key": "action", "title": "Action", "vars": {"sort": ["POPULARITY_DESC"], "genre": ["Action"]}},
    {"key": "romance", "title": "Romance", "vars": {"sort": ["POPULARITY_DESC"], "genre": ["Romance"]}},
    {"key": "comedy", "title": "Comedy", "vars": {"sort": ["POPULARITY_DESC"], "genre": ["Comedy"]}},
    {"key": "fantasy", "title": "Fantasy", "vars": {"sort": ["POPULARITY_DESC"], "genre": ["Fantasy"]}},
    {"key": "slice", "title": "Slice of life", "vars": {"sort": ["POPULARITY_DESC"], "genre": ["Slice of Life"]}},
    {"key": "scifi", "title": "Sci-fi", "vars": {"sort": ["POPULARITY_DESC"], "genre": ["Sci-Fi"]}},
    {"key": "sports", "title": "Sports", "vars": {"sort": ["POPULARITY_DESC"], "genre": ["Sports"]}},
    {"key": "mystery", "title": "Mystery and thriller", "vars": {"sort": ["POPULARITY_DESC"], "genre": ["Mystery"]}},
    {"key": "horror", "title": "Horror", "vars": {"sort": ["POPULARITY_DESC"], "genre": ["Horror"]}},
]

TMDB_GENRES = {
    28: "Action", 12: "Adventure", 16: "Animation", 35: "Comedy", 80: "Crime", 99: "Documentary",
    18: "Drama", 10751: "Family", 14: "Fantasy", 36: "History", 27: "Horror", 10402: "Music",
    9648: "Mystery", 10749: "Romance", 878: "Science Fiction", 10770: "TV Movie", 53: "Thriller",
    10752: "War", 37: "Western", 10759: "Action & Adventure", 10762: "Kids", 10763: "News",
    10764: "Reality", 10765: "Sci-Fi & Fantasy", 10766: "Soap", 10767: "Talk", 10768: "War & Politics",
}

_cache: dict[tuple, tuple[float, dict]] = {}
KIND_OF: dict[str, str] = {}  # IMDb id -> "movie" / "tv" (helps rating lookups)


def tabs(has_tmdb: bool) -> list[dict]:
    out = [{"key": "anime", "name": "Anime", "rows": [{"key": r["key"], "title": r["title"]} for r in ANIME_ROWS]}]
    for s in SERVICES:
        out.append({
            "key": s["key"], "name": s["name"], "needs_tmdb": not has_tmdb,
            "rows": [{"key": r["key"], "title": r["title"]} for r in SERVICE_ROWS],
        })
    return out


# ---------------------------------------------------------------- TMDB

async def _tmdb(key: str, path: str, q: dict[str, str] | None = None) -> dict:
    bearer = len(key) > 60
    params = dict(q or {})
    if not bearer:
        params["api_key"] = key
    r = await brain.client().get(
        f"https://api.themoviedb.org/3{path}", params=params, timeout=15,
        headers={"Authorization": f"Bearer {key}"} if bearer else None,
    )
    if r.status_code == 401:
        raise PermissionError("TMDB didn't accept your key")
    r.raise_for_status()
    return r.json()


def _load_ids(keys: list[str]) -> dict[str, str | None]:
    with SessionLocal() as db:
        rows = db.scalars(select(IdMap).where(IdMap.key.in_(keys))).all()
        return {r.key: r.imdb for r in rows}


def _save_ids(found: dict[str, str | None]) -> None:
    with SessionLocal() as db:
        for k, v in found.items():
            row = db.get(IdMap, k) or IdMap(key=k)
            row.imdb = v
            db.add(row)
        db.commit()


async def _imdb_ids(key: str, kind: str, ids: list[int]) -> dict[int, str | None]:
    keys = [f"{kind}:{i}" for i in ids]
    known = await asyncio.to_thread(_load_ids, keys)
    todo = [i for i in ids if f"{kind}:{i}" not in known]
    sem = asyncio.Semaphore(10)
    found: dict[str, str | None] = {}

    async def one(i: int) -> None:
        async with sem:
            try:
                j = await _tmdb(key, f"/{kind}/{i}/external_ids")
            except PermissionError:
                raise
            except Exception:  # noqa: BLE001
                return  # try again next time
            imdb = j.get("imdb_id")
            found[f"{kind}:{i}"] = imdb if isinstance(imdb, str) and imdb.startswith("tt") else None

    if todo:
        await asyncio.gather(*(one(i) for i in todo))
        if found:
            await asyncio.to_thread(_save_ids, found)
    known.update(found)
    return {i: known.get(f"{kind}:{i}") for i in ids}


async def _service_row(key: str, service: dict, row: dict, page: int) -> dict:
    kind = row["kind"]
    q = {
        "watch_region": REGION,
        "with_watch_providers": service["providers"],
        "with_watch_monetization_types": "flatrate|free|ads",
        "include_adult": "false",
        "page": str(page),
        **row["q"],
    }
    if row.get("new"):
        today = date.today()
        field = "first_air_date" if kind == "tv" else "primary_release_date"
        q[f"{field}.lte"] = today.isoformat()
        q[f"{field}.gte"] = (today - timedelta(days=540)).isoformat()
    data = await _tmdb(key, f"/discover/{kind}", q)
    results = [r for r in data.get("results") or [] if isinstance(r, dict) and r.get("poster_path")]
    imdb = await _imdb_ids(key, kind, [r["id"] for r in results])
    items = []
    for r in results:
        tt = imdb.get(r["id"])
        if not tt:
            continue
        KIND_OF[tt] = kind
        when = r.get("first_air_date") if kind == "tv" else r.get("release_date")
        items.append({
            "id": tt,
            "type": "series" if kind == "tv" else "movie",
            "name": r.get("name") or r.get("title") or "",
            "poster": f"https://image.tmdb.org/t/p/w342{r['poster_path']}",
            "background": f"https://image.tmdb.org/t/p/w1280{r['backdrop_path']}" if r.get("backdrop_path") else None,
            "description": r.get("overview") or "",
            "year": (when or "")[:4],
            "genres": [TMDB_GENRES[g] for g in r.get("genre_ids") or [] if g in TMDB_GENRES],
        })
    return {"items": items, "more": page < min(int(data.get("total_pages") or 1), 50)}


# ---------------------------------------------------------------- AniList

_ANIME_QUERY = """
query ($page: Int, $perPage: Int, $sort: [MediaSort], $status: MediaStatus, $format: MediaFormat,
       $genre: [String], $tag: [String], $season: MediaSeason, $seasonYear: Int, $popularity: Int) {
  Page(page: $page, perPage: $perPage) {
    pageInfo { hasNextPage }
    media(type: ANIME, isAdult: false, sort: $sort, status: $status, format: $format, genre_in: $genre,
          tag_in: $tag, season: $season, seasonYear: $seasonYear, popularity_greater: $popularity) {
      id idMal format seasonYear genres description(asHtml: false)
      title { english romaji }
      coverImage { large extraLarge }
      bannerImage
    }
  }
}"""


def _this_season(today: date) -> tuple[str, int]:
    m = today.month
    season = "WINTER" if m in (12, 1, 2) else "SPRING" if m <= 5 else "SUMMER" if m <= 8 else "FALL"
    year = today.year + 1 if m == 12 else today.year
    return season, year


async def _anime_row(row: dict, page: int) -> dict:
    variables: dict[str, Any] = {"page": page, "perPage": PAGE_ANIME, **row["vars"]}
    if row.get("this_season"):
        variables["season"], variables["seasonYear"] = _this_season(date.today())
    r = await brain.client().post("https://graphql.anilist.co", timeout=20,
                                  json={"query": _ANIME_QUERY, "variables": variables})
    r.raise_for_status()
    pg = ((r.json().get("data") or {}).get("Page") or {})
    items = []
    for m in pg.get("media") or []:
        if not isinstance(m, dict):
            continue
        title = (m.get("title") or {}).get("english") or (m.get("title") or {}).get("romaji") or ""
        cover = (m.get("coverImage") or {})
        items.append({
            "id": f"mal:{m['idMal']}" if m.get("idMal") else f"anilist:{m['id']}",
            "type": "movie" if m.get("format") == "MOVIE" else "series",
            "name": title,
            "poster": cover.get("extraLarge") or cover.get("large"),
            "background": m.get("bannerImage"),
            "description": (m.get("description") or "").replace("<br>", "\n")[:600],
            "year": str(m.get("seasonYear") or ""),
            "genres": ["Anime", *(m.get("genres") or [])],
            "anime": {"mal": m.get("idMal"), "anilist": m.get("id"), "title": title},
        })
    await _add_aliases(items)
    return {"items": items, "more": bool((pg.get("pageInfo") or {}).get("hasNextPage"))}


_aliases: dict[int, list[str]] = {}


async def _add_aliases(items: list[dict]) -> None:
    """The same anime's Kitsu and IMDb ids, so the app can match it with your
    library (which uses whatever ids your metadata addon gives)."""
    sem = asyncio.Semaphore(10)

    async def one(item: dict) -> None:
        al = (item.get("anime") or {}).get("anilist")
        if not isinstance(al, int):
            return
        if al not in _aliases:
            async with sem:
                data = await seasons._map_ids("anilist", str(al))
            if not data:
                return  # try again next time
            out = []
            if data.get("kitsu"):
                out.append(f"kitsu:{data['kitsu']}")
            if isinstance(data.get("imdb"), str) and data["imdb"].startswith("tt"):
                out.append(data["imdb"])
            out.append(f"anilist:{al}")
            if data.get("myanimelist"):
                out.append(f"mal:{data['myanimelist']}")
            _aliases[al] = out
        item["aliases"] = [a for a in _aliases[al] if a != item["id"]]

    await asyncio.gather(*(one(i) for i in items))


# ---------------------------------------------------------------- entry

async def row(tmdb_key: str, tab: str, row_key: str, page: int) -> dict:
    page = max(1, min(page, 50))
    ck = (tab, row_key, page)
    hit = _cache.get(ck)
    if hit and time.monotonic() - hit[0] < TTL:
        return hit[1]
    if tab == "anime":
        spec = next((r for r in ANIME_ROWS if r["key"] == row_key), None)
        if spec is None:
            raise KeyError(row_key)
        out = await _anime_row(spec, page)
    else:
        service = next((s for s in SERVICES if s["key"] == tab), None)
        spec = next((r for r in SERVICE_ROWS if r["key"] == row_key), None)
        if service is None or spec is None:
            raise KeyError(row_key)
        if not tmdb_key:
            raise PermissionError("Add your TMDB key in Settings > Connected services to see this")
        out = await _service_row(tmdb_key, service, spec, page)
    if out["items"]:
        _cache[ck] = (time.monotonic(), out)
    return out
