import asyncio
import json

import httpx
import pytest
from fastapi.testclient import TestClient

from app import brain, browse, categories, lists
from app.main import app
from tests.conftest import TOKEN

AUTH = {"Authorization": f"Bearer {TOKEN}"}

TAGS = [
    {"name": "Time Manipulation", "description": "Prominently features time-traveling or other time-warping phenomena.", "isAdult": False},
    {"name": "Time Loop", "description": "A character is stuck.", "isAdult": False},
    {"name": "Isekai", "description": "Transported to another world.", "isAdult": False},
    {"name": "Vampire", "description": "Features a vampire.", "isAdult": False},
    {"name": "Nope", "description": "", "isAdult": True},
]
KEYWORDS = {10: "heist", 11: "bank heist", 12: "time travel", 13: "horror", 14: "villain", 15: "based on true story", 16: "vampire"}


def anime(id_, name, tags, genres=("Action",), popularity=5000, **more):
    return {"id": id_, "idMal": id_, "format": "TV", "status": "FINISHED", "popularity": popularity, "seasonYear": 2011,
            "genres": list(genres), "title": {"english": name, "romaji": name}, "coverImage": {"large": f"https://img/{id_}.jpg"},
            "tags": [{"name": t, "rank": r} for t, r in tags], **more}


@pytest.fixture
def sites(monkeypatch):
    """TMDB, AniList and the id map, with a few titles. Returns what was asked."""
    asked = {"discover": [], "anime": []}
    state = {
        "asked": asked,
        "anime": [
            anime(1, "Gate of Steins", [("Time Manipulation", 95)], popularity=9000),
            anime(2, "Gate of Steins 0", [("Time Manipulation", 90)], popularity=8000),
            anime(3, "Barely", [("Time Manipulation", 20)], popularity=99999),
            anime(4, "Loop Town", [("Time Loop", 80)], genres=["Comedy"], popularity=7000),
            anime(5, "Someday", [("Time Loop", 80)], status="NOT_YET_RELEASED"),
        ],
        "tv": [{"id": 71446, "name": "Paper House", "poster_path": "/ph.jpg", "genre_ids": [80], "original_language": "es"},
               {"id": 9, "name": "Lupin", "poster_path": "/l.jpg", "genre_ids": [16], "original_language": "ja"}],
        "movie": [{"id": 161, "title": "Eleven", "poster_path": "/e.jpg", "genre_ids": [80], "release_date": "2001-12-07"}],
    }

    def handler(req: httpx.Request) -> httpx.Response:
        if req.url.host == "arm.haglund.dev":
            id_ = req.url.params.get("id")
            # 1 and 2 are seasons of one show.
            tt = {"1": "tt1910272", "2": "tt1910272"}.get(id_)
            return httpx.Response(200, json={"anilist": int(id_), "kitsu": int(id_) + 500, "myanimelist": int(id_), "imdb": tt})
        if req.url.host == "graphql.anilist.co":
            body = json.loads(req.read())
            if "MediaTagCollection" in body["query"]:
                return httpx.Response(200, json={"data": {"MediaTagCollection": TAGS}})
            v = body["variables"]
            asked["anime"].append(v)
            tag = (v.get("tag") or [None])[0]
            media = [m for m in state["anime"] if tag is None or any(t["name"] == tag for t in m["tags"])]
            return httpx.Response(200, json={"data": {"Page": {"pageInfo": {"hasNextPage": False}, "media": media}}})
        assert req.url.host == "api.themoviedb.org"
        path = req.url.path
        if path == "/3/search/keyword":
            words = req.url.params["query"].split()
            return httpx.Response(200, json={"results": [
                {"id": i, "name": n} for i, n in KEYWORDS.items() if any(w in n.split() for w in words)]})
        if path.startswith("/3/discover/"):
            kind = path.rsplit("/", 1)[1]
            asked["discover"].append((kind, dict(req.url.params)))
            results = state[kind]
            if req.url.params.get("with_original_language"):
                results = [r for r in results if r.get("original_language") == req.url.params["with_original_language"]]
            return httpx.Response(200, json={"total_pages": 1, "total_results": 40, "results": results})
        if path.endswith("/external_ids"):
            return httpx.Response(200, json={"imdb_id": f"tt{int(path.split('/')[3]):07d}"})
        raise AssertionError(path)

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    monkeypatch.setattr(categories, "_tags", None)
    for cache in (categories._keywords, categories._results, browse._aliases):
        cache.clear()
    return state


