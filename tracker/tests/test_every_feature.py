"""Things people do with the server that the other tests don't walk through:
each test goes through the real HTTP routes."""

import asyncio
from datetime import datetime, timedelta, timezone

import httpx
from fastapi.testclient import TestClient

from app import brain, browse, party, seasons
from app import main as server
from app.db import SessionLocal
from app.main import app
from app.models import HistoryItem
from tests.conftest import TOKEN

AUTH = {"Authorization": f"Bearer {TOKEN}"}


def profile(c, name):
    p = c.post("/users", headers=AUTH, json={"name": name}).json()
    return p["id"], {**AUTH, "X-Profile": str(p["id"])}


def watched_at(profile_id, video_id, when):
    with SessionLocal() as db:
        db.query(HistoryItem).filter_by(user_id=profile_id, video_id=video_id).update({"watched_at": when})
        db.commit()


# ---------- history, continue watching, next up ----------

def test_history_newest_first_and_one_entry_can_go():
    with TestClient(app) as c:
        pid, h = profile(c, "History")
        now = datetime.now(timezone.utc)
        for n in (1, 2, 3):
            c.post("/history", headers=h, json={"video_id": f"tt50:1:{n}", "type": "series"})
            watched_at(pid, f"tt50:1:{n}", now - timedelta(hours=5 - n))
        got = c.get("/history", headers=h).json()
        assert [x["video_id"] for x in got] == ["tt50:1:3", "tt50:1:2", "tt50:1:1"]
        assert len(c.get("/history?limit=2", headers=h).json()) == 2
        c.delete(f"/history/{got[0]['id']}", headers=h)
        assert [x["video_id"] for x in c.get("/history?meta_id=tt50", headers=h).json()] == ["tt50:1:2", "tt50:1:1"]
        # Not another profile's
        assert c.get("/history", headers={**AUTH, "X-Profile": str(profile(c, "Other")[0])}).json() == []


def test_history_latest_has_every_title_once():
    """Badges need titles watched long before the last 500 episodes too."""
    with TestClient(app) as c:
        pid, h = profile(c, "Long history")
        c.post("/history", headers=h, json={"video_id": "tt49", "type": "movie"})
        with SessionLocal() as db:
            db.add_all([HistoryItem(user_id=pid, video_id=f"tt48:1:{n}", meta_id="tt48", type="series", season=1, episode=n)
                        for n in range(1, 601)])
            db.commit()
        plain = c.get("/history?limit=500", headers=h).json()
        assert len(plain) == 500 and all(x["meta_id"] == "tt48" for x in plain)
        got = c.get("/history?limit=500&latest=true", headers=h).json()
        assert sorted((x["meta_id"], x["episode"]) for x in got) == [("tt48", 600), ("tt49", None)]


def test_continue_watching_keeps_the_latest_episode_per_show():
    with TestClient(app) as c:
        _, h = profile(c, "Resume")
        for ep, pos in ((1, 300), (2, 400)):
            c.put("/progress", headers=h, json={"video_id": f"tt51:1:{ep}", "type": "series", "position": pos, "duration": 1400})
        assert [p["video_id"] for p in c.get("/continue-watching", headers=h).json()] == ["tt51:1:2"]
        assert c.get("/progress/tt51:1:1", headers=h).json()["position"] == 300
        c.delete("/progress/tt51:1:2", headers=h)
        assert [p["video_id"] for p in c.get("/continue-watching", headers=h).json()] == ["tt51:1:1"]


def test_next_up_for_anime_episodes_without_a_season():
    """Casting saves "kitsu:52:3" with no season; the show still belongs in Next Up."""
    with TestClient(app) as c:
        _, h = profile(c, "Anime")
        for ep in (1, 2, 3):
            c.post("/history", headers=h, json={"video_id": f"kitsu:52:{ep}", "type": "series", "meta_id": "kitsu:52"})
        nu = c.get("/next-up", headers=h).json()
        assert [(n["meta_id"], n["last_season"], n["last_episode"]) for n in nu] == [("kitsu:52", 1, 3)]


def test_next_up_ignores_entries_without_an_episode_number():
    with TestClient(app) as c:
        _, h = profile(c, "NextUp")
        c.post("/history", headers=h, json={"video_id": "tt53:1:4", "type": "series"})
        c.post("/history", headers=h, json={"video_id": "tt53x", "type": "series", "meta_id": "tt53", "season": 1})
        nu = c.get("/next-up", headers=h).json()
        assert (nu[0]["last_season"], nu[0]["last_episode"]) == (1, 4)


