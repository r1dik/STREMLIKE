import json
import re
import time

import httpx
import pytest
from fastapi.testclient import TestClient

from app import brain, channels, seasons, toonami
from app.main import app
from app.models import Channel, ChannelSlot
from tests.conftest import TOKEN

AUTH = {"Authorization": f"Bearer {TOKEN}"}
HOUR, DAY = 3600, 86400
NOON = 1_798_459_200  # 2026-12-28 12:00 UTC


def stream(name, **more):
    return {"name": name, "url": f"https://media/{name.replace(' ', '_')}.mkv", **more}


EN = [stream("[TB⚡] Addon 1080p Dual Audio")]


@pytest.fixture
def world(monkeypatch):
    """An addon with details and streams for any title, and the id site.
    Everything asked is noted; streams can be set per show."""
    state = {
        "asked": [], "now": NOON, "unknown": set(), "addon_down": False,
        # show id -> streams (every other show has an English one)
        "streams": {}, "episodes": {}, "minutes": {},
    }

    def handler(req: httpx.Request) -> httpx.Response:
        path = req.url.path
        if req.url.host == "arm.haglund.dev":
            mal = req.url.params["id"]
            return httpx.Response(200, json={"kitsu": int(mal) + 100000, "imdb": f"tt9{int(mal):06d}", "myanimelist": int(mal)})
        assert req.url.host == "addon", req.url
        if path == "/manifest.json":
            return httpx.Response(200, json={"id": "a", "name": "Addon", "resources": ["meta", "stream"], "types": ["series", "movie"],
                                             "idPrefixes": ["tt", "kitsu:", "mal:"]})
        m = re.fullmatch(r"/(meta|stream)/(\w+)/(.+)\.json", path)
        kind, type_, id_ = m.groups()
        if kind == "meta":
            if id_ in state["unknown"]:
                return httpx.Response(404)
            minutes = state["minutes"].get(id_, 24)
            meta = {"id": id_, "type": type_, "name": f"Show {id_}", "poster": f"https://p/{id_}.jpg", "runtime": f"{minutes} min"}
            if type_ == "series":
                sep = ":1:" if id_.startswith("tt") else ":"
                meta["videos"] = [{"id": f"{id_}{sep}{e}", "season": 9 if id_ == "tt0168366" else 1, "episode": e, "title": f"Part {e}",
                                   "released": "2000-01-01T00:00:00Z"} for e in range(1, state["episodes"].get(id_, 26) + 1)]
            return httpx.Response(200, json={"meta": meta})
        state["asked"].append(id_)
        if state["addon_down"]:
            return httpx.Response(500)
        show = next((k for k in state["streams"] if id_ == k or id_.startswith(k + ":")), None)
        got = state["streams"][show] if show else EN
        return httpx.Response(200, json={"streams": got(id_) if callable(got) else got})

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    monkeypatch.setattr(channels, "now_s", lambda: state["now"])
    monkeypatch.setattr(channels, "PAUSE", 0)
    for cache in (brain._cache, brain._manifests, channels._found, channels._put_off, channels._screen, channels._bad):
        cache.clear()
    return state


@pytest.fixture
def c(world):
    with TestClient(app) as client:
        for ch in client.get("/channels", headers=AUTH).json()["channels"]:
            client.delete(f"/channels/{ch['id']}", headers=AUTH)
        client.put("/settings/app", headers=AUTH, json={"data": {"addonUrls": json.dumps(["https://addon/manifest.json"])}})
        yield client


def ready(c, channel_id):
    for _ in range(600):
        ch = c.get(f"/channels/{channel_id}", headers=AUTH).json()
        if not ch["loading"] and not ch["checking"] and channel_id not in channels._working:
            return ch
        time.sleep(0.02)
    raise AssertionError("never got ready")


def item(id_, name=None, **more):
    return {"id": id_, "type": "series", "name": name or id_, **more}


def from_list(c, items, name="Mine", **more):
    lst = c.post("/lists", headers=AUTH, json={"name": name, "items": items}).json()
    ch = c.post("/channels", headers=AUTH, json={"name": name, "list_id": lst["id"], **more}).json()
    return lst["id"], ready(c, ch["id"])


# ---------------------------------------------------------------- the order