@pytest.fixture
def c(sites):
    with TestClient(app) as client:
        client.put("/settings/app", headers=AUTH, json={"data": {"tmdbKey": "tm1"}})
        yield client
        for lst in client.get("/lists", headers=AUTH).json():
            client.delete(f"/lists/{lst['id']}", headers=AUTH)
        client.put("/settings/app", headers=AUTH, json={"data": {}})


def test_words_are_compared_without_plurals_or_accents():
    assert categories.norm("Zombies") == categories.norm("zombie")
    assert categories.norm("Sci-Fi Movies") == "sci fi movie"
    assert categories.norm("Pokémon") == "pokemon"
    assert categories.singular("boss") == "boss" and categories.singular("wolves") == "wolf"


def test_kinds_years_and_leftover_words(sites):
    tags = TAGS[:4]

    def parse(text):
        return asyncio.run(categories.parse("", text, tags))

    assert parse("time travel anime").kinds == ["anime"]
    assert parse("anime movies").anime_only == "movie"
    assert parse("shows and anime about vampires").kinds == ["shows", "anime"]
    assert parse("horror").kinds == ["movies", "shows", "anime"]
    assert parse("80s horror movies").years == (1980, 1989)
    assert parse("horror movies 1990 to 1995").years == (1990, 1995)
    assert parse("2000s comedies").years == (2000, 2009)
    # Two genres are two terms, and unknown words are reported.
    assert [t.words for t in parse("romantic comedies").terms] == ["romantic", "comedies"]
    odd = parse("asdfgh movies")
    assert odd.missed == ["asdfgh"] and odd.empty
    assert not parse("movies").empty
    korean = parse("korean dramas")
    assert korean.language == "ko" and [t.words for t in korean.terms] == ["dramas"]


def test_what_a_show_is_about_comes_first(c, sites):
    sites["anime"][:] = [
        anime(21, "Huge Pirate Show", [("Vampire", 65)], popularity=900000),
        anime(22, "Barely Vampires", [("Vampire", 45)], popularity=800000),
        anime(23, "Night Hunters", [("Vampire", 98)], popularity=3000),
        anime(24, "Blood School", [("Vampire", 90)], popularity=5000),
    ]
    r = c.get("/categories?q=vampire anime", headers=AUTH).json()
    assert [i["name"] for i in r["anime"]] == ["Blood School", "Night Hunters", "Huge Pirate Show"]


def test_time_travel_anime(c, sites):
    r = c.get("/categories?q=time travel anime", headers=AUTH).json()
    # Best known first; one entry per show, not per season; titles that only
    # touch on it or aren't out yet are left out.
    assert [i["name"] for i in r["anime"]] == ["Gate of Steins", "Loop Town"]
    assert r["anime"][0]["id"] == "mal:1" and "kitsu:501" in r["anime"][0]["aliases"]
    assert r["movies"] == [] and r["shows"] == [] and not sites["asked"]["discover"]
    assert r["matched"] == ["time travel"] and r["missed"] == [] and r["problem"] is None
    assert {v["tag"][0] for v in sites["asked"]["anime"]} == {"Time Manipulation", "Time Loop"}
    # Two themes: both have to fit.
    r = c.get("/categories?q=funny time travel anime", headers=AUTH).json()
    assert [i["name"] for i in r["anime"]] == ["Loop Town"]


