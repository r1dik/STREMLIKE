import json

import httpx
from fastapi.testclient import TestClient

from app import brain
from app.main import app
from tests.conftest import TOKEN

AUTH = {"Authorization": f"Bearer {TOKEN}"}


def s(name, url="https://x/v.mkv", **hints):
    return {"name": name, "url": url, "behaviorHints": hints}


def test_rank_prefers_language_then_quality_rules():
    streams = [
        s("4K HDR DV ENG", filename="Show.S01E01.2160p.mkv"),
        s("1080p Japanese", filename="Show.S01E01.1080p-GRP.mkv"),
        s("1080p English", filename="Show.S01E01.1080p-GRP.mkv"),
        s("no link", url=""),
        s("720p ⏳ English"),
    ]
    order = brain.rank(streams, brain.Prefs(max_height=1080, audio="eng", skip_uncached=True))
    assert order[0] == 2  # English 1080p
    assert 3 not in order  # not playable
    assert order[-1] == 4  # uncached last
    assert order.index(1) > order.index(0)  # other language after over-cap


def test_release_memory_and_show_languages():
    streams = [s("1080p", filename="[Other] Show - 02.mkv"), s("1080p", filename="[SubsPlease] Show - 02.mkv")]
    settings = {
        "addonUrls": json.dumps(["https://a/manifest.json"]),
        "audioLang": "eng",
        "showLangs": json.dumps({"kitsu:1": {"a": "jpn"}}),
        "releaseMemory": json.dumps({"kitsu:1": {"g": "SubsPlease", "h": 1080}}),
    }
    addons, prefs, memory = brain.profile_setup(settings, "kitsu:1", 1080)
    assert addons == ["https://a/manifest.json"] and prefs.audio == "jpn"
    assert brain.rank(streams, prefs, memory)[0] == 1


def test_streams_endpoint_uses_the_profiles_addons(monkeypatch):
    hosts = []

    def handler(req: httpx.Request):
        hosts.append(req.url.host)
        if req.url.path.endswith("manifest.json"):
            if req.url.host == "broken":
                return httpx.Response(500)
            return httpx.Response(200, json={"id": "a", "name": "Addon A", "types": ["movie"], "resources": ["stream"],
                                             "idPrefixes": ["tt"]})
        return httpx.Response(200, json={"streams": [s("720p Spanish"), s("1080p English"),
                                                     s("2160p English [TB download] uncached"),
                                                     s("[RD+] 1080p English")]})

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    brain._manifests.clear()
    with TestClient(app) as c:
        assert "brain" in c.get("/health").json()["features"]
        c.put("/settings/app", headers=AUTH, json={"data": {
            "addonUrls": json.dumps(["https://a.example/manifest.json", "https://broken/manifest.json"]),
            "audioLang": "eng"}})
        r = c.get("/brain/streams", headers=AUTH, params={"type": "movie", "id": "tt123", "max_height": 1080}).json()
        names = [a["addon"] for a in r["addons"]]
        assert "Addon A" in names
        assert any(a["error"] for a in r["addons"])
        gi, si = r["ranked"][0]
        assert r["addons"][gi]["streams"][si]["name"] == "1080p English"

        # Another profile uses the main profile's addons, even with an old list of its own
        p = c.post("/users", headers=AUTH, json={"name": "Friend"}).json()
        fp = {**AUTH, "X-Profile": str(p["id"])}
        c.put("/settings/app", headers=fp, json={"data": {"addonUrls": json.dumps(["https://old.example/manifest.json"])}})
        hosts.clear()
        r2 = c.get("/brain/streams", headers=fp, params={"type": "movie", "id": "tt123"}).json()
        assert "Addon A" in [a["addon"] for a in r2["addons"]] and r2["ranked"]
        assert "a.example" in hosts and "old.example" not in hosts
        # The main profile sees uncached streams; a friend's profile never does
        main_names = [st["name"] for a in r["addons"] for st in a["streams"]]
        assert any("uncached" in n for n in main_names)
        c.patch(f"/users/{p['id']}", headers=AUTH, json={"friend": True})
        r3 = c.get("/brain/streams", headers=fp, params={"type": "movie", "id": "tt123"}).json()
        assert not any("uncached" in st["name"] for a in r3["addons"] for st in a["streams"])
        assert r3["hidden"].get("uncached")
        # Real-Debrid isn't hidden from friends unless the main profile hides it
        assert any("[RD" in st["name"] for a in r3["addons"] for st in a["streams"])
        # A service the main profile hides is hidden for every profile
        c.patch(f"/users/{p['id']}", headers=AUTH, json={"friend": False})
        c.put("/settings/app", headers=AUTH, json={"data": {
            "addonUrls": json.dumps(["https://a.example/manifest.json"]), "hiddenDebrid": json.dumps(["rd"])}})
        r4 = c.get("/brain/streams", headers=fp, params={"type": "movie", "id": "tt123"}).json()
        assert not any("[RD" in st["name"] for a in r4["addons"] for st in a["streams"]) and r4["hidden"]["rd"]

        # With sharing off, each profile has only its own addons again
        import app.main as m
        monkeypatch.setattr(m, "SHARE_ADDONS", False)
        c.put("/settings/app", headers=fp, json={"data": {"addonUrls": json.dumps(["https://old.example/manifest.json"])}})
        hosts.clear()
        c.get("/brain/streams", headers=fp, params={"type": "movie", "id": "tt123"})
        assert "old.example" in hosts and "a.example" not in hosts