def test_the_day_starts_at_four_where_you_watch():
    four_pm_michigan = channels.day_start(20000, -300)
    assert (four_pm_michigan - 300 * 60) % DAY == 16 * HOUR
    assert channels.day_of(four_pm_michigan, -300) == 20000
    assert channels.day_of(four_pm_michigan - 11 * 60, -300) == 20000  # a few minutes early is fine
    assert channels.day_of(four_pm_michigan - 13 * 60, -300) == 19999
    assert channels.day_of(four_pm_michigan + 23 * HOUR, -300) == 20000


def test_shows_keep_their_place_and_the_last_ones_take_turns():
    few = list(range(10))
    assert channels.day_order(few, 24, 1) == channels.day_order(few, 24, 2) == few
    many = list(range(65))  # 60 fit
    days = [channels.day_order(many, 24, d)[:60] for d in range(20000, 20002)]
    assert days[0][:55] == days[1][:55] == many[:55]
    assert set(days[0][55:]) | set(days[1][55:]) == set(range(55, 65))
    huge = list(range(150))
    seen = set()
    for d in range(3):
        seen |= set(channels.day_order(huge, 24, d)[:60])
    assert seen == set(huge)


def test_lengths_and_episode_lists():
    assert [channels.minutes_of(x) for x in ("24 min", "1h 45min", "1h", "0:23:30", "95", 22, "", None, "0 min")] == [
        24, 105, 60, 23, 95, 22, None, None, None]
    meta = {"id": "tt1", "type": "series", "runtime": "22m", "videos": [
        {"id": "tt1:0:1", "season": 0, "episode": 1}, {"id": "tt1:2:1", "season": 2, "episode": 1, "title": "B"},
        {"id": "tt1:1:2", "season": 1, "episode": 2}, {"id": "tt1:1:1", "season": 1, "episode": 1, "runtime": "44 min"},
        {"id": "tt1:3:1", "season": 3, "episode": 1, "released": "2999-01-01T00:00:00Z"}]}
    eps = channels.episodes_of(meta)
    assert channels.episodes_of({**meta, "runtime": "1 min"})[1][6] == 24  # not believable
    assert channels.episodes_of({**meta, "runtime": "1 min"}, minutes=5)[1][6] == 5
    assert [(e[0], e[6]) for e in eps] == [("tt1:1:1", 44), ("tt1:1:2", 22), ("tt1:2:1", 22)]
    assert [e[0] for e in channels.episodes_of(meta, season=2)] == ["tt1:2:1"]


def test_only_ready_streams_in_your_language():
    fits = channels.fits
    assert fits(stream("[TB⚡] Dual Audio"), "eng", True, True)
    assert not fits(stream("[TB⏳] Dual Audio"), "eng", True, True)  # would have to download
    assert not fits(stream("Plain 1080p"), "eng", True, True)  # anime that doesn't say: likely Japanese
    assert fits(stream("Plain 1080p"), "eng", False, True)
    assert not fits(stream("Japanese"), "eng", False, True)
    assert fits(stream("Japanese"), "eng", True, False)  # "any language" channel
    assert not fits({"name": "Torrent", "infoHash": "x"}, "eng", False, True)
    found = {"addons": [{"addon": "A", "streams": [stream("1080p English"), stream("[TB⚡] 720p English")]}], "ranked": [[0, 0], [0, 1]]}
    assert [s["stream"]["name"] for s in channels.pick(found, "eng", True, True)] == ["[TB⚡] 720p English", "1080p English"]


# ---------------------------------------------------------------- Toonami

def test_the_toonami_lineup():
    names = [s["name"] for s in toonami.SHOWS]
    assert len(names) == len(set(names)) >= 65
    ids = [json.dumps(s["sources"]) for s in channels.toonami_shows()]
    assert len(ids) == len(set(ids))
    keys = [s["key"] for s in channels.toonami_shows()]
    assert len(keys) == len(set(keys))
    by = {s["name"]: s for s in toonami.SHOWS}
    assert next(s for s in channels.toonami_shows() if s["name"] == "Star Wars: Clone Wars")["sources"][0][0]["minutes"] == 5
    assert by["Zoids: Chaotic Century"]["mal"] != by["Zoids: New Century Zero"]["mal"]
    assert len({by[n]["mal"][0] for n in ("Tenchi Muyo!", "Tenchi Universe", "Tenchi in Tokyo")}) == 3