def test_heist_shows_use_tmdb_keywords(c, sites):
    r = c.get("/categories?q=heist shows", headers=AUTH).json()
    assert [i["name"] for i in r["shows"]] == ["Paper House", "Lupin"]
    assert r["shows"][0]["id"] == "tt0071446" and r["shows"][0]["kind"] == "shows"
    assert r["movies"] == [] and r["anime"] == [] and not sites["asked"]["anime"]
    kinds = {k for k, _ in sites["asked"]["discover"]}
    assert kinds == {"tv"} and sites["asked"]["discover"][0][1]["with_keywords"] == "10"
    # The newest ones are asked for too, so lists can pick up new titles.
    assert any(q["sort_by"] == "first_air_date.desc" for _, q in sites["asked"]["discover"])
    # The app's chips can ask for one kind whatever the words say.
    r = c.get("/categories?q=heist shows&kind=movies", headers=AUTH).json()
    assert [i["name"] for i in r["movies"]] == ["Eleven"] and r["shows"] == []


def test_anime_without_an_anilist_tag_comes_from_tmdb(c, sites):
    r = c.get("/categories?q=heist anime", headers=AUTH).json()
    assert [i["name"] for i in r["anime"]] == ["Lupin"] and r["anime"][0]["kind"] == "anime"
    assert all(q["with_original_language"] == "ja" and q["with_genres"] == "16" for _, q in sites["asked"]["discover"])


def test_genres_years_and_language(c, sites):
    c.get("/categories?q=80s horror movies", headers=AUTH)
    q = sites["asked"]["discover"][0][1]
    assert q["with_genres"] == "27" and "with_keywords" not in q
    assert q["primary_release_date.gte"] == "1980-01-01" and q["primary_release_date.lte"] == "1989-12-31"
    # Shows have no Horror genre on TMDB: its keyword is used.
    sites["asked"]["discover"].clear()
    c.get("/categories?q=korean horror shows", headers=AUTH)
    q = sites["asked"]["discover"][0][1]
    assert q["with_keywords"] == "13" and q["with_original_language"] == "ko"


def test_nothing_is_guessed(c, sites):
    r = c.get("/categories?q=asdfgh movies", headers=AUTH).json()
    assert r["movies"] == [] and r["missed"] == ["asdfgh"] and not sites["asked"]["discover"]
    r = c.get("/categories?q=movies where the villain zzzzs", headers=AUTH).json()
    assert r["matched"] == ["villain"] and r["missed"] == ["zzzzs"] and r["movies"]


def test_without_a_tmdb_key_anime_still_works(c):
    c.put("/settings/app", headers=AUTH, json={"data": {}})
    r = c.get("/categories?q=time travel", headers=AUTH).json()
    assert r["anime"] and not r["shows"] and "TMDB" in r["problem"]


def title(id_, name="T", **more):
    return {"id": id_, "type": "series", "name": name, "poster": f"https://p/{id_}.jpg", **more}


def test_lists_by_hand(c):
    assert "lists" in c.get("/health").json()["features"]
    made = c.post("/lists", headers=AUTH, json={"name": "  Halloween  "}).json()
    assert made["name"] == "Halloween" and made["count"] == 0 and not made["auto"]
    url = f"/lists/{made['id']}"
    c.post(f"{url}/items", headers=AUTH, json={"items": [title("tt1", "One"), title("tt2", "Two")]})
    r = c.post(f"{url}/items", headers=AUTH, json={"items": [title("mal:7", "Seven", aliases=["kitsu:70", "tt7"], anime={"mal": 7})]}).json()
    assert r["added"] == 1 and r["count"] == 3
    # The same anime under its Kitsu id is already there.
    assert c.post(f"{url}/items", headers=AUTH, json={"items": [title("kitsu:70")]}).json()["added"] == 0
    got = c.get(url, headers=AUTH).json()
    assert [i["name"] for i in got["items"]] == ["Seven", "One", "Two"]  # newest first
    assert got["items"][0]["anime"]["mal"] == 7 and got["posters"][0] == "https://p/mal:7.jpg"
    assert c.get("/lists?has=kitsu:70", headers=AUTH).json()[0]["has"] is True
    assert c.get("/lists?has=tt99", headers=AUTH).json()[0]["has"] is False

    c.delete(f"{url}/items/kitsu:70", headers=AUTH)
    assert [i["id"] for i in c.get(url, headers=AUTH).json()["items"]] == ["tt1", "tt2"]
    # Added again by hand: it's back.
    assert c.post(f"{url}/items", headers=AUTH, json={"items": [title("kitsu:70")]}).json()["added"] == 1

    r = c.patch(url, headers=AUTH, json={"name": "Spooky", "pinned": True}).json()
    assert r["name"] == "Spooky" and r["pinned"] is True
    # Nothing to look for without a category.
    assert c.patch(url, headers=AUTH, json={"auto": True}).status_code == 409
    assert c.post(f"{url}/check", headers=AUTH).status_code == 409
    assert c.post("/lists", headers=AUTH, json={"name": "   "}).status_code == 422
    c.delete(url, headers=AUTH)
    assert c.get(url, headers=AUTH).status_code == 404 and c.get("/lists", headers=AUTH).json() == []