def test_addon_proxy_only_for_the_profiles_addons_and_caches(monkeypatch):
    calls = []

    def handler(req: httpx.Request):
        calls.append(str(req.url))
        if req.url.path.endswith("manifest.json"):
            return httpx.Response(200, json={"id": "m", "name": "Meta", "resources": ["catalog", "meta"],
                                             "types": ["movie"], "catalogs": [
                                                 {"type": "movie", "id": "top"},
                                                 {"type": "movie", "id": "search", "extra": [{"name": "search", "isRequired": True}]}]})
        return httpx.Response(200, json={"metas": [{"id": "tt1", "type": "movie", "name": "A"}]})

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    brain._cache.clear()
    brain._manifests.clear()
    with TestClient(app) as c:
        c.put("/settings/app", headers=AUTH, json={"data": {"addonUrls": json.dumps(["https://meta.example/cfg"])}})
        url = "https://meta.example/cfg/catalog/movie/top.json"
        r = c.get("/brain/addon", headers=AUTH, params={"url": url})
        assert r.status_code == 200 and r.json()["metas"][0]["id"] == "tt1"
        c.get("/brain/addon", headers=AUTH, params={"url": url})
        assert calls.count(url) == 1  # second time from the cache

        # Not one of this profile's addons: refused
        assert c.get("/brain/addon", headers=AUTH, params={"url": "https://evil.example/x.json"}).status_code == 403
        assert c.get("/brain/addon", headers=AUTH,
                     params={"url": "https://meta.example/cfgother/manifest.json"}).status_code == 403

    # Background refresh fetches manifests and home catalogs (not search)
    import asyncio
    calls.clear()
    asyncio.run(brain.warm([["https://meta.example/cfg"]]))
    assert "https://meta.example/cfg/manifest.json" in calls
    assert url in calls
    assert not any("search" in u for u in calls)


def test_dual_audio_anime_counts_as_english():
    streams = [
        s("1080p 🇯🇵", filename="[SubsPlease] Show - 01 (1080p).mkv"),
        s("1080p 🇯🇵 Dual Audio", filename="[Group] Show - 01 [Dual Audio].mkv"),
        s("1080p 🇯🇵 Dub", filename="Show.S01E01.1080p.DUB.mkv"),
    ]
    order = brain.rank(streams, brain.Prefs(audio="eng"))
    assert order[0] in (1, 2) and order[-1] == 0
    # A Spanish dub stays Spanish
    assert "eng" not in brain.parse_languages(s("1080p 🇪🇸 Dub")).audio


def test_updates_through_server(monkeypatch):
    import app.main as m

    def handler(req: httpx.Request):
        if req.url.path.endswith("/releases/tags/latest"):
            assert req.headers["authorization"] == "Bearer ghp_test"
            return httpx.Response(200, json={"name": "Stream Player build 60", "assets": [
                {"name": "StreamPlayer-Windows.zip", "size": 3, "url": "https://api.github.com/a/1"},
                {"name": "StreamPlayer-Android.apk", "size": 5, "url": "https://api.github.com/a/2"}]})
        if req.url.host == "api.github.com":
            return httpx.Response(302, headers={"location": "https://objects.example/apk"})
        assert "authorization" not in req.headers  # never leak the token to the download host
        return httpx.Response(200, content=b"hello")

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    monkeypatch.setattr(m, "GITHUB_TOKEN", "ghp_test")
    with TestClient(app) as c:
        assert "updates" in c.get("/health").json()["features"]
        r = c.get("/updates/latest", headers=AUTH, params={"platform": "android"}).json()
        assert r == {"build": 60, "asset": "StreamPlayer-Android.apk", "size": 5}
        d = c.get("/updates/download/StreamPlayer-Android.apk", headers=AUTH)
        assert d.status_code == 200 and d.content == b"hello"
        assert c.get("/updates/download/../../etc", headers=AUTH).status_code == 404
        # First install: no login needed
        apk = c.get("/apk")
        assert apk.status_code == 200 and apk.content == b"hello"
        assert apk.headers["content-type"] == "application/vnd.android.package-archive"
        assert c.get("/app.apk").content == b"hello"
        h = c.head("/app.apk")
        assert h.status_code == 200 and h.headers["content-length"] == "5"
        assert c.get("/updates/latest", params={"platform": "android"}).status_code == 401


def test_new_episodes_for_followed_shows(monkeypatch):
    from datetime import datetime, timedelta, timezone

    now = datetime.now(timezone.utc)
    iso = lambda d: (now - timedelta(days=d)).isoformat().replace("+00:00", "Z")  # noqa: E731

    def handler(req: httpx.Request):
        if req.url.path.endswith("manifest.json"):
            return httpx.Response(200, json={"id": "m", "name": "Meta", "resources": ["meta"],
                                             "types": ["series"], "idPrefixes": ["tt"], "catalogs": []})
        return httpx.Response(200, json={"meta": {"id": "tt777", "name": "Show", "videos": [
            {"id": "tt777:1:1", "season": 1, "episode": 1, "title": "Old", "released": iso(30)},
            {"id": "tt777:1:2", "season": 1, "episode": 2, "title": "Seen", "released": iso(1)},
            {"id": "tt777:1:3", "season": 1, "episode": 3, "title": "New", "released": iso(1)},
            {"id": "tt777:1:4", "season": 1, "episode": 4, "title": "Future", "released": iso(-3)},
        ]}})

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    brain._cache.clear()
    brain._manifests.clear()
    with TestClient(app) as c:
        p = c.post("/users", headers=AUTH, json={"name": "Alerts"}).json()
        h = {**AUTH, "X-Profile": str(p["id"])}
        c.put("/settings/app", headers=h, json={"data": {"addonUrls": json.dumps(["https://meta.example/a"])}})
        c.put("/library/tt777", headers=h, json={"type": "series", "title": "Show"})
        c.post("/history", headers=h, json={"video_id": "tt777:1:2", "type": "series", "meta_id": "tt777"})
        eps = c.get("/alerts/new-episodes", headers=h, params={"days": 3}).json()
        assert [e["title"] for e in eps] == ["New"]
        assert eps[0]["video_id"] == "tt777:1:3" and eps[0]["name"] == "Show"
        # The Calendar's week: watched or not, upcoming too.
        week = c.get("/episodes/airing", headers=h, params={
            "start": (now - timedelta(days=2)).isoformat(), "end": (now + timedelta(days=5)).isoformat()}).json()
        assert [e["title"] for e in week] == ["Seen", "New", "Future"]
        assert c.get("/episodes/airing", headers=h, params={
            "start": now.isoformat(), "end": (now + timedelta(days=90)).isoformat()}).status_code == 400