def test_toonami_from_start_to_tomorrow(c, world):
    # Two shows with nothing usable: one only in Japanese, one not ready.
    ja = [stream("[TB⚡] Japanese")]
    world["streams"] = {"kitsu:100400": ja, "mal:400": ja, "tt9000400": ja, "tt0278238": [stream("[TB⏳] English")]}
    made = c.post("/channels", headers=AUTH, json={"name": "Toonami", "preset": "toonami", "tz": -300}).json()
    assert made["of"] == len(toonami.SHOWS)
    ch = ready(c, made["id"])
    status = {s["name"]: s["status"] for s in ch["lineup"]}
    assert status["Outlaw Star"] == status["Samurai Jack"] == "none"
    assert ch["shows"] == len(toonami.SHOWS) - 2
    # A whole day, back to back, from the programme that's on now.
    slots = ch["slots"]
    assert slots[0]["starts"] <= NOON < slots[0]["ends"]
    assert all(a["ends"] == b["starts"] for a, b in zip(slots, slots[1:]))
    assert slots[-1]["ends"] >= NOON + DAY
    assert not {"Outlaw Star", "Samurai Jack"} & {s["name"] for s in slots}
    # One show after another: nothing twice within hours.
    names = [s["name"] for s in slots]
    assert all(len(set(names[i:i + 20])) == 20 for i in range(len(names) - 20))
    # The best known ones start at 4 PM.
    four = channels.day_start(channels.day_of(NOON + 12 * HOUR, -300), -300)
    first = min((s for s in slots if s["starts"] >= four - 12 * 60), key=lambda s: s["starts"])
    assert first["name"] == "Dragon Ball Z"
    # Sailor Moon is several seasons in a row.
    assert next(s for s in ch["lineup"] if s["name"] == "Sailor Moon")["episodes"] == 4 * 26
    # The day after: same shows at the same time, one episode further.
    evening = [s for s in slots if four <= s["starts"] < four + 4 * HOUR]
    world["now"] = NOON + DAY
    again = c.get(f"/channels/{ch['id']}", headers=AUTH).json()["slots"]
    for s in evening:
        later = next(x for x in again if x["name"] == s["name"] and x["starts"] > s["starts"] + 12 * HOUR)
        assert abs(later["starts"] - s["starts"] - DAY) <= 30 * 60
        assert later["episode"] == s["episode"] + 1
    # Looked up once per show, not for the whole schedule.
    assert len(world["asked"]) < len(toonami.SHOWS) + 15


def test_a_channel_does_not_run_ahead_while_you_are_away(c, world):
    _, ch = from_list(c, [item(f"tt{i}") for i in range(100, 170)])
    first = ch["slots"][0]
    world["now"] = NOON + 10 * DAY
    slots = c.get(f"/channels/{ch['id']}", headers=AUTH).json()["slots"]
    assert slots[0]["starts"] <= world["now"] < slots[0]["ends"]
    assert max(s["episode"] for s in slots) <= first["episode"] + 2


# ---------------------------------------------------------------- watching

def tune(c, ch, **q):
    r = c.get(f"/channels/{ch['id']}/tune", headers=AUTH, params=q)
    assert r.status_code == 200, r.text
    return r.json()


def test_tuning_in_gives_the_programme_and_its_streams(c, world):
    _, ch = from_list(c, [item(f"tt{i}") for i in range(7700, 7710)])
    world["now"] += 300
    t = tune(c, ch, max_height=2160)
    assert t["slot"]["id"] == ch["slots"][0]["id"] and t["problem"] is None
    assert t["streams"][0]["addon"] == "Addon" and t["streams"][0]["stream"]["url"].startswith("https://media/")
    assert t["next"]["starts"] == t["slot"]["ends"]
    # The one after this.
    n = tune(c, ch, after=t["slot"]["id"])
    assert n["slot"]["id"] == t["next"]["id"]
    # Away for an hour: back to what's on, not to where you left.
    world["now"] += HOUR
    back = tune(c, ch, after=t["slot"]["id"])["slot"]
    assert back["starts"] <= world["now"] < back["ends"]
    # Nothing of it lands in progress, history or the library.
    for path in ("/continue-watching", "/history", "/library", "/next-up"):
        assert not [x for x in c.get(path, headers=AUTH).json() if str(x["meta_id"]).startswith("tt77")]


