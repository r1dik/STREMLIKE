from datetime import datetime, timedelta, timezone

import httpx
from fastapi.testclient import TestClient

from app import brain, debrid
from app.main import app
from tests.conftest import TOKEN

AUTH = {"Authorization": f"Bearer {TOKEN}"}
HASH = "a" * 40
NOW = datetime(2026, 12, 20, 10, 0, tzinfo=timezone.utc)


def _iso(minutes_ago: int) -> str:
    return (NOW - timedelta(minutes=minutes_ago)).isoformat()


TORRENTS = [
    {"hash": "b" * 40, "name": "Old.Show.S01", "progress": 1, "download_finished": True,
     "created_at": _iso(600), "files": [{"short_name": "Old.Show.S01E01.mkv"}]},
    {"hash": HASH, "name": "Zoids.1999.S01.1080p", "progress": 0.42, "download_speed": 5_000_000,
     "eta": 180, "download_state": "downloading", "created_at": _iso(3),
     "files": [{"name": "Zoids.1999.S01.1080p/Zoids.S01E01.1080p.mkv", "short_name": "Zoids.S01E01.1080p.mkv"}]},
    {"hash": "c" * 40, "name": "Newest.Movie.2026.2160p", "progress": 0.05, "download_state": "metaDL",
     "created_at": _iso(1), "files": []},
]


def test_match_by_hash_file_and_guess():
    t, guessed = debrid.match_torrent(TORRENTS, hash_=HASH.upper(), now=NOW)
    assert t["name"] == "Zoids.1999.S01.1080p" and not guessed
    # Stored file info (no hash in the link): matched by the file name
    t, guessed = debrid.match_torrent(TORRENTS, filename="zoids.s01e01.1080p.mkv", now=NOW)
    assert t["hash"] == HASH and not guessed
    t, guessed = debrid.match_torrent(TORRENTS, filename="C:\\x\\Old.Show.S01E01.mkv", now=NOW)
    assert t["hash"] == "b" * 40
    # Nothing to go on: the newest unfinished one, marked as a guess
    t, guessed = debrid.match_torrent(TORRENTS, filename="Something.Else.mkv", now=NOW)
    assert t["hash"] == "c" * 40 and guessed
    # Guesses only look at recent downloads
    t, guessed = debrid.match_torrent(TORRENTS, now=NOW + timedelta(hours=2))
    assert t is None and not guessed


def test_describe_torrent():
    d = debrid.describe_torrent(TORRENTS[1], False)
    assert d["progress"] == 0.42 and d["speed"] == 5_000_000 and d["eta"] == 180
    assert d["state"] == "downloading" and not d["finished"]
    assert debrid.describe_torrent({"progress": 57, "download_state": "downloading"}, True)["progress"] == 0.57
    done = debrid.describe_torrent({"progress": 0.99, "download_state": "cached", "eta": 5}, False)
    assert done["finished"] and done["progress"] == 1.0 and done["eta"] is None


def test_progress_endpoint(monkeypatch):
    debrid._lists.clear()
    asked = []

    def handler(req: httpx.Request) -> httpx.Response:
        assert req.url.host == "api.torbox.app" and req.url.path == "/v1/api/torrents/mylist"
        asked.append(req.headers["authorization"])
        if req.headers["authorization"] == "Bearer badkey":
            return httpx.Response(403, json={"success": False})
        return httpx.Response(200, json={"success": True, "data": TORRENTS})

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    with TestClient(app) as c:
        assert "debrid-progress" in c.get("/health").json()["features"]
        c.put("/settings/app", headers=AUTH, json={"data": {}})
        assert c.get("/debrid/progress", headers=AUTH).json() == {"found": False, "reason": "no_key"}
        c.put("/settings/app", headers=AUTH, json={"data": {"torboxKey": "tb1"}})
        r = c.get(f"/debrid/progress?hash={HASH}", headers=AUTH).json()
        assert r["found"] and r["progress"] == 0.42 and r["eta"] == 180
        n = len(asked)
        r = c.get("/debrid/progress?file=Zoids.S01E01.1080p.mkv", headers=AUTH).json()
        assert r["found"] and not r["guessed"]
        assert len(asked) == n  # TorBox's list is shared for a few seconds
        assert c.get(f"/debrid/progress?hash={'d' * 40}&file=nope.mkv", headers=AUTH).json()["found"] in (True, False)

        # Friends' profiles don't read the main profile's TorBox list
        pal = c.post("/users", headers=AUTH, json={"name": "Pal2"}).json()
        code = c.post(f"/users/{pal['id']}/invite", headers=AUTH).json()["code"]
        key = c.post("/join", json={"code": code}).json()["token"]
        assert c.get("/debrid/progress", headers={"Authorization": f"Bearer {key}"}).status_code == 403
        # ...unless the owner lets them see uncached streams: exact matches
        # only, without the torrent's name
        c.patch(f"/users/{pal['id']}", headers=AUTH, json={"uncached": True})
        pal_h = {"Authorization": f"Bearer {key}"}
        r = c.get(f"/debrid/progress?hash={HASH}", headers=pal_h).json()
        assert r["found"] and r["progress"] == 0.42 and "name" not in r
        r = c.get(f"/debrid/progress?hash={'d' * 40}&file=nope.mkv", headers=pal_h).json()
        assert not r.get("guessed") and "name" not in r
        c.patch(f"/users/{pal['id']}", headers=AUTH, json={"uncached": False})
        assert c.get("/debrid/progress", headers=pal_h).status_code == 403

        debrid._lists.clear()
        c.put("/settings/app", headers=AUTH, json={"data": {"torboxKey": "badkey"}})
        assert c.get("/debrid/progress", headers=AUTH).json()["reason"] == "bad_key"