def test_watch_together(monkeypatch):
    # The host's stream is Real-Debrid: guests should get a TorBox copy.
    def handler(req: httpx.Request):
        if req.url.path.endswith("manifest.json"):
            return httpx.Response(200, json={"id": "s", "name": "AIO", "types": ["series"], "resources": ["stream"],
                                             "idPrefixes": ["tt"]})
        return httpx.Response(200, json={"streams": [
            {"name": "[RD+] AIO 1080p", "url": "https://rd.example/1"},
            {"name": "[TB+] AIO 1080p", "url": "https://tb.example/1"},
        ]})

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    brain._manifests.clear()
    from app import party
    with TestClient(app) as c:
        c.put("/settings/app", headers=AUTH, json={"data": {"addonUrls": json.dumps(["https://aio.example/x"])}})
        host = c.post("/party", headers=AUTH, json={
            "type": "series", "meta_id": "tt9", "video_id": "tt9:1:1", "title": "Show S1E1",
            "stream": {"name": "[RD+] AIO 1080p", "url": "https://rd.example/1"}}).json()
        assert len(host["code"]) == 6 and host["host"] and host["stream"]["url"].startswith("https://rd.")
        assert "different copy" in (host["guest_note"] or "")

        # Wrong code, then right code (no API key needed)
        assert c.post("/party/join", json={"code": "000000" if host["code"] != "000000" else "111111"}).status_code == 404
        guest = c.post("/party/join", json={"code": host["code"], "name": "Sam"}).json()
        assert guest["stream"]["url"].startswith("https://tb.") and not guest["host"]

        hh = {"X-Party-Token": host["token"]}
        gh = {"X-Party-Token": guest["token"]}
        # Only the leader controls playback: a guest's play is ignored
        s = c.post(f"/party/{host['id']}/sync", headers=gh, json={"action": "play", "position": 100}).json()
        assert not s["playing"] and s["leader"] == host["members"][0]["name"]
        # The leader plays at 100s; the guest sees it
        s = c.post(f"/party/{host['id']}/sync", headers=hh, json={"action": "play", "position": 100}).json()
        assert s["playing"] and s["position"] == 100
        s2 = c.post(f"/party/{host['id']}/sync", headers=gh, json={}).json()
        assert s2["version"] == s["version"] and s2["playing"]
        assert {m["name"] for m in s2["members"]} >= {"Sam"}
        # Only the host changes episode / ends it
        load = {"type": "series", "meta_id": "tt9", "video_id": "tt9:1:2", "title": "S1E2",
                "stream": {"name": "[TB+] AIO", "url": "https://tb.example/2"}}
        assert c.post(f"/party/{host['id']}/load", headers={**AUTH, **gh}, json=load).status_code == 403
        r = c.post(f"/party/{host['id']}/load", headers={**AUTH, **hh}, json=load).json()
        assert r["video_id"] == "tt9:1:2" and not r["playing"]
        assert c.post(f"/party/{host['id']}/sync", headers=gh, json={}).json()["stream"]["url"].endswith("/2")
        # A random token can't get in
        assert c.post(f"/party/{host['id']}/sync", headers={"X-Party-Token": "nope"}, json={}).status_code == 404
        c.post(f"/party/{host['id']}/end", headers=hh)
        assert c.post(f"/party/{host['id']}/sync", headers=gh, json={}).json()["ended"] is True
        party.cleanup()
        assert c.post(f"/party/{host['id']}/sync", headers=gh, json={}).status_code == 404


def test_watch_together_lobby_and_waiting(monkeypatch):
    from app import party
    with TestClient(app) as c:
        # A lobby: no title yet
        host = c.post("/party", headers=AUTH, json={}).json()
        assert host["lobby"] and host["video_id"] == ""
        guest = c.post("/party/join", json={"code": host["code"], "name": "Sam"}).json()
        assert guest["lobby"]
        hh = {"X-Party-Token": host["token"]}
        gh = {"X-Party-Token": guest["token"]}
        url = f"/party/{host['id']}"
        load = {"type": "movie", "meta_id": "tt5", "video_id": "tt5", "title": "Film",
                "stream": {"name": "[TB+] AIO", "url": "https://tb.example/5"}}
        assert not c.post(f"{url}/load", headers={**AUTH, **hh}, json=load).json()["lobby"]
        # The guest's player loads; the leader sees them ready
        c.post(f"{url}/sync", headers=gh, json={"video_id": "tt5", "ready": True, "buffering": False})
        s = c.post(f"{url}/sync", headers=hh, json={"video_id": "tt5", "ready": True})
        assert [m["ready"] for m in s.json()["members"] if m["name"] == "Sam"] == [True]
        # Start together a moment from now: position doesn't move before then
        s = c.post(f"{url}/sync", headers=hh, json={"action": "play", "position": 0, "delay_ms": 2000}).json()
        assert s["playing"] and s["at"] > s["now"]
        # The guest's video loads for a while: everyone waits for them
        t = [1000.0]
        monkeypatch.setattr(party.time, "monotonic", lambda: t[0])
        c.post(f"{url}/sync", headers=gh, json={"video_id": "tt5", "buffering": True})
        t[0] += 1.5
        c.post(f"{url}/sync", headers=hh, json={})  # host checks in (keeps the session alive)
        s = c.post(f"{url}/sync", headers=gh, json={"video_id": "tt5", "buffering": True}).json()
        assert s["held"] and s["waiting_for"] == ["Sam"]
        # Loaded again: carry on
        s = c.post(f"{url}/sync", headers=gh, json={"video_id": "tt5", "buffering": False}).json()
        assert not s["held"] and s["playing"]
        # Stuck too long: stop waiting for them
        c.post(f"{url}/sync", headers=gh, json={"video_id": "tt5", "buffering": True})
        t[0] += party.HOLD_MAX + 1
        c.post(f"{url}/sync", headers=hh, json={})
        assert not c.post(f"{url}/sync", headers=gh, json={"video_id": "tt5", "buffering": True}).json()["held"]
        # The leader's real position re-anchors the shared one
        p = party._parties[host["id"]]
        p.at = party.now_ms() - 1000
        c.post(f"{url}/sync", headers=hh, json={"video_id": "tt5", "position": 42.0})
        assert abs(p.expected_position() - 42.0) < 0.5
        c.post(f"{url}/end", headers=hh)
        party.cleanup()