def test_a_programme_that_cannot_play_is_swapped_and_the_guide_says_so(c, world):
    _, ch = from_list(c, [item(f"tt{i}", f"Show {i}") for i in range(300, 306)])
    on = ch["slots"][0]
    # Its streams are gone since it was checked.
    world["streams"][on["meta_id"]] = []
    channels._found.clear()
    t = tune(c, ch)
    assert t["slot"]["id"] == on["id"] and t["streams"]
    assert t["slot"]["name"] != on["name"] and t["slot"]["instead"] == on["name"]
    guide = c.get(f"/channels/{ch['id']}", headers=AUTH).json()["slots"]
    assert guide[0]["name"] == t["slot"]["name"] and guide[0]["instead"] == on["name"]
    assert all(a["ends"] == b["starts"] for a, b in zip(guide, guide[1:]))
    # A stream that's there but wouldn't play on the device: another show.
    n = tune(c, ch, failed=t["slot"]["id"])
    assert n["slot"]["id"] == t["slot"]["id"] and n["slot"]["name"] != t["slot"]["name"] and n["streams"]


def test_only_this_episode_missing_moves_to_the_shows_next_one(c, world):
    _, ch = from_list(c, [item(f"tt{i}") for i in range(400, 406)])
    on = ch["slots"][0]
    world["streams"][on["meta_id"]] = lambda id_: [] if id_ == on["video_id"] else EN
    channels._found.clear()
    t = tune(c, ch)
    assert t["slot"]["meta_id"] == on["meta_id"] and t["slot"]["episode"] == on["episode"] + 1


def test_addons_down_is_said_and_nothing_is_thrown_off(c, world):
    _, ch = from_list(c, [item(f"tt{i}") for i in range(500, 505)])
    world["addon_down"] = True
    channels._found.clear()
    t = tune(c, ch)
    assert not t["streams"] and "didn't answer" in t["problem"]
    world["addon_down"] = False
    assert tune(c, ch)["streams"]
    assert c.get(f"/channels/{ch['id']}", headers=AUTH).json()["shows"] == 5


def test_the_schedule_follows_real_lengths(c, world):
    _, ch = from_list(c, [item(f"tt{i}") for i in range(600, 605)])
    a, b = ch["slots"][:2]
    r = c.post(f"/channels/{ch['id']}/slots/{a['id']}/length", headers=AUTH, json={"seconds": 1300}).json()
    assert r["ends"] == a["starts"] + 1300
    slots = c.get(f"/channels/{ch['id']}", headers=AUTH).json()["slots"]
    moved = next(s for s in slots if s["id"] == b["id"])
    assert moved["starts"] == a["starts"] + 1300 and moved["ends"] - moved["starts"] == b["ends"] - b["starts"]
    # Told once; and a programme that isn't on yet can't be changed.
    c.post(f"/channels/{ch['id']}/slots/{a['id']}/length", headers=AUTH, json={"seconds": 2000})
    c.post(f"/channels/{ch['id']}/slots/{b['id']}/length", headers=AUTH, json={"seconds": 2000})
    after = {s["id"]: s for s in c.get(f"/channels/{ch['id']}", headers=AUTH).json()["slots"]}
    assert after[b["id"]]["starts"] == moved["starts"] and after[b["id"]]["ends"] == moved["ends"]
    assert c.post(f"/channels/{ch['id']}/slots/999999/length", headers=AUTH, json={"seconds": 100}).status_code == 404


# ---------------------------------------------------------------- shows on it

def test_taking_shows_off_and_putting_them_back(c, world):
    _, ch = from_list(c, [item(f"tt{i}", f"S{i}") for i in range(700, 706)])
    on, off = ch["slots"][0], ch["slots"][1]["name"]
    show = next(s for s in ch["lineup"] if s["name"] == off)
    r = c.delete(f"/channels/{ch['id']}/shows/{show['id']}", headers=AUTH).json()
    assert r["slots"][0]["id"] == on["id"]  # what's on plays on
    assert off not in {s["name"] for s in r["slots"]} and r["shows"] == 5
    assert all(a["ends"] == b["starts"] for a, b in zip(r["slots"], r["slots"][1:]))
    r = c.post(f"/channels/{ch['id']}/shows/{show['id']}", headers=AUTH).json()
    assert off in {s["name"] for s in r["slots"]}
    assert min(s["episode"] for s in r["slots"] if s["name"] == off) == ch["slots"][1]["episode"]  # none skipped