def test_a_list_takes_in_new_matches_but_not_what_you_took_off(c, sites):
    found = c.get("/categories?q=time travel anime", headers=AUTH).json()["anime"]
    made = c.post("/lists", headers=AUTH, json={
        "name": "Time travel", "query": "time travel anime", "auto": True, "items": found[:1], "skip": found[1:]}).json()
    url = f"/lists/{made['id']}"
    assert made["count"] == 1 and made["auto"] is True
    assert made["id"] not in [i for i, _ in lists.due()]  # just checked

    sites["anime"].append(anime(6, "Newcomer", [("Time Loop", 70)], popularity=100))
    categories._results.clear()
    assert c.post(f"{url}/check", headers=AUTH).json()["added"] == 1
    # The new one goes first; the one left out while saving stays out.
    assert [i["name"] for i in c.get(url, headers=AUTH).json()["items"]] == ["Newcomer", "Gate of Steins"]
    c.delete(f"{url}/items/mal:6", headers=AUTH)
    categories._results.clear()
    assert c.post(f"{url}/check", headers=AUTH).json()["added"] == 0
    assert c.get(url, headers=AUTH).json()["count"] == 1

    # Checked again a day later, unless it's set to stay fixed.
    from app.db import SessionLocal
    from app.models import CustomList
    with SessionLocal() as db:
        db.get(CustomList, made["id"]).checked_at = None
        db.commit()
    assert (made["id"], 1) in lists.due()
    c.patch(url, headers=AUTH, json={"auto": False})
    assert made["id"] not in [i for i, _ in lists.due()]


def test_each_profile_has_its_own_lists(c):
    mine = c.post("/lists", headers=AUTH, json={"name": "Mine", "items": [title("tt1")]}).json()
    kid = c.post("/users", headers=AUTH, json={"name": "Kid"}).json()
    c.patch(f"/users/{kid['id']}", headers=AUTH, json={"kids": True, "kids_level": "older"})
    k = {**AUTH, "X-Profile": str(kid["id"])}
    assert c.get("/lists", headers=k).json() == []
    for call in (c.get, c.delete):
        assert call(f"/lists/{mine['id']}", headers=k).status_code == 404
    assert c.post(f"/lists/{mine['id']}/items", headers=k, json={"items": [title("tt2")]}).status_code == 404
    # A kids profile only sees titles that are fine for it, so what it adds is marked.
    theirs = c.post("/lists", headers=k, json={"name": "Cartoons", "items": [title("tt3")]}).json()
    assert c.get(f"/lists/{theirs['id']}", headers=k).json()["items"][0]["kids_ok"] == "older"
    assert c.get(f"/lists/{mine['id']}", headers=AUTH).json()["items"][0]["kids_ok"] is None

    c.delete(f"/users/{kid['id']}", headers=AUTH)
    from app.db import SessionLocal
    from app.models import CustomList
    with SessionLocal() as db:
        assert db.get(CustomList, theirs["id"]) is None and db.get(CustomList, mine["id"]) is not None