def test_completed_shows_and_new_seasons(monkeypatch):
    from datetime import datetime, timedelta, timezone

    from app import seasons

    now = datetime.now(timezone.utc)
    iso = lambda d: (now - timedelta(days=d)).isoformat().replace("+00:00", "Z")  # noqa: E731
    old = {"videos": [{"id": "tt1:1:1", "season": 1, "released": iso(100)},
                      {"id": "tt1:1:2", "season": 1, "released": iso(93)}]}
    # Finished everything, quiet for months: completes by itself
    assert seasons.decide({"status": "watching"}, old, {"tt1:1:1", "tt1:1:2"}, now)["status"] == "completed"
    # Not if an episode is unwatched, or one is still coming
    assert seasons.decide({"status": "watching"}, old, {"tt1:1:1"}, now) is None
    soon = {"videos": old["videos"] + [{"id": "tt1:1:3", "season": 1, "released": iso(-5)}]}
    assert seasons.decide({"status": "watching"}, soon, {"tt1:1:1", "tt1:1:2"}, now) is None
    # Completed, then season 2 airs: back to watching as a new season
    s2 = {"videos": old["videos"] + [{"id": "tt1:2:1", "season": 2, "released": iso(2)}]}
    done = {"status": "completed", "completed_at": now - timedelta(days=30)}
    assert seasons.decide(done, s2, {"tt1:1:1", "tt1:1:2"}, now) == {"status": "watching", "note": "New season"}
    # Old unwatched episodes don't bring a completed show back
    assert seasons.decide(done, old, set(), now) is None

    # Anime listed per season (kitsu ids): the sequel gets added
    def handler(req: httpx.Request):
        u = str(req.url)
        if req.url.path.endswith("manifest.json"):
            return httpx.Response(200, json={"id": "m", "name": "Meta", "resources": ["meta"], "types": ["anime", "series"],
                                             "idPrefixes": ["kitsu:"], "catalogs": []})
        if "arm.haglund.dev" in u:
            if "source=kitsu" in u:
                return httpx.Response(200, json={"anilist": 100, "kitsu": 11})
            return httpx.Response(200, json={"anilist": 200, "kitsu": 22})
        if "graphql.anilist.co" in u:
            return httpx.Response(200, json={"data": {"Media": {"relations": {"edges": [
                {"relationType": "SEQUEL", "node": {"id": 200, "format": "TV", "status": "RELEASING",
                                                     "startDate": {"year": 2026, "month": 1, "day": 1},
                                                     "title": {"english": "Show Season 2"}}},
                {"relationType": "PREQUEL", "node": {"id": 50, "format": "TV", "status": "FINISHED", "startDate": {}}},
            ]}}}})
        if "/meta/" in u and "kitsu%3A22" in u or "/meta/anime/kitsu:22" in u:
            return httpx.Response(200, json={"meta": {"id": "kitsu:22", "name": "Show 2", "poster": "p2", "videos": []}})
        return httpx.Response(200, json={"meta": {"id": "kitsu:11", "name": "Show", "videos": [
            {"id": "kitsu:11:1", "season": 1, "released": iso(400)}]}})

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    brain._cache.clear()
    brain._manifests.clear()
    seasons._sequel_cache.clear()
    with TestClient(app) as c:
        p = c.post("/users", headers=AUTH, json={"name": "Anime"}).json()
        h = {**AUTH, "X-Profile": str(p["id"])}
        c.put("/settings/app", headers=h, json={"data": {"addonUrls": json.dumps(["https://meta.example/a"])}})
        c.put("/library/kitsu:11", headers=h, json={"type": "anime", "title": "Show"})
        assert c.get("/library", headers=h).json()[0]["status"] == "watching"
        r = c.patch("/library/kitsu:11", headers=h, json={"status": "completed"}).json()
        assert r["status"] == "completed" and r["completed_at"]
        ch = c.post("/library/recheck", headers=h, params={"force": True}).json()["changes"]
        assert any(x.get("add") and x["meta_id"] == "kitsu:22" for x in ch)
        lib = {i["meta_id"]: i for i in c.get("/library", headers=h).json()}
        assert lib["kitsu:22"]["status"] == "watching" and "New season" in lib["kitsu:22"]["note"]
        assert lib["kitsu:11"]["status"] == "completed"
        # Doesn't add it twice
        again = c.post("/library/recheck", headers=h, params={"force": True}).json()["changes"]
        assert not any(x.get("add") for x in again)


def test_poster_ratings_from_omdb_are_saved(monkeypatch):
    from app import ratings

    calls = []

    def handler(req: httpx.Request) -> httpx.Response:
        if req.url.host == "arm.haglund.dev":
            if req.url.path.endswith("/imdb"):
                return httpx.Response(200, json=[])
            return httpx.Response(200, json={"kitsu": 1, "imdb": "tt0213338"})
        if req.url.host == "graphql.anilist.co":
            return httpx.Response(200, json={"data": {"Page": {"media": []}}})
        assert req.url.host == "www.omdbapi.com"
        assert req.url.params["apikey"] == "k123"
        i = req.url.params["i"]
        calls.append(i)
        if i == "tt0000001":
            return httpx.Response(200, json={"Response": "False", "Error": "Incorrect IMDb ID."})
        return httpx.Response(200, json={
            "Response": "True", "imdbRating": "8.9",
            "Ratings": [{"Source": "Internet Movie Database", "Value": "8.9/10"},
                        {"Source": "Rotten Tomatoes", "Value": "94%"}],
        })

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    with TestClient(app) as c:
        # No key yet: nothing, and OMDb isn't asked.
        assert c.get("/ratings?ids=tt0133093", headers=AUTH).json()["ratings"] == {}
        assert calls == []
        c.put("/settings/app", headers=AUTH, json={"data": {"omdbKey": "k123"}})
        r = c.get("/ratings?ids=tt0133093,kitsu:1,tt0000001,tmdb:5", headers=AUTH).json()
        assert r["pending"] == []  # quick lookups finish within the wait
        r = r["ratings"]
        assert r["tt0133093"] == {"imdb": "8.9", "rt": 94}
        assert r["kitsu:1"] == {"imdb": "8.9", "rt": 94}  # anime mapped to its IMDb id
        assert "tt0000001" not in r and "tmdb:5" not in r
        n = len(calls)
        # Saved: asking again doesn't use up lookups (not-found ones too).
        again = c.get("/ratings?ids=tt0133093,tt0000001", headers=AUTH).json()["ratings"]
        assert again["tt0133093"]["rt"] == 94 and len(calls) == n