# ---------- stats ----------

def test_stats_use_your_time_zone():
    """9 PM on Wednesday in New York is Thursday in UTC: it counts as Wednesday."""
    with TestClient(app) as c:
        pid, h = profile(c, "Stats")
        c.put("/progress", headers=h, json={"video_id": "tt54", "type": "movie", "position": 7100, "duration": 7200})
        # Wednesday 31 December 2025, 9 PM in New York
        watched_at(pid, "tt54", datetime(2026, 1, 1, 2, 0, tzinfo=timezone.utc))
        tz = "0:-300,1741503600:-240,1762063200:-300"
        s = c.get("/stats", headers=h, params={"tz": tz}).json()
        assert s["biggest_day"]["date"] == "2025-12-31" and s["years"] == [2025]
        assert s["by_weekday_hours"][2] == 2.0 and s["by_month_hours"][11] == 2.0
        # Summer time: 11:30 PM on 30 June
        watched_at(pid, "tt54", datetime(2025, 7, 1, 3, 30, tzinfo=timezone.utc))
        assert c.get("/stats", headers=h, params={"tz": tz}).json()["biggest_day"]["date"] == "2025-06-30"
        # Older apps don't send it; nonsense is ignored
        assert c.get("/stats", headers=h).json()["biggest_day"]["date"] == "2025-07-01"
        assert c.get("/stats", headers=h, params={"tz": "nope"}).json()["biggest_day"]["date"] == "2025-07-01"
        assert c.get("/stats", headers=h, params={"tz": tz, "year": 2025}).json()["movies"] == 1
        assert c.get("/stats", headers=h, params={"tz": tz, "year": 2026}).json()["movies"] == 0


# ---------- first install without a GitHub token ----------

def test_app_downloads_without_a_github_token(monkeypatch):
    import app.main as m
    monkeypatch.setattr(m, "GITHUB_TOKEN", "")
    with TestClient(app) as c:
        for path, name in (("/app.apk", "StreamPlayer-Android.apk"), ("/apk", "StreamPlayer-Android.apk"),
                           ("/windows", "StreamPlayer-Windows.zip")):
            for ask in (c.get, c.head):
                r = ask(path, follow_redirects=False)
                assert r.status_code in (302, 307)
                assert r.headers["location"] == f"https://github.com/r1dik/STREMLIKE/releases/download/latest/{name}"
        assert "updates" not in c.get("/health").json()["features"]


# ---------- watch together ----------

STREAM = {"url": "https://x/v.mkv", "name": "1080p"}


def test_playing_the_same_video_again_waits_for_everyone():
    with TestClient(app) as c:
        host = c.post("/party", headers=AUTH, json={"type": "movie", "meta_id": "tt1", "video_id": "tt1", "title": "A",
                                                    "stream": STREAM}).json()
        guest = c.post("/party/join", json={"code": host["code"], "name": "Sam"}).json()
        hp, gp = {**AUTH, "X-Party-Token": host["token"]}, {"X-Party-Token": guest["token"]}
        url = f"/party/{host['id']}"
        c.post(f"{url}/sync", headers=gp, json={"ready": True, "video_id": "tt1"})
        v = c.post(f"{url}/sync", headers=hp, json={"action": "play", "position": 0, "video_id": "tt1", "ready": True}).json()
        assert v["playing"] and not v["held"]
        # The host picks another copy of the same movie: the guest has to load it first
        c.post(f"{url}/load", headers=hp, json={"type": "movie", "meta_id": "tt1", "video_id": "tt1", "stream": STREAM})
        v = c.post(f"{url}/sync", headers=hp, json={"action": "play", "position": 0, "video_id": "tt1", "ready": True}).json()
        assert v["held"] and v["waiting_for"] == ["Sam"]
        c.post(f"{url}/sync", headers=gp, json={"ready": True, "buffering": False, "video_id": "tt1"})
        assert not c.post(f"{url}/sync", headers=hp, json={"ready": True, "video_id": "tt1"}).json()["held"]


def _party_of_two(c):
    host = c.post("/party", headers=AUTH, json={}).json()
    guest = c.post("/party/join", json={"code": host["code"], "name": "Sam"}).json()
    hp, gp = {**AUTH, "X-Party-Token": host["token"]}, {"X-Party-Token": guest["token"]}
    url = f"/party/{host['id']}"
    v = c.post(f"{url}/load", headers=hp, json={"type": "series", "meta_id": "tt1", "video_id": "tt1:1:1", "stream": STREAM}).json()
    assert v["waiting_start"] and not v["playing"]

    def sync(who, **body):
        return c.post(f"{url}/sync", headers=hp if who == "host" else gp, json={"video_id": "tt1:1:1", **body}).json()

    def marks(v):
        return {m["name"]: m["ready"] for m in v["members"] if not m["host"]}
    return url, hp, gp, sync, marks


