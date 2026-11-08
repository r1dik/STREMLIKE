from fastapi.testclient import TestClient
from sqlalchemy import text

from app.db import engine
from app.main import app, setup_database
from tests.conftest import TOKEN

OWNER = {"Authorization": f"Bearer {TOKEN}"}


def auth(token):
    return {"Authorization": f"Bearer {token}"}


def test_profiles_are_separate_and_logins_can_be_revoked():
    with TestClient(app) as c:
        me = c.get("/me", headers=OWNER).json()
        assert me["is_owner"] and me["is_admin"]

        friend = c.post("/users", headers=OWNER, json={"name": "Sam"}).json()
        ft = friend["token"]
        assert c.get("/me", headers=auth(ft)).json()["name"] == "Sam"

        # Friends can't manage logins
        assert c.get("/users", headers=auth(ft)).status_code == 403
        assert c.post("/users", headers=auth(ft), json={"name": "x"}).status_code == 403

        # Each person's progress, library, history and settings are their own
        c.put("/progress", headers=auth(ft), json={"video_id": "tt9999999", "type": "movie", "position": 500, "duration": 6000})
        c.put("/library/tt9999999", headers=auth(ft), json={"type": "movie", "title": "Friend Movie"})
        c.post("/history", headers=auth(ft), json={"video_id": "tt8888888", "type": "movie"})
        c.put("/settings/app", headers=auth(ft), json={"data": {"who": "sam"}})

        assert any(p["video_id"] == "tt9999999" for p in c.get("/continue-watching", headers=auth(ft)).json())
        assert not any(p["video_id"] == "tt9999999" for p in c.get("/continue-watching", headers=OWNER).json())
        assert not any(i["meta_id"] == "tt9999999" for i in c.get("/library", headers=OWNER).json())
        assert c.get("/watched/tt8888888", headers=OWNER).json()["watched"] == []
        assert c.get("/watched/tt8888888", headers=auth(ft)).json()["watched"] == ["tt8888888"]
        assert c.get("/settings/app", headers=auth(ft)).json()["data"] == {"who": "sam"}
        owner_settings = c.get("/settings/app", headers=OWNER)
        assert owner_settings.status_code == 404 or owner_settings.json()["data"] != {"who": "sam"}

        # Same video in progress for two people is fine
        c.put("/progress", headers=OWNER, json={"video_id": "tt9999999", "type": "movie", "position": 900, "duration": 6000})
        assert c.get("/progress/tt9999999", headers=auth(ft)).json()["position"] == 500
        assert c.get("/progress/tt9999999", headers=OWNER).json()["position"] == 900
        c.delete("/progress/tt9999999", headers=OWNER)

        # Skip times are shared
        c.put("/skips/tt7777777", headers=auth(ft), json={"kind": "intro", "start": 10, "end": 40})
        assert c.get("/skips/tt7777777", headers=OWNER).json()["intro"]["start"] == 10

        # Rename, new token, remove
        c.patch(f"/users/{friend['id']}", headers=OWNER, json={"name": "Samuel"})
        assert c.get("/me", headers=auth(ft)).json()["name"] == "Samuel"
        new = c.post(f"/users/{friend['id']}/token", headers=OWNER).json()["token"]
        assert c.get("/me", headers=auth(ft)).status_code == 401
        assert c.get("/me", headers=auth(new)).status_code == 200
        assert c.delete("/users/1", headers=OWNER).status_code == 400
        c.delete(f"/users/{friend['id']}", headers=OWNER)
        assert c.get("/me", headers=auth(new)).status_code == 401
        assert all(u["id"] != friend["id"] for u in c.get("/users", headers=OWNER).json())


def test_data_from_before_profiles_moves_to_the_owner():
    with TestClient(app) as c:
        with engine.begin() as conn:
            conn.execute(text("CREATE TABLE progress (video_id VARCHAR(128) PRIMARY KEY, meta_id VARCHAR(64), type VARCHAR(16), season INTEGER, episode INTEGER, position FLOAT, duration FLOAT, title VARCHAR(512), poster VARCHAR(1024), updated_at TIMESTAMP)"))
            conn.execute(text("INSERT INTO progress VALUES ('tt5555555', 'tt5555555', 'movie', NULL, NULL, 1200, 7000, 'Old Movie', NULL, CURRENT_TIMESTAMP)"))
            conn.execute(text("CREATE TABLE library (meta_id VARCHAR(64) PRIMARY KEY, type VARCHAR(16), title VARCHAR(512), poster VARCHAR(1024), added_at TIMESTAMP)"))
            conn.execute(text("INSERT INTO library VALUES ('tt5555555', 'movie', 'Old Movie', NULL, CURRENT_TIMESTAMP)"))
            conn.execute(text("CREATE TABLE history (id INTEGER PRIMARY KEY, video_id VARCHAR(128), meta_id VARCHAR(64), type VARCHAR(16), season INTEGER, episode INTEGER, title VARCHAR(512), poster VARCHAR(1024), watched_at TIMESTAMP)"))
            conn.execute(text("INSERT INTO history (video_id, meta_id, type, watched_at) VALUES ('tt4444444', 'tt4444444', 'movie', CURRENT_TIMESTAMP)"))
            conn.execute(text("CREATE TABLE settings (name VARCHAR(64) PRIMARY KEY, data TEXT, updated_at TIMESTAMP)"))
            conn.execute(text("""INSERT INTO settings VALUES ('old', '{"a": 1}', CURRENT_TIMESTAMP)"""))
        setup_database()
        setup_database()  # running again must not copy twice

        assert c.get("/progress/tt5555555", headers=OWNER).json()["position"] == 1200
        assert sum(i["meta_id"] == "tt5555555" for i in c.get("/library", headers=OWNER).json()) == 1
        assert c.get("/watched/tt4444444", headers=OWNER).json()["watched"] == ["tt4444444"]
        assert c.get("/settings/old", headers=OWNER).json()["data"] == {"a": 1}