def test_ratings_from_mdblist_and_anilist(monkeypatch):
    from app import ratings

    seen = []

    def handler(req: httpx.Request) -> httpx.Response:
        if req.url.host == "arm.haglund.dev":
            if req.url.path.endswith("/imdb"):
                # Black Clover-style: an anime listed by its IMDb id, two seasons.
                return httpx.Response(200, json=[{"anilist": 97940}, {"anilist": 97941}]
                                      if req.url.params["id"] == "tt7441658" else [None])
            return httpx.Response(200, json={"kitsu": 7442, "anilist": 16498, "imdb": "tt2560140"})
        if req.url.host == "graphql.anilist.co":
            return httpx.Response(200, json={"data": {"Page": {"media": [
                {"id": 16498, "averageScore": 85}, {"id": 97940, "averageScore": 80}, {"id": 97941, "averageScore": 85}]}}})
        assert req.url.host == "api.mdblist.com" and req.url.params["apikey"] == "mdb1"
        seen.append(req.url.path)
        if req.url.path == "/imdb/movie/tt0944947":
            return httpx.Response(404, json={"error": "Not found"})
        return httpx.Response(200, json={"title": "x", "ratings": [
            {"source": "imdb", "value": 9.2, "score": 92},
            {"source": "tomatoes", "value": 89, "score": 89},
            {"source": "metacritic", "value": None},
        ]})

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    with TestClient(app) as c:
        # No keys at all: anime still get their AniList score.
        c.put("/settings/app", headers=AUTH, json={"data": {}})
        r = c.get("/ratings?ids=kitsu:7442", headers=AUTH).json()["ratings"]
        assert r["kitsu:7442"] == {"anilist": 85}
        assert seen == []
        # With MDBList: Rotten Tomatoes for shows too, looked up again.
        c.put("/settings/app", headers=AUTH, json={"data": {"mdblistKey": "mdb1"}})
        r = c.get("/ratings?ids=tt0944947,kitsu:7442,tt7441658", headers=AUTH).json()["ratings"]
        assert r["tt0944947"] == {"imdb": "9.2", "rt": 89}
        assert r["tt7441658"]["anilist"] == 82  # average of its seasons
        assert r["tt7441658"]["imdb"] == "9.2"
        assert r["kitsu:7442"] == {"imdb": "9.2", "rt": 89, "anilist": 85}
        assert "/imdb/movie/tt0944947" in seen and "/imdb/show/tt0944947" in seen
        assert "/imdb/show/tt2560140" in seen  # anime tries "show" first
        assert "/imdb/movie/tt2560140" not in seen


def test_parse_omdb_without_rotten_tomatoes():
    from app import ratings

    assert ratings.parse_omdb({"imdbRating": "N/A", "Ratings": []}) == (None, None)
    assert ratings.parse_omdb({"imdbRating": "7.1", "Ratings": [{"Source": "Metacritic", "Value": "60/100"}]}) == ("7.1", None)


def test_browse_catalogs(monkeypatch):
    from app import browse

    browse._cache.clear()
    tmdb_calls = []

    def handler(req: httpx.Request) -> httpx.Response:
        if req.url.host == "arm.haglund.dev":
            if req.url.params.get("id") == "21":
                return httpx.Response(200, json={"anilist": 21, "kitsu": 12, "myanimelist": 21, "imdb": "tt0388629"})
            return httpx.Response(200, json={})
        if req.url.host == "graphql.anilist.co":
            return httpx.Response(200, json={"data": {"Page": {"pageInfo": {"hasNextPage": True}, "media": [
                {"id": 21, "idMal": 21, "format": "TV", "seasonYear": 1999, "genres": ["Action"],
                 "title": {"english": "One Piece", "romaji": "One Piece"},
                 "coverImage": {"large": "https://img/op.jpg"}, "description": "Pirates"},
                {"id": 999, "idMal": None, "format": "MOVIE", "seasonYear": 2026, "genres": [],
                 "title": {"english": None, "romaji": "Shin Movie"}, "coverImage": {"large": "https://img/m.jpg"}},
            ]}}})
        assert req.url.host == "api.themoviedb.org"
        assert req.url.params["api_key"] == "tm1"
        tmdb_calls.append(req.url.path)
        if req.url.path == "/3/discover/tv":
            assert req.url.params["with_watch_providers"] == "8"
            return httpx.Response(200, json={"total_pages": 3, "results": [
                {"id": 66732, "name": "Stranger Things", "poster_path": "/st.jpg", "first_air_date": "2016-07-15",
                 "genre_ids": [18, 9648], "overview": "Kids"},
                {"id": 5, "name": "No IMDb", "poster_path": "/x.jpg"},
                {"id": 6, "name": "No poster", "poster_path": None},
            ]})
        if req.url.path == "/3/tv/66732/external_ids":
            return httpx.Response(200, json={"imdb_id": "tt4574334"})
        if req.url.path == "/3/tv/5/external_ids":
            return httpx.Response(200, json={"imdb_id": None})
        raise AssertionError(req.url.path)

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    with TestClient(app) as c:
        c.put("/settings/app", headers=AUTH, json={"data": {}})
        tabs = c.get("/browse", headers=AUTH).json()["tabs"]
        assert tabs[0]["key"] == "anime" and any(t["name"] == "HBO Max" for t in tabs)
        assert next(t for t in tabs if t["key"] == "netflix")["needs_tmdb"] is True
        # Services need a TMDB key; anime doesn't.
        assert c.get("/browse/netflix/popular_tv", headers=AUTH).status_code == 409
        a = c.get("/browse/anime/trending", headers=AUTH).json()
        assert a["more"] is True
        assert [i["id"] for i in a["items"]] == ["mal:21", "anilist:999"]
        assert a["items"][1]["type"] == "movie" and a["items"][0]["anime"]["mal"] == 21
        # Other ids for the same show, to match your library.
        assert a["items"][0]["aliases"] == ["kitsu:12", "tt0388629", "anilist:21"]

        c.put("/settings/app", headers=AUTH, json={"data": {"tmdbKey": "tm1"}})
        r = c.get("/browse/netflix/popular_tv", headers=AUTH).json()
        assert [i["id"] for i in r["items"]] == ["tt4574334"]  # no IMDb id / no poster: left out
        assert r["items"][0]["type"] == "series" and r["items"][0]["genres"] == ["Drama", "Mystery"]
        assert r["more"] is True
        # IMDb ids are saved: a new page of the same titles doesn't look them up again.
        browse._cache.clear()
        n = len(tmdb_calls)
        c.get("/browse/netflix/popular_tv", headers=AUTH)
        assert len(tmdb_calls) == n + 1  # just the list itself
        assert c.get("/browse/netflix/nope", headers=AUTH).status_code == 404


