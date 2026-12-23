from fastapi.testclient import TestClient
from sqlalchemy import text

from app.db import engine
from app.main import app, setup_database
from tests.conftest import TOKEN

OWNER = {"Authorization": f"Bearer {TOKEN}"}


def as_profile(pid):
    return {**OWNER, "X-Profile": str(pid)}


def test_profiles_are_separate():
    with TestClient(app) as c:
        me = c.get("/me", headers=OWNER).json()
        assert me["is_owner"]

        sam = c.post("/users", headers=OWNER, json={"name": "Sam"}).json()
        assert "token" not in sam
        sp = as_profile(sam["id"])
        assert c.get("/me", headers=sp).json()["name"] == "Sam"
        assert any(u["id"] == sam["id"] for u in c.get("/users", headers=sp).json())

        # No other logins: a random token is refused
        assert c.get("/me", headers={"Authorization": "Bearer nope"}).status_code == 401

        # Each profile's progress, library, history and settings are its own
        c.put("/progress", headers=sp, json={"video_id": "tt9999999", "type": "movie", "position": 500, "duration": 6000})
        c.put("/library/tt9999999", headers=sp, json={"type": "movie", "title": "Sam Movie"})
        c.post("/history", headers=sp, json={"video_id": "tt8888888", "type": "movie"})
        c.put("/settings/app", headers=sp, json={"data": {"who": "sam"}})

        assert any(p["video_id"] == "tt9999999" for p in c.get("/continue-watching", headers=sp).json())
        assert not any(p["video_id"] == "tt9999999" for p in c.get("/continue-watching", headers=OWNER).json())
        assert not any(i["meta_id"] == "tt9999999" for i in c.get("/library", headers=OWNER).json())
        assert c.get("/watched/tt8888888", headers=OWNER).json()["watched"] == []
        assert c.get("/watched/tt8888888", headers=sp).json()["watched"] == ["tt8888888"]
        assert c.get("/settings/app", headers=sp).json()["data"] == {"who": "sam"}

        c.put("/progress", headers=OWNER, json={"video_id": "tt9999999", "type": "movie", "position": 900, "duration": 6000})
        assert c.get("/progress/tt9999999", headers=sp).json()["position"] == 500
        assert c.get("/progress/tt9999999", headers=OWNER).json()["position"] == 900
        c.delete("/progress/tt9999999", headers=OWNER)

        # Skip times are shared
        c.put("/skips/tt7777777", headers=sp, json={"kind": "intro", "start": 10, "end": 40})
        assert c.get("/skips/tt7777777", headers=OWNER).json()["intro"]["start"] == 10

        # Rename, remove
        c.patch(f"/users/{sam['id']}", headers=OWNER, json={"name": "Samuel"})
        assert c.get("/me", headers=sp).json()["name"] == "Samuel"
        assert c.delete("/users/1", headers=OWNER).status_code == 400
        c.delete(f"/users/{sam['id']}", headers=OWNER)
        assert c.get("/me", headers=sp).status_code == 404
        assert all(u["id"] != sam["id"] for u in c.get("/users", headers=OWNER).json())


