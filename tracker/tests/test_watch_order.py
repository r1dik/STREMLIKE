"""Watch order: the links between anime, both orders, and what you've seen.

The series here have made-up names, but are linked the way AniList links the
real ones they're modelled on (looked up Dec 28, 2026).
"""

import asyncio
import json

import httpx
import pytest
from fastapi.testclient import TestClient

from app import brain, browse, franchise, watch_order
from app.main import app
from app.watch_order import Ids, Place, Title
from tests.conftest import TOKEN

AUTH = {"Authorization": f"Bearer {TOKEN}"}
INVERSE = {"SEQUEL": "PREQUEL", "SIDE_STORY": "PARENT", "SUMMARY": "PARENT", "SPIN_OFF": "PARENT", "OTHER": "PARENT",
           "ALTERNATIVE": "ALTERNATIVE", "COMPILATION": "CONTAINS"}


def world(*rows, links=()):
    """rows: (id, name, format, date, more?); links: (a, kind, b): b is a's <kind>."""
    out = {}
    for id_, name, fmt, day, *more in rows:
        y, m, d = [int(x) for x in day.split("-")] + [None] * (2 - day.count("-")) if day else (None, None, None)
        out[id_] = Title(id=id_, name=name, format=fmt, date=(y, m, d), mal=id_ + 1000,
                         **{"episodes": 1 if fmt == "MOVIE" else 12, "minutes": 100 if fmt == "MOVIE" else 24, **(more[0] if more else {})})
    for a, kind, b in links:
        if kind != "OTHER":
            out[a].links.append((kind, b))
        out[b].links.append((INVERSE[kind], a))
    return out


def order(titles, start, asked=None):
    async def fetch(ids):
        if asked is not None:
            asked.append(ids)
        return {i: titles[i] for i in ids if i in titles}
    return asyncio.run(watch_order.collect(fetch, start))


# Monogatari: a prequel season and prequel movies made later, a recap of the movies.
GHOSTS = world(
    (1, "Ghosts", "TV", "2009-07-03"), (2, "Ghosts Again", "TV", "2012-01-08"), (3, "Ghosts Black", "TV", "2012-12-31"),
    (4, "Ghosts Second", "TV", "2013-07-07"), (5, "Origin 1", "MOVIE", "2016-01-08"), (6, "Origin 2", "MOVIE", "2016-08-19"),
    (7, "Origin Cut", "MOVIE", "2024-01-12"), (8, "Calendar", "ONA", "2016-01-09"),
    (9, "Ghost History", "OVA", "2016-09-22", {"episodes": 1, "minutes": 5}),
    links=[(5, "SEQUEL", 6), (6, "SEQUEL", 3), (3, "SEQUEL", 1), (1, "SEQUEL", 2), (2, "SEQUEL", 4), (5, "SUMMARY", 7),
           (6, "SUMMARY", 7), (1, "SIDE_STORY", 8), (4, "SIDE_STORY", 9)])
# Fate: a prequel in two seasons, and three tellings of what follows it.
GRAIL = world(
    (1, "Grail Night", "TV", "2006-01-07"), (2, "Grail Blades Movie", "MOVIE", "2010-01-23"), (3, "Grail Zero", "TV", "2011-10-02"),
    (4, "Grail Zero 2", "TV", "2012-04-08"), (5, "Grail Blades", "TV", "2014-10-05"), (6, "Grail Blades 2", "TV", "2015-04-05"),
    (7, "Grail Heaven 1", "MOVIE", "2017-10-14"), (8, "Grail Heaven 2", "MOVIE", "2019-01-12"),
    (9, "Grail Counseling", "SPECIAL", "2012-03-07"), (10, "Grail Cooking", "ONA", "2018-01-25"),
    links=[(3, "SEQUEL", 4), (4, "SEQUEL", 1), (4, "SEQUEL", 5), (4, "SEQUEL", 7), (4, "SEQUEL", 2), (5, "SEQUEL", 6), (7, "SEQUEL", 8),
           (1, "ALTERNATIVE", 2), (1, "ALTERNATIVE", 5), (1, "ALTERNATIVE", 7), (2, "ALTERNATIVE", 5), (3, "SIDE_STORY", 9),
           (1, "SPIN_OFF", 10)])