def test_nothing_plays_until_the_leader_presses_play():
    with TestClient(app) as c:
        url, hp, gp, sync, marks = _party_of_two(c)
        assert marks(sync("guest", ready=False, buffering=True, position=0)) == {"Sam": False}
        sync("host", ready=True, buffering=False, position=0)
        # Everyone has a check mark: it still waits, and the guests are told so
        v = sync("guest", ready=True, buffering=False, position=0)
        assert marks(v) == {"Sam": True} and v["waiting_start"] and not v["playing"]
        # The leader moves to another spot: the check mark goes until it's loaded there
        v = sync("host", action="seek", position=300)
        assert marks(v) == {"Sam": False} and v["waiting_start"]
        assert marks(sync("guest", ready=True, buffering=False, position=0)) == {"Sam": False}
        assert marks(sync("guest", ready=True, buffering=False, position=300.2)) == {"Sam": True}
        # An older app doesn't say where it is
        assert marks(sync("guest", ready=True, buffering=False)) == {"Sam": True}
        # Back to the lobby: not loaded any more
        assert marks(sync("guest", ready=False, video_id="")) == {"Sam": False}
        sync("guest", ready=True, buffering=False, position=300)
        v = sync("host", action="play", position=300, delay_ms=2000)
        assert v["playing"] and not v["held"] and not v["waiting_start"] and v["at"] > v["now"]
        # Paused later on: that isn't waiting to start
        assert not sync("host", action="pause", position=310)["waiting_start"]
        # The next episode waits for Play again
        v = c.post(f"{url}/load", headers=hp, json={"type": "series", "meta_id": "tt1", "video_id": "tt1:1:2", "stream": STREAM}).json()
        assert v["waiting_start"] and not v["playing"] and marks(v) == {"Sam": False}
        c.post(f"{url}/end", headers=hp)


def test_starting_without_someone_who_never_loads():
    with TestClient(app) as c:
        url, hp, gp, sync, marks = _party_of_two(c)
        sync("host", ready=True, buffering=False, position=0)
        sync("guest", ready=False, buffering=True)
        # Without that, everyone would wait for them again
        assert sync("host", action="play", position=0)["held"]
        sync("host", action="pause", position=0)
        v = sync("host", action="play", position=0, without_waiting=True)
        assert v["playing"] and not v["held"]
        assert not sync("guest", ready=False, buffering=True)["held"]
        # Loaded after all: from now on they count again
        assert not sync("guest", ready=True, buffering=False, position=4)["held"]
        p = party._parties[url.split("/")[-1]]
        assert not any(m.left_out for m in p.members.values())
        # A guest can't use it
        sync("host", action="pause", position=5)
        assert not sync("guest", action="play", without_waiting=True)["playing"]
        c.post(f"{url}/end", headers=hp)


def test_a_guest_leaving_and_the_host_ending():
    with TestClient(app) as c:
        host = c.post("/party", headers=AUTH, json={}).json()
        assert host["lobby"]
        guest = c.post("/party/join", json={"code": host["code"], "name": "Sam"}).json()
        gp = {"X-Party-Token": guest["token"]}
        url = f"/party/{host['id']}"
        # Guests can't change what plays
        v = c.post(f"{url}/sync", headers=gp, json={"action": "play", "position": 50}).json()
        assert not v["playing"] and v["position"] == 0
        assert c.post(f"{url}/load", headers={**AUTH, **gp}, json={"type": "movie", "meta_id": "a", "video_id": "a",
                                                                   "stream": STREAM}).status_code == 403
        c.post(f"{url}/end", headers=gp)
        assert c.post(f"{url}/sync", headers=gp, json={}).status_code == 404
        hp = {"X-Party-Token": host["token"]}
        assert [m["name"] for m in c.post(f"{url}/sync", headers=hp, json={}).json()["members"]][:1] != ["Sam"]
        c.post(f"{url}/end", headers=hp)
        assert c.post("/party/join", json={"code": host["code"]}).status_code == 404