def test_truehd_ranked_lower():
    streams = [
        {"name": "1080p", "title": "Show.S01E01.1080p.BluRay.TrueHD.x265.mkv", "url": "http://a"},
        {"name": "1080p", "title": "Show.S01E01.1080p.BluRay.AAC.x265.mkv", "url": "http://b"},
    ]
    assert brain.rank(streams, brain.Prefs())[0] == 1
    # A device that plays TrueHD keeps the addon's order.
    assert brain.rank(streams, brain.Prefs(avoid_truehd=False))[0] == 0


def test_ratings_fall_back_to_omdb_when_mdblist_runs_out(monkeypatch):
    from app import ratings

    ratings._blocked.clear()

    def handler(req: httpx.Request) -> httpx.Response:
        if req.url.host == "arm.haglund.dev":
            return httpx.Response(200, json=[])
        if req.url.host == "api.mdblist.com":
            return httpx.Response(429, json={"error": "API Limit Reached!"})
        assert req.url.host == "www.omdbapi.com"
        return httpx.Response(200, json={"Response": "True", "imdbRating": "7.0",
                                          "Ratings": [{"Source": "Rotten Tomatoes", "Value": "70%"}]})

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    with TestClient(app) as c:
        c.put("/settings/app", headers=AUTH, json={"data": {"mdblistKey": "m", "omdbKey": "o"}})
        r = c.get("/ratings?ids=tt0111111", headers=AUTH).json()
        assert r["ratings"]["tt0111111"] == {"imdb": "7.0", "rt": 70}
        assert r["problem"] is None  # OMDb still works
    ratings._blocked.clear()


def test_server_search(monkeypatch):
    from app import browse

    browse._search_cache.clear()

    def handler(req: httpx.Request) -> httpx.Response:
        if req.url.host == "arm.haglund.dev":
            return httpx.Response(200, json={})
        if req.url.host == "graphql.anilist.co":
            body = req.read().decode()
            assert '"search": "naruto"' in body or '"search":"naruto"' in body
            return httpx.Response(200, json={"data": {"Page": {"pageInfo": {"hasNextPage": False}, "media": [
                {"id": 20, "idMal": 20, "format": "TV", "seasonYear": 2002, "genres": ["Action"],
                 "title": {"english": "Naruto", "romaji": "Naruto"}, "coverImage": {"large": "https://img/n.jpg"}},
            ]}}})
        assert req.url.host == "api.themoviedb.org"
        if req.url.path == "/3/search/movie":
            assert req.url.params["query"] == "naruto"
            return httpx.Response(200, json={"results": [
                {"id": 1, "title": "Naruto the Movie", "poster_path": "/m.jpg", "genre_ids": [16], "original_language": "ja"},
                {"id": 2, "title": "Naruto (live action)", "poster_path": "/l.jpg", "genre_ids": [28], "original_language": "en"},
            ]})
        if req.url.path == "/3/search/tv":
            return httpx.Response(200, json={"results": []})
        if req.url.path.endswith("/external_ids"):
            return httpx.Response(200, json={"imdb_id": f"tt000000{req.url.path.split('/')[3]}"})
        raise AssertionError(req.url.path)

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    with TestClient(app) as c:
        c.put("/settings/app", headers=AUTH, json={"data": {}})
        r = c.get("/search?q=naruto", headers=AUTH).json()
        assert [i["id"] for i in r["anime"]] == ["mal:20"]
        assert r["movies"] == [] and "TMDB" in r["problem"]  # no key: anime only

        browse._search_cache.clear()
        c.put("/settings/app", headers=AUTH, json={"data": {"tmdbKey": "tm1"}})
        r = c.get("/search?q=naruto", headers=AUTH).json()
        # Japanese animation is left to the Anime results.
        assert [i["name"] for i in r["movies"]] == ["Naruto (live action)"]
        assert r["movies"][0]["id"].startswith("tt") and "jp_animation" not in r["movies"][0]
        assert r["problem"] is None


def test_filler_list(monkeypatch):
    from app import filler

    filler._pages.clear()
    page = """<div class="filler"><span class="Label">Filler Episodes:</span>
      <span class="Episodes"><a href="#">29</a>, <a href="#">66</a>, <a href="#">123-125</a></span></div>
      <div class="mixed_canon/filler"><span class="Label">Mixed Canon/Filler Episodes:</span>
      <span class="Episodes"><a>2</a>, <a>8-9</a></span></div>"""
    asked = []

    def handler(req: httpx.Request) -> httpx.Response:
        asked.append(req.url.path)
        if req.url.path == "/shows/black-clover":
            return httpx.Response(200, text=page)
        return httpx.Response(404, text="Not found")

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    assert filler.slugs(["Black Clover: Sword of the Wizard King", "Frieren's Journey"]) == [
        "black-clover-sword-of-the-wizard-king", "frierens-journey"]
    with TestClient(app) as c:
        r = c.get("/filler?name=Black Clover Season 2&name=Black Clover", headers=AUTH).json()
        assert r == {"show": "black-clover", "filler": [29, 66, 123, 124, 125], "mixed": [2, 8, 9]}
        n = len(asked)
        assert c.get("/filler?name=Black Clover", headers=AUTH).json()["show"] == "black-clover"
        assert len(asked) == n  # remembered
        assert c.get("/filler?name=Not An Anime", headers=AUTH).json()["show"] is None
        assert c.get("/filler?names=Nope|Black Clover", headers=AUTH).json()["show"] == "black-clover"