def test_a_prequel_made_later_comes_first_only_in_story_order():
    o = order(GHOSTS, 1)
    assert o.name == "Ghosts"
    assert o.release == [1, 2, 3, 4, 5, 8, 6]
    # The side story waits until after what was out when it was made.
    assert o.story == [5, 6, 3, 1, 2, 4, 8]
    assert (o.recaps, o.shorts, o.unsettled) == ([7], [9], False)
    assert o.entries[3].notes == ["Set before Ghosts, but made later"]
    assert o.entries[7].notes == ["Recap of Origin 1"]


@pytest.mark.parametrize("titles", [GHOSTS, GRAIL])
def test_the_page_is_the_same_from_any_season_and_always_has_the_title_you_opened(titles):
    first = order(titles, 1)
    for i in titles:
        o = order(titles, i)
        if i in first.spinoffs:  # a series of its own, that says where it's from
            assert (o.release, o.origins) == ([i], [1])
            continue
        assert (o.release, o.story) == (first.release, first.story), titles[i].name
        assert i in o.entries


def test_other_tellings_stay_together_and_are_not_called_uncertain():
    o = order(GRAIL, 5)
    assert o.release == [1, 2, 3, 9, 4, 5, 6, 7, 8]
    assert o.story == [3, 9, 4, 1, 2, 5, 6, 7, 8]
    assert not o.unsettled and all(e.story_note is None for e in o.entries.values())
    assert o.entries[5].notes == ["Another version of Grail Night"]
    assert o.spinoffs == [10]


def test_one_order_when_story_and_release_agree():
    t = world((1, "Pit", "TV", "2017-07-07"), (2, "Pit: Dawn", "MOVIE", "2020-01-17"), (3, "Pit 2", "TV", "2022-07-06"),
              (4, "Pit 3", "MOVIE", "", {"status": "NOT_YET_RELEASED"}), (5, "Pit Recap", "MOVIE", "2019-01-04"),
              links=[(1, "SEQUEL", 2), (2, "SEQUEL", 3), (3, "SEQUEL", 4), (1, "SUMMARY", 5)])
    o = order(t, 3)
    assert (o.release, o.story, o.recaps) == ([1, 2, 3, 4], None, [5])
    assert o.entries[4].notes == ["No release date yet, so it's listed last"]
    # A pilot from before the show doesn't make a second order.
    t = world((1, "Hunt", "TV", "1999-10-16"), (2, "Hunt Pilot", "OVA", "1998-07-26"), links=[(1, "SIDE_STORY", 2)])
    o = order(t, 1)
    assert (o.release, o.story) == ([2, 1], None)


def test_what_the_links_leave_open_is_said():
    t = world((1, "Suit", "TV", "1979-04-07"), (2, "Suit Z", "TV", "1985-03-02"), (3, "Suit Hill", "OVA", "2017-06-23"),
              (4, "Suit Laplace", "MOVIE", "2018-11-30"), links=[(1, "SEQUEL", 2), (1, "SEQUEL", 3), (1, "SEQUEL", 4)])
    o = order(t, 1)
    assert o.story is None and o.unsettled
    assert o.entries[2].story_note is None
    assert o.entries[3].story_note == "Not clear if this comes before or after Suit Z, so it's placed by release"
    # Links that go in a circle.
    t = world((1, "A", "TV", "2001"), (2, "B", "TV", "2002"), links=[(1, "SEQUEL", 2), (2, "SEQUEL", 1)])
    o = order(t, 2)
    assert o.release == [1, 2] and o.unsettled
    assert "in a circle" in o.entries[2].story_note


def test_a_year_on_its_own_is_flagged_only_when_it_matters():
    t = world((1, "Orb", "TV", "1989-04-26"), (2, "Orb: World", "OVA", "1992"), (3, "Orb: Android", "MOVIE", "1992-07-11"),
              (4, "Orb: Party", "OVA", "1999"), links=[(1, "SIDE_STORY", x) for x in (2, 3, 4)])
    o = order(t, 1)
    assert o.release == [1, 3, 2, 4]
    assert o.entries[2].notes[-1] == "Only the year is known, so its place within 1992 may be off"
    assert o.entries[4].notes == ["Side story to Orb"]


def test_a_spin_off_with_seasons_of_its_own_has_its_own_order():
    t = world((1, "Index", "TV", "2008-10-05"), (2, "Index 2", "TV", "2010-10-08"), (3, "Railgun", "TV", "2009-10-03"),
              (4, "Railgun S", "TV", "2013-04-12"), (5, "Railgun OVA", "OVA", "2010-09-26"),
              links=[(1, "SEQUEL", 2), (1, "SIDE_STORY", 3), (3, "SEQUEL", 4), (3, "SIDE_STORY", 5)])
    o = order(t, 2)
    assert (o.release, o.spinoffs) == ([1, 2], [3]) and o.entries[3].own_order
    for start in (3, 4, 5):
        o = order(t, start)
        assert (o.name, o.release, o.origins) == ("Railgun", [3, 5, 4], [1])