def test_a_list_channel_follows_the_list(c, world):
    list_id, ch = from_list(c, [item("tt801"), item("tt802"), item("tt803", type="movie")])
    world["minutes"]["tt804"] = 50
    c.post(f"/lists/{list_id}/items", headers=AUTH, json={"items": [item("tt804")]})
    c.delete(f"/lists/{list_id}/items/tt801", headers=AUTH)
    ch = ready(c, ch["id"])
    assert {s["name"] for s in ch["lineup"]} == {"tt802", "tt803", "tt804"}
    later = {s["name"] for s in ch["slots"][1:]}
    assert later == {"tt802", "tt803", "tt804"}
    # Deleting the list leaves the channel as it was.
    c.delete(f"/lists/{list_id}", headers=AUTH)
    assert len(c.get(f"/channels/{ch['id']}", headers=AUTH).json()["lineup"]) == 3


def test_anime_falls_back_to_its_other_id(c, world):
    world["streams"]["kitsu:9"] = []
    items = [item("mal:9", "Some Anime", kind="anime", aliases=["kitsu:9", "tt909", "anilist:9"]), item("tt901")]
    _, ch = from_list(c, items)
    ids = {s["name"]: s["meta_id"] for s in ch["slots"][1:]}
    assert ids["Some Anime"] == "tt909"


def test_a_title_the_addons_do_not_know(c, world):
    world["unknown"].add("tt911")
    _, ch = from_list(c, [item("tt911"), item("tt912")])
    assert {s["name"]: s["status"] for s in ch["lineup"]} == {"tt911": "missing", "tt912": "ok"}
    assert {s["name"] for s in ch["slots"]} == {"tt912"}


def test_a_channel_from_a_typed_category(c, world, monkeypatch):
    async def find(key, text, kind="all"):
        return {"movies": [item("tt21", type="movie")], "shows": [item("tt22"), item("tt23")], "anime": [], "problem": None}
    monkeypatch.setattr(channels.categories, "find", find)
    made = c.post("/channels", headers=AUTH, json={"name": "Heists", "query": "heist shows"}).json()
    ch = ready(c, made["id"])
    assert [s["name"] for s in ch["lineup"]] == ["tt21", "tt22", "tt23"] and ch["query"] == "heist shows"
    movie = next(s for s in ch["slots"] if s["name"] == "tt21")
    assert movie["type"] == "movie" and movie["season"] is None


def test_settings_and_who_may_use_a_channel(c, world):
    world["streams"]["tt31"] = [stream("[TB⚡] Japanese")]
    items = [item("tt31", kind="anime"), item("tt32")]
    _, ch = from_list(c, items)
    assert ch["shows"] == 1
    assert c.patch(f"/channels/{ch['id']}", headers=AUTH, json={"name": " Night ", "my_audio": False}).json()["name"] == "Night"
    assert ready(c, ch["id"])["shows"] == 2
    kid = c.post("/users", headers=AUTH, json={"name": "Kid"}).json()["id"]
    other = {**AUTH, "X-Profile": str(kid)}
    assert c.get(f"/channels/{ch['id']}", headers=other).status_code == 404
    assert c.get("/channels", headers=other).json()["channels"] == []
    theirs = c.post("/channels", headers=other, json={"name": "T", "preset": "toonami"}).json()["id"]
    c.patch(f"/users/{kid}", headers=AUTH, json={"kids": True})
    assert c.get("/channels", headers=other).status_code == 403
    assert c.delete(f"/users/{kid}", headers=AUTH).status_code == 200
    with channels.SessionLocal() as db:
        assert db.get(Channel, theirs) is None
        assert not db.query(ChannelSlot).filter_by(channel_id=theirs).count()
    assert c.post("/channels", headers=AUTH, json={"name": "X"}).status_code == 422
    assert c.post("/channels", headers=AUTH, json={"name": "X", "list_id": 99999}).status_code == 404
    c.delete(f"/channels/{ch['id']}", headers=AUTH)
    assert c.get(f"/channels/{ch['id']}", headers=AUTH).status_code == 404
    assert "channels" in c.get("/health").json()["features"]