def test_main_profiles_addons_reach_every_profile():
    import json
    with TestClient(app) as c:
        assert "shared-addons" in c.get("/health").json()["features"]
        mine = json.dumps(["https://new.example/manifest.json"])
        c.put("/settings/app", headers=OWNER, json={"data": {"addonUrls": mine, "anilistToken": "owner-secret"}})
        pal = c.post("/users", headers=OWNER, json={"name": "Pal"}).json()
        pp = as_profile(pal["id"])

        # The friend's device still has the old list: it's told to use the main one
        r = c.put("/settings/app", headers=pp, json={"data": {
            "addonUrls": json.dumps(["https://old.example/manifest.json"]), "audioLang": "jpn"}}).json()
        assert r["shared"] == {"addonUrls": mine}
        # Only the main profile changes addons: the friend's list isn't even saved
        from app.db import SessionLocal
        from app.main import find_settings
        with SessionLocal() as db:
            assert "addonUrls" not in json.loads(find_settings(db, pal["id"], "app").data)
        got = c.get("/settings/app", headers=pp).json()
        assert got["data"] == {"addonUrls": mine, "audioLang": "jpn"}  # own options kept, no owner login
        # The main profile's own settings are untouched and get no "shared" note
        assert "shared" not in c.put("/settings/app", headers=OWNER, json={"data": {
            "addonUrls": mine, "anilistToken": "owner-secret"}}).json()
        assert c.get("/settings/app", headers=OWNER).json()["data"]["anilistToken"] == "owner-secret"

        # Devices see when the main list changes, and the friend's settings count as newer
        at1 = c.post("/remote/hello", headers=pp, json={"device_id": "pal-tv", "name": "TV", "receives": False}).json()["addons_at"]
        before = got["updated_at"]
        newer = json.dumps(["https://new.example/manifest.json", "https://more.example/manifest.json"])
        c.put("/settings/app", headers=OWNER, json={"data": {"addonUrls": newer}})
        at2 = c.post("/remote/hello", headers=pp, json={"device_id": "pal-tv", "name": "TV", "receives": False}).json()["addons_at"]
        assert at2 != at1
        got2 = c.get("/settings/app", headers=pp).json()
        assert got2["data"]["addonUrls"] == newer and got2["updated_at"] > before
        # Same list again: nothing changes for the other devices
        c.put("/settings/app", headers=OWNER, json={"data": {"addonUrls": newer, "audioLang": "eng"}})
        assert c.post("/remote/hello", headers=pp, json={"device_id": "pal-tv", "name": "TV", "receives": False}).json()["addons_at"] == at2
        c.delete(f"/users/{pal['id']}", headers=OWNER)


def test_data_from_before_profiles_moves_to_the_owner():
    with TestClient(app) as c:
        with engine.begin() as conn:
            conn.execute(text("CREATE TABLE progress (video_id VARCHAR(128) PRIMARY KEY, meta_id VARCHAR(64), type VARCHAR(16), season INTEGER, episode INTEGER, position FLOAT, duration FLOAT, title VARCHAR(512), poster VARCHAR(1024), updated_at TIMESTAMP)"))
            conn.execute(text("INSERT INTO progress VALUES ('tt5555555', 'tt5555555', 'movie', NULL, NULL, 1200, 7000, 'Old Movie', NULL, CURRENT_TIMESTAMP)"))
            conn.execute(text("CREATE TABLE library (meta_id VARCHAR(64) PRIMARY KEY, type VARCHAR(16), title VARCHAR(512), poster VARCHAR(1024), added_at TIMESTAMP)"))
            conn.execute(text("INSERT INTO library VALUES ('tt5555555', 'movie', 'Old Movie', NULL, CURRENT_TIMESTAMP)"))
            conn.execute(text("CREATE TABLE history (id INTEGER PRIMARY KEY, video_id VARCHAR(128), meta_id VARCHAR(64), type VARCHAR(16), season INTEGER, episode INTEGER, title VARCHAR(512), poster VARCHAR(1024), watched_at TIMESTAMP)"))
            conn.execute(text("INSERT INTO history (id, video_id, meta_id, type, watched_at) VALUES (1, 'tt4444444', 'tt4444444', 'movie', CURRENT_TIMESTAMP)"))
            conn.execute(text("CREATE TABLE settings (name VARCHAR(64) PRIMARY KEY, data TEXT, updated_at TIMESTAMP)"))
            conn.execute(text("""INSERT INTO settings VALUES ('old', '{"a": 1}', CURRENT_TIMESTAMP)"""))
        setup_database()
        setup_database()  # running again must not copy twice

        assert c.get("/progress/tt5555555", headers=OWNER).json()["position"] == 1200
        assert sum(i["meta_id"] == "tt5555555" for i in c.get("/library", headers=OWNER).json()) == 1
        assert c.get("/watched/tt4444444", headers=OWNER).json()["watched"] == ["tt4444444"]
        assert c.get("/settings/old", headers=OWNER).json()["data"] == {"a": 1}