def test_another_version_is_one_card_named_after_its_first_season():
    # Steins;Gate: the other version hangs from the first by an OVA.
    t = world((1, "Gate", "TV", "2011-04-06"), (2, "Gate Zero: Divide", "OVA", "2015-12-03"), (3, "Gate Zero", "TV", "2018-04-12"),
              (4, "Gate Film Part 1", "MOVIE", "2014-11-22"), (5, "Gate Film Part 2", "MOVIE", "2015-06-27"), (6, "Gate 2", "TV", "2017-04-01"),
              (7, "Gate 2 Recap", "MOVIE", "2018-01-13"),
              links=[(1, "ALTERNATIVE", 2), (2, "SEQUEL", 3), (1, "SEQUEL", 6), (6, "SUMMARY", 7),
                     # Attack on Titan: recap movies in two parts that lead into another recap.
                     (1, "ALTERNATIVE", 4), (1, "ALTERNATIVE", 5), (4, "SEQUEL", 5), (5, "SEQUEL", 7)])
    o = order(t, 1)
    assert (o.release, o.recaps, o.versions) == ([1, 6], [7], [4, 3])
    assert o.entries[3].own_order


def test_loose_links_are_left_out_and_a_single_title_stands_alone():
    t = world((1, "Alone", "MOVIE", "2001-07-20"), (2, "Crossover", "TV", "2019-04-09"), links=[(2, "OTHER", 1)])
    o = order(t, 1)
    assert list(o.entries) == [1]
    m = {"id": 5, "title": {"romaji": "Song"}, "relations": {"edges": [
        {"relationType": "CHARACTER", "node": {"id": 6, "type": "ANIME", "format": "TV"}},
        {"relationType": "SOURCE", "node": {"id": 7, "type": "MANGA", "format": "MANGA"}},
        {"relationType": "PREQUEL", "node": {"id": 8, "type": "MANGA", "format": "MANGA"}},
        {"relationType": "SIDE_STORY", "node": {"id": 9, "type": "ANIME", "format": "MUSIC"}},
        {"relationType": "SEQUEL", "node": {"id": 10, "type": "ANIME", "format": "TV"}}]}}
    assert watch_order.title_from(m).links == [("SEQUEL", 10)]
    assert watch_order.title_from({**m, "isAdult": True}) is None
    assert watch_order.title_from({**m, "format": "MUSIC"}) is None


def test_a_runaway_series_stops():
    t = world(*((i, f"S{i}", "TV", f"{1000 + i}") for i in range(1, 60)), links=[(i, "SEQUEL", i + 1) for i in range(1, 59)])
    asked = []
    o = order(t, 1, asked)
    assert o.cut and len(asked) <= watch_order.MAX_ROUNDS and o.release[0] == 1


# ---------------------------------------------------------------- what you've seen

def eps(season, n, start):
    from datetime import date, timedelta
    y, m, d = map(int, start.split("-"))
    return [{"season": season, "episode": e + 1, "released": f"{date(y, m, d) + timedelta(days=7 * e)}T00:00:00.000Z"} for e in range(n)]