def test_guessing_party_codes_is_slowed_down():
    party._failed_joins.clear()
    with TestClient(app) as c:
        used = {p.code for p in party._parties.values()}
        wrong = next(f"{n:06d}" for n in range(1000) if f"{n:06d}" not in used)
        codes = [c.post("/party/join", json={"code": wrong}).status_code for _ in range(12)]
        assert codes[:10] == [404] * 10 and codes[-1] == 429
    party._failed_joins.clear()


# ---------- completed shows ----------

def test_a_failed_look_for_the_next_season_is_tried_again(monkeypatch):
    answers = [httpx.ConnectError("no internet")]

    def handler(req: httpx.Request):
        if answers:
            raise answers.pop()
        return httpx.Response(200, json={"data": {"Media": {"relations": {"edges": [{
            "relationType": "SEQUEL",
            "node": {"id": 9, "format": "TV", "status": "FINISHED", "startDate": {"year": 2020},
                     "title": {"english": "Season 2"}}}]}}}})

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    seasons._sequel_cache.clear()
    assert asyncio.run(seasons.sequels("anilist:8")) == []
    assert asyncio.run(seasons.sequels("anilist:8")) == [{"meta_id": "anilist:9", "name": "Season 2"}]
    seasons._sequel_cache.clear()


# ---------- pages, limits, profiles ----------

def test_the_servers_pages():
    with TestClient(app) as c:
        assert c.get("/", follow_redirects=False).headers["location"] == "/server"
        assert "Update now" in c.get("/server").text
        page = c.get("/join/ABCD-EFGH-<script>").text
        assert "/join/ABCD-EFGH-script" in page and "<script>" not in page


def test_settings_size_limit_and_unknown_settings():
    with TestClient(app) as c:
        _, h = profile(c, "Big")
        assert c.get("/settings/app", headers=h).status_code in (200, 404)
        assert c.put("/settings/app", headers=h, json={"data": {"x": "a" * 2_000_001}}).status_code == 413


def test_deleting_a_profile_deletes_everything_of_theirs():
    with TestClient(app) as c:
        pid, h = profile(c, "Gone")
        c.put("/library/tt60", headers=h, json={"type": "movie", "title": "X"})
        c.post("/history", headers=h, json={"video_id": "tt60", "type": "movie"})
        c.post("/lists", headers=h, json={"name": "L", "items": [{"id": "tt60", "type": "movie", "name": "X"}]})
        assert c.delete(f"/users/{pid}", headers=AUTH).status_code == 200
        assert c.get("/library", headers=h).status_code == 404
        with SessionLocal() as db:
            assert db.query(HistoryItem).filter_by(user_id=pid).count() == 0
        assert c.delete("/users/1", headers=AUTH).status_code == 400


def test_search_on_tv_and_who_sent_it():
    with TestClient(app) as c:
        pid, h = profile(c, "Phone")
        server._devices.clear()
        c.post("/remote/hello", headers=AUTH, json={"device_id": "tv-60", "name": "TV", "kind": "tv",
                                                    "state": {"title": "Film", "playing": True}})
        devs = c.get("/remote/devices?exclude=phone-60", headers=h).json()
        assert [d["state"]["title"] for d in devs if d["device_id"] == "tv-60"] == ["Film"]
        c.post("/remote/devices/tv-60/command", headers=h, json={"action": "search", "query": "alien"})
        c.post("/remote/devices/tv-60/command", headers=h, json={"action": "seek", "seconds": -10})
        got = c.post("/remote/hello", headers=AUTH, json={"device_id": "tv-60", "name": "TV", "kind": "tv"}).json()["commands"]
        assert [(g["action"], g["profile_id"]) for g in got] == [("search", pid), ("seek", pid)]
        assert c.post("/remote/devices/nobody/command", headers=h, json={"action": "stop"}).status_code == 404
        server._devices.clear()


# ---------- when AniList is busy ----------

def test_a_busy_anilist_is_said_plainly(monkeypatch):
    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(lambda r: httpx.Response(429))))
    browse._cache.clear()
    browse._search_cache.clear()
    with TestClient(app) as c:
        r = c.get("/browse/anime/trending", headers=AUTH)
        assert r.status_code == 502 and r.json()["detail"] == "Couldn't load this row: AniList is busy, try again in a minute"
        assert "AniList is busy" in c.get("/search?q=frieren", headers=AUTH).json()["problem"]
    # Not remembered as "no next season" either
    seasons._sequel_cache.clear()
    assert asyncio.run(seasons.sequels("anilist:8")) == [] and not seasons._sequel_cache