def test_play_on_tv_commands():
    with TestClient(app) as c:
        tv = {"device_id": "tv-123", "name": "Living room", "kind": "tv"}
        phone = {"device_id": "ph-456", "name": "Phone", "kind": "phone", "receives": False}
        assert c.post("/remote/hello", headers=OWNER, json=tv).json()["commands"] == []
        c.post("/remote/hello", headers=OWNER, json=phone)
        devs = c.get("/remote/devices", headers=OWNER, params={"exclude": "ph-456"}).json()
        assert [d["name"] for d in devs] == ["Living room"]

        r = c.post("/remote/devices/tv-123/command", headers=OWNER,
                   json={"action": "play", "type": "series", "meta_id": "tt1", "video_id": "tt1:1:1"})
        assert r.status_code == 200
        c.post("/remote/devices/tv-123/command", headers=OWNER, json={"action": "seek", "seconds": -10})
        got = c.post("/remote/hello", headers=OWNER,
                     json={**tv, "state": {"title": "Show", "playing": True}}).json()["commands"]
        assert [g["action"] for g in got] == ["play", "seek"] and got[0]["profile_id"] == 1
        assert c.get("/remote/devices", headers=OWNER).json()[0]["state"]["title"] == "Show"
        # Picked up once only
        assert c.post("/remote/hello", headers=OWNER, json=tv).json()["commands"] == []
        assert c.post("/remote/devices/nope/command", headers=OWNER, json={"action": "pause"}).status_code == 404


def test_profile_pins_and_kids():
    with TestClient(app) as c:
        p = c.post("/users", headers=OWNER, json={"name": "Dad"}).json()
        dad = {**OWNER, "X-Profile": str(p["id"])}
        # Set a PIN: the reply has the key for this device
        r = c.put(f"/users/{p['id']}/pin", headers=OWNER, json={"pin": "1234"}).json()
        assert r["has_pin"] and r["key"]
        # Locked without the key, open with it
        assert c.get("/me", headers=dad).status_code == 423
        assert c.get("/me", headers={**dad, "X-Profile-Key": r["key"]}).json()["name"] == "Dad"
        # The list still works so a profile can be picked
        assert any(u["id"] == p["id"] and u["has_pin"] for u in c.get("/users", headers=OWNER).json())
        # Unlock with the PIN
        assert c.post(f"/users/{p['id']}/unlock", headers=OWNER, json={"pin": "0000"}).status_code == 403
        key = c.post(f"/users/{p['id']}/unlock", headers=OWNER, json={"pin": "1234"}).json()["key"]
        assert key == r["key"]
        # Changing needs the current PIN; the old key stops working
        assert c.put(f"/users/{p['id']}/pin", headers=OWNER, json={"pin": "5555"}).status_code == 403
        r2 = c.put(f"/users/{p['id']}/pin", headers=OWNER, json={"pin": "5555", "current_pin": "1234"}).json()
        assert c.get("/me", headers={**dad, "X-Profile-Key": key}).status_code == 423
        assert c.get("/me", headers={**dad, "X-Profile-Key": r2["key"]}).status_code == 200
        # Too many wrong tries are slowed down
        for _ in range(5):
            c.post(f"/users/{p['id']}/unlock", headers=OWNER, json={"pin": "9999"})
        assert c.post(f"/users/{p['id']}/unlock", headers=OWNER, json={"pin": "5555"}).status_code == 429
        # Remove it (needs the current PIN... but locked out for now, so reset the counter by hand)
        import app.main as m
        m._wrong_pins.clear()
        c.put(f"/users/{p['id']}/pin", headers=OWNER, json={"pin": None, "current_pin": "5555"})
        assert c.get("/me", headers=dad).status_code == 200

        # Kids profile: turning it off needs the main profile's PIN when it has one
        k = c.post("/users", headers=OWNER, json={"name": "Kid"}).json()
        assert c.patch(f"/users/{k['id']}", headers=OWNER, json={"kids": True, "kids_level": "older"}).json()["kids"]
        main_key = c.put("/users/1/pin", headers=OWNER, json={"pin": "4321"}).json()["key"]
        mk = {**OWNER, "X-Profile-Key": main_key}
        assert c.patch(f"/users/{k['id']}", headers=mk, json={"kids": False}).status_code == 403
        assert c.patch(f"/users/{k['id']}", headers=mk, json={"kids": False, "main_pin": "4321"}).json()["kids"] is False
        c.put("/users/1/pin", headers=OWNER, json={"pin": None, "current_pin": "4321"})