def test_which_episodes_are_whose_goes_by_when_they_aired():
    # Bleach: one AniList entry over many seasons, then a season in two parts.
    t = world((1, "Soul", "TV", "2004-10-05", {"episodes": 30}), (2, "Soul War", "TV", "2022-10-11", {"episodes": 13}),
              (3, "Soul War 2", "TV", "2023-07-08", {"episodes": 13}))
    ids = {1: Ids(["mal:1"], "tt1", {1}), 2: Ids(["mal:2"], "tt1", {2, 17}), 3: Ids(["mal:3"], "tt1", {2, 17})}
    second = [{**v, "episode": v["episode"] + 13} for v in eps(17, 13, "2023-07-08")]
    videos = eps(0, 3, "2005-01-01") + eps(1, 20, "2004-10-05") + eps(2, 10, "2005-03-01") + eps(17, 13, "2022-10-11") + second
    assert watch_order.shows_to_ask(t, ids) == ["tt1"]
    got = watch_order.places(t, ids, {"tt1": videos})
    assert got == {1: Place(first=(1, 1), last=(2, 10), count=30), 2: Place(first=(17, 1), last=(17, 13), count=13),
                   3: Place(first=(17, 14), last=(17, 26), count=13)}
    rows = [("tt1", f"tt1:17:{e}", 17, e) for e in range(1, 16)] + [("tt1", "tt1:0:1", 0, 1)]
    assert watch_order.seen(t[2], ids[2], got[2], rows) == {"seen": 13, "total": 13, "done": True, "known": True}
    assert watch_order.seen(t[3], ids[3], got[3], rows)["seen"] == 2
    assert watch_order.seen(t[1], ids[1], got[1], rows)["seen"] == 0
    # One episode fewer than AniList counts: still those, and 12 is all of it.
    short = watch_order.places(t, ids, {"tt1": videos[:-14] + second})
    assert short[2] == Place(first=(17, 1), last=(17, 12), count=12)
    assert watch_order.seen(t[2], ids[2], short[2], rows)["done"]
    # A next season with a date but not out yet isn't part of this one.
    t[4] = Title(id=4, name="Soul War 3", date=(2023, 12, 31), status="NOT_YET_RELEASED")
    more = watch_order.places(t, {**ids, 4: Ids(["mal:4"], "tt1", {2, 17})}, {"tt1": videos + eps(18, 1, "2023-12-31")})
    assert more[3].last == (17, 26) and 4 not in more
    del t[4]
    # Far too few: not guessed.
    assert 2 not in watch_order.places(t, ids, {"tt1": videos[:-20] + second})
    # No list, and the sites number it differently: said, not guessed.
    assert watch_order.places(t, ids, {}) == {}
    assert watch_order.seen(t[2], ids[2], None, rows) == {"seen": 0, "total": 13, "done": False, "known": False}


def test_season_numbers_do_when_there_is_no_episode_list():
    t = world((1, "Titan", "TV", "2013-04-07", {"episodes": 25}), (2, "Titan 3", "TV", "2018-07-23"), (3, "Titan 3 Part 2", "TV", "2019-04-29", {"episodes": 10}),
              (4, "Titan OVA", "OVA", "2013-12-09"), (5, "Titan Film", "MOVIE", "2014-11-22"))
    ids = {1: Ids(["mal:1"], "tt1", {1}), 2: Ids(["mal:2"], "tt1", {3}), 3: Ids(["mal:3"], "tt1", {3}), 4: Ids(["mal:4"], "tt1", {0}), 5: Ids(["mal:5"], "tt5", {0})}
    got = watch_order.places(t, ids, {})
    assert got[2] == Place(first=(3, 1), last=(3, 12)) and got[3] == Place(first=(3, 13), last=(3, 22))
    assert got[5].whole and 4 not in got
    assert watch_order.seen(t[5], ids[5], got[5], [("tt5", "tt5", None, None)])["done"]
    assert watch_order.seen(t[1], ids[1], got[1], [("mal:1", f"kitsu:9:{e}", None, e) for e in range(1, 26)])["done"]
    # Its page: the kind of id you came from, unless you've used another.
    assert watch_order.open_ids(ids[2], got[2], "tt", set()) == ["tt1", "mal:2"]
    assert watch_order.open_ids(ids[2], got[2], "tt", {"mal:2"}) == ["mal:2", "tt1"]
    assert watch_order.open_ids(ids[4], None, "tt", set()) == ["mal:4"]


def test_a_show_that_is_one_entry_counts_every_season():
    t = world((1, "Piece", "TV", "1999-10-20", {"episodes": None, "status": "RELEASING"}))
    ids = {1: Ids(["mal:21"], "tt1", set())}
    spot = watch_order.places(t, ids, {})[1]
    rows = [("tt1", f"tt1:{s}:{e}", s, e) for s in (1, 2) for e in (1, 2)] * 2
    assert watch_order.seen(t[1], ids[1], spot, rows) == {"seen": 4, "total": None, "done": False, "known": True}


# ---------------------------------------------------------------- the server