def test_debrid_status(monkeypatch):
    from datetime import datetime, timedelta, timezone

    from app import debrid

    debrid._cache.clear()
    soon = (datetime.now(timezone.utc) + timedelta(days=5, hours=2)).isoformat()
    later = (datetime.now(timezone.utc) + timedelta(days=60, hours=2)).isoformat()

    def handler(req: httpx.Request) -> httpx.Response:
        if req.url.host == "api.torbox.app":
            assert req.headers["authorization"] == "Bearer tb1"
            return httpx.Response(200, json={"success": True, "data": {"plan": 1, "premium_expires_at": soon}})
        assert req.url.host == "api.real-debrid.com"
        if req.headers["authorization"] == "Bearer bad":
            return httpx.Response(401, json={"error": "bad_token"})
        return httpx.Response(200, json={"username": "x", "type": "premium", "expiration": later})

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    with TestClient(app) as c:
        c.put("/settings/app", headers=AUTH, json={"data": {}})
        assert c.get("/debrid", headers=AUTH).json() == {"accounts": []}
        c.put("/settings/app", headers=AUTH, json={"data": {"torboxKey": "tb1", "realdebridKey": "rd1"}})
        acc = {a["service"]: a for a in c.get("/debrid", headers=AUTH).json()["accounts"]}
        assert acc["TorBox"]["plan"] == "Essential" and acc["TorBox"]["days_left"] == 5 and acc["TorBox"]["warn"]
        assert acc["Real-Debrid"]["plan"] == "Premium" and acc["Real-Debrid"]["days_left"] == 60
        assert not acc["Real-Debrid"]["warn"]
        c.put("/settings/app", headers=AUTH, json={"data": {"realdebridKey": "bad"}})
        acc = c.get("/debrid", headers=AUTH).json()["accounts"]
        assert acc == [{"service": "Real-Debrid", "ok": False, "error": "Real-Debrid didn't accept the API key"}]


def test_hidden_and_expired_debrid_streams(monkeypatch):
    from app import debrid

    debrid._cache.clear()
    assert brain.stream_service({"name": "[RD⚡] AIOStreams 1080p"}) == "rd"
    assert brain.stream_service({"description": "🛠 [TB] CometTorz · iAHD"}) == "tb"
    assert brain.stream_service({"name": "1080p", "description": "Real-Debrid cached"}) == "rd"
    assert brain.stream_service({"name": "1080p BluRay"}) is None

    def handler(req: httpx.Request):
        if req.url.host == "api.real-debrid.com":
            return httpx.Response(200, json={"type": "free", "expiration": None})
        if req.url.path.endswith("manifest.json"):
            return httpx.Response(200, json={"id": "a", "name": "AIOStreams", "types": ["movie"],
                                             "resources": ["stream"], "idPrefixes": ["tt"]})
        return httpx.Response(200, json={"streams": [
            {"name": "[RD⚡] 2160p", "url": "http://rd"}, {"name": "[TB⚡] 1080p", "url": "http://tb"},
            {"name": "[AD+] 1080p", "url": "http://ad"}]})

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    brain._manifests.clear()
    with TestClient(app) as c:
        base = {"addonUrls": json.dumps(["https://aio.example/manifest.json"]), "hiddenDebrid": json.dumps(["ad"])}
        c.put("/settings/app", headers=AUTH, json={"data": base})
        r = c.get("/brain/streams", headers=AUTH, params={"type": "movie", "id": "tt1"}).json()
        assert [x["name"] for x in r["addons"][0]["streams"]] == ["[RD⚡] 2160p", "[TB⚡] 1080p"]
        assert r["hidden"] == {"ad": 1}
        # Real-Debrid key added and that account has run out: its streams go too.
        c.put("/settings/app", headers=AUTH, json={"data": {**base, "realdebridKey": "rd1"}})
        r = c.get("/brain/streams", headers=AUTH, params={"type": "movie", "id": "tt1"}).json()
        assert [x["name"] for x in r["addons"][0]["streams"]] == ["[TB⚡] 1080p"]
        assert r["hidden"] == {"rd": 1, "ad": 1}
        gi, si = r["ranked"][0]
        assert r["addons"][gi]["streams"][si]["name"] == "[TB⚡] 1080p"


def test_because_you_watched(monkeypatch):
    from app import browse

    browse._because_cache.clear()

    def handler(req: httpx.Request) -> httpx.Response:
        p = req.url.path
        if p == "/3/find/tt100":
            return httpx.Response(200, json={"tv_results": [{"id": 5, "name": "Severance"}], "movie_results": []})
        if p == "/3/find/tt200":
            return httpx.Response(200, json={"tv_results": [], "movie_results": [{"id": 7, "title": "Dune"}]})
        if p == "/3/tv/5/recommendations":
            return httpx.Response(200, json={"results": [
                {"id": i, "name": f"Show {i}", "poster_path": "/p.jpg", "genre_ids": [18]} for i in range(10, 16)]})
        if p == "/3/movie/7/recommendations":
            return httpx.Response(200, json={"results": [{"id": 30, "title": "Only one", "poster_path": "/p.jpg"}]})
        if p.endswith("/external_ids"):
            i = int(p.split("/")[3])
            return httpx.Response(200, json={"imdb_id": f"tt9{i}"})
        raise AssertionError(p)

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    with TestClient(app) as c:
        assert "because" in c.get("/health").json()["features"]
        c.put("/settings/app", headers=AUTH, json={"data": {"tmdbKey": "tm1"}})
        c.post("/history", headers=AUTH, json={"video_id": "tt100:1:1", "type": "series"})
        c.post("/history", headers=AUTH, json={"video_id": "tt911:1:1", "type": "series"})  # already seen: Show 11
        c.post("/history", headers=AUTH, json={"video_id": "tt200", "type": "movie"})  # newest, too few picks
        c.put("/library/tt912", headers=AUTH, json={"type": "series", "title": "Show 12"})
        rows = c.get("/because", headers=AUTH).json()["rows"]
        assert len(rows) == 1 and rows[0]["source"] == {"id": "tt100", "name": "Severance"}
        assert [i["id"] for i in rows[0]["items"]] == ["tt910", "tt913", "tt914", "tt915"]


def test_trailer_links(monkeypatch):
    from app import trailer

    trailer._cache.clear()
    calls = []

    def fake(yt_id):
        calls.append(yt_id)
        return {"url": f"https://video.example/{yt_id}", "height": 720, "headers": {}}

    monkeypatch.setattr(trailer, "_extract", fake)
    with TestClient(app) as c:
        assert "trailers" in c.get("/health").json()["features"]
        r = c.get("/trailer/dQw4w9WgXcQ", headers=AUTH)
        assert r.status_code == 200 and r.json()["url"].endswith("dQw4w9WgXcQ")
        c.get("/trailer/dQw4w9WgXcQ", headers=AUTH)
        assert calls == ["dQw4w9WgXcQ"]  # cached
        assert c.get("/trailer/bad id", headers=AUTH).status_code == 502
        assert c.get("/trailer/dQw4w9WgXcQ").status_code == 401