@pytest.fixture
def sites(monkeypatch):
    """AniList and the id map, serving GHOSTS (ids 101...) through the API."""
    state = {"asked": 0, "status": 200}

    def handler(req: httpx.Request) -> httpx.Response:
        if req.url.host == "arm.haglund.dev":
            p = req.url.params
            if req.url.path.endswith("/imdb"):
                known = {"tt0000001": [101, 102]}.get(p["id"])
                return httpx.Response(200, json=[{"anilist": i} for i in known or []])
            n = int(p["id"]) - {"myanimelist": 1000, "kitsu": 500}.get(p["source"], 0)
            if n - 100 not in GHOSTS:
                return httpx.Response(404)
            return httpx.Response(200, json={"anilist": n, "myanimelist": n + 1000, "kitsu": n + 500,
                                             "imdb": "tt0000001" if n in (101, 102) else None,
                                             "themoviedb-season": {101: 1, 102: 2}.get(n), "thetvdb-season": {101: 1, 102: 2}.get(n)})
        assert req.url.host == "graphql.anilist.co"
        state["asked"] += 1
        if state["status"] != 200:
            return httpx.Response(state["status"])
        media = []
        for i in json.loads(req.read())["variables"]["ids"]:
            t = GHOSTS[i - 100]
            media.append({"id": i, "idMal": i + 1000, "format": t.format, "status": t.status, "episodes": t.episodes, "duration": t.minutes,
                          "genres": ["Mystery"], "title": {"english": t.name}, "startDate": dict(zip(("year", "month", "day"), t.date)),
                          "coverImage": {"large": f"https://img/{i}.jpg"}, "relations": {"edges": [
                              {"relationType": k, "node": {"id": o + 100, "type": "ANIME", "format": GHOSTS[o].format}} for k, o in t.links]}})
        return httpx.Response(200, json={"data": {"Page": {"media": media}}})

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    monkeypatch.setattr(franchise, "_lock", asyncio.Lock())
    for cache in (franchise._titles, franchise._orders, franchise._starts, franchise._ids, browse._aliases):
        cache.clear()
    return state


def test_the_page_over_the_api(sites):
    with TestClient(app) as c:
        assert "watch-order" in c.get("/health").json()["features"]
        assert c.get("/watch-order/check", headers=AUTH, params={"id": "tt0000001"}).json() == {"available": True}
        assert sites["asked"] == 0  # two seasons under one id: no need to ask
        assert c.get("/watch-order/check", headers=AUTH, params={"id": "mal:1101"}).json() == {"available": True}
        assert c.get("/watch-order/check", headers=AUTH, params={"id": "tt0000009"}).json() == {"available": False}
        assert c.get("/watch-order", headers=AUTH, params={"id": "tt0000009"}).json() == {"found": False}
        for e in range(1, 13):
            c.post("/history", headers=AUTH, json={"video_id": f"tt0000001:2:{e}", "type": "series", "meta_id": "tt0000001", "season": 2, "episode": e})
        c.post("/history", headers=AUTH, json={"video_id": "mal:1105", "type": "movie", "meta_id": "mal:1105"})
        d = c.get("/watch-order", headers=AUTH, params={"id": "tt0000001"}).json()
        assert (d["found"], d["name"], d["start"]) == (True, "Ghosts", 101)
        assert d["release"] == [101, 102, 103, 104, 105, 108, 106] and d["story"][0] == 105
        assert d["sections"] == {"recaps": [107], "shorts": [109]}
        by = {e["key"]: e for e in d["entries"]}
        assert {k for k, e in by.items() if e["watched"]["done"]} == {102, 105}
        assert by[102]["ids"][0] == "tt0000001" and by[102]["first"] == [2, 1] and not by[102]["whole"]
        assert by[105]["ids"][0] == "mal:1105" and by[105]["type"] == "movie"
        assert by[103]["date"] == "2012-12-31" and by[103]["genres"] == ["Anime", "Mystery"]
        # Asked once; another profile sees the same order but not my history.
        n = sites["asked"]
        other = c.post("/users", headers=AUTH, json={"name": "Order test"}).json()["id"]
        d = c.get("/watch-order", headers={**AUTH, "X-Profile": str(other)}, params={"id": "kitsu:601"}).json()
        assert sites["asked"] == n and not any(e["watched"]["done"] for e in d["entries"])
        assert {e["key"]: e["ids"][0] for e in d["entries"]}[104] == "kitsu:604"
        c.delete(f"/users/{other}", headers=AUTH)
        for v in [f"tt0000001:2:{e}" for e in range(1, 13)] + ["mal:1105"]:
            c.delete(f"/watched/{v}", headers=AUTH)


def test_a_busy_anilist_is_said_and_asked_again(sites):
    with TestClient(app) as c:
        sites["status"] = 429
        r = c.get("/watch-order", headers=AUTH, params={"id": "mal:1101"})
        assert r.status_code == 502 and "AniList is busy, try again in a minute" in r.json()["detail"]
        sites["status"] = 200
        assert c.get("/watch-order", headers=AUTH, params={"id": "mal:1101"}).json()["found"]