def test_updates_need_no_profile_pin(monkeypatch):
    # The main profile has a PIN: app updates (which send no profile) still work.
    with TestClient(app) as c:
        c.put("/users/1/pin", headers=AUTH, json={"pin": "1234"})
        assert c.get("/library", headers=AUTH).status_code == 423
        r = c.get("/updates/latest", headers=AUTH, params={"platform": "windows"})
        assert r.status_code != 423
        c.put("/users/1/pin", headers=AUTH, json={"pin": None, "current_pin": "1234"})


def test_watch_together_waits_for_someone_joining_mid_video(monkeypatch):
    from app import party
    with TestClient(app) as c:
        # Started from inside the player, already playing at 300 s
        host = c.post("/party", headers=AUTH, json={
            "type": "movie", "meta_id": "tt7", "video_id": "tt7", "title": "Film",
            "stream": {"name": "[TB+] AIO", "url": "https://tb.example/7"}}).json()
        hh = {"X-Party-Token": host["token"]}
        url = f"/party/{host['id']}"
        s = c.post(f"{url}/sync", headers=hh, json={"action": "play", "position": 300, "video_id": "tt7"}).json()
        assert s["playing"] and not s["held"]
        # A friend joins: everyone waits while their player opens and catches up
        guest = c.post("/party/join", json={"code": host["code"], "name": "Sam"}).json()
        gh = {"X-Party-Token": guest["token"]}
        s = c.post(f"{url}/sync", headers=gh, json={"video_id": "tt7", "ready": False, "buffering": True}).json()
        assert s["held"] and s["waiting_for"] == ["Sam"]
        held_at = s["position"]
        s = c.post(f"{url}/sync", headers=hh, json={"video_id": "tt7", "position": held_at + 3}).json()
        assert s["held"] and s["position"] == held_at  # the leader's player doesn't move it while waiting
        # Loaded at the right spot: everyone starts again together, a moment from now
        s = c.post(f"{url}/sync", headers=gh, json={"video_id": "tt7", "ready": True, "buffering": False}).json()
        assert not s["held"] and s["playing"] and s["at"] > s["now"] and s["position"] == held_at
        # The leader pauses: the friend sees it on their next check-in
        c.post(f"{url}/sync", headers=hh, json={"action": "pause", "position": held_at + 10, "video_id": "tt7"})
        s = c.post(f"{url}/sync", headers=gh, json={"video_id": "tt7", "ready": True, "buffering": False}).json()
        assert not s["playing"] and s["position"] == held_at + 10
        # Playing again; a short stall (under a second) doesn't stop everyone
        c.post(f"{url}/sync", headers=hh, json={"action": "play", "position": held_at + 10, "video_id": "tt7"})
        s = c.post(f"{url}/sync", headers=gh, json={"video_id": "tt7", "ready": False, "buffering": True}).json()
        assert not s["held"]
        c.post(f"{url}/end", headers=hh)
        party.cleanup()


def test_watch_together_stops_waiting_for_someone_who_never_loads(monkeypatch):
    from app import party
    t = [5000.0]
    monkeypatch.setattr(party.time, "monotonic", lambda: t[0])
    with TestClient(app) as c:
        host = c.post("/party", headers=AUTH, json={
            "type": "movie", "meta_id": "tt8", "video_id": "tt8", "title": "Film",
            "stream": {"name": "[TB+] AIO", "url": "https://tb.example/8"}}).json()
        hh = {"X-Party-Token": host["token"]}
        url = f"/party/{host['id']}"
        c.post(f"{url}/sync", headers=hh, json={"action": "play", "position": 10, "video_id": "tt8"})
        guest = c.post("/party/join", json={"code": host["code"], "name": "Sam"}).json()
        gh = {"X-Party-Token": guest["token"]}
        # Still in the lobby (no player yet): waited for, but not forever
        assert c.post(f"{url}/sync", headers=gh, json={}).json()["held"]
        t[0] += party.LOAD_MAX + 1
        c.post(f"{url}/sync", headers=hh, json={"video_id": "tt8"})
        assert not c.post(f"{url}/sync", headers=gh, json={}).json()["held"]
        c.post(f"{url}/end", headers=hh)
        party.cleanup()


def sd(name, description):
    return {"name": name, "description": description, "url": "https://x/v.mkv"}


def test_small_capital_language_lines():
    # Zoids S01E01 as an AIOStreams SEL template shows it (Dec 20).
    assert brain.plain_text("✓ ᴊᴀ · ᴇɴ · sᴜʙ (ᴇɴ · ᴇɴᶠᵒʳᶜᵉᵈ)") == "✓ JA · EN · SUB (EN · EN forced)"
    both = brain.parse_languages(sd("1080ᴘ", "🛡 [TB] Library · Deka-Z\n✓ ᴊᴀ · ᴇɴ · sᴜʙ (ᴇɴ)"))
    assert both.audio == {"jpn", "eng"} and both.subs == {"eng"}
    dub = brain.parse_languages(sd("360ᴘ", "🛡 [TB] CometTorz · ass\n✓ ᴇɴ · ᴅᴜʙ\n» ᴅᴜʙs ᴏɴʟʏ"))
    assert dub.audio == {"eng"}
    raw = brain.parse_languages(sd("720ᴘ", "✓ ᴊᴀ\n» ᴀɴɪᴍᴇ ʀᴀᴡs ⁻¹⁰⁰⁰⁰"))
    assert raw.audio == {"jpn"}
    assert brain.language_line("IT") is None
    assert brain.parse_info(sd("2160ᴘ", "🎥 ʙʟᴜʀᴀʏ ʀᴇᴍᴜx\n📺 ᴅᴠ · ʜᴅʀ10")).height == 2160
    # English audio is ranked first for an English profile
    order = brain.rank([sd("720ᴘ", "✓ ᴊᴀ"), sd("480ᴘ", "✓ ᴇɴ · ᴅᴜʙ")],
                       brain.Prefs(audio="eng"))
    assert order[0] == 1
