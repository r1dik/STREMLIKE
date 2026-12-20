import json

from fastapi.testclient import TestClient

from app.main import app
from tests.conftest import TOKEN

OWNER = {"Authorization": f"Bearer {TOKEN}"}


def test_invite_gives_a_key_for_one_profile():
    with TestClient(app) as c:
        pal = c.post("/users", headers=OWNER, json={"name": "Pal"}).json()
        other = c.post("/users", headers=OWNER, json={"name": "Other"}).json()
        inv = c.post(f"/users/{pal['id']}/invite", headers=OWNER).json()
        code = inv["code"]
        assert len(code) == 14 and c.get("/users", headers=OWNER).json()[-2]["invite_pending"]
        assert "Join with an invite" in c.get(f"/join/{code}").text

        # Lower case and without dashes works too; only once
        joined = c.post("/join", json={"code": code.lower().replace("-", "")}).json()
        key = joined["token"]
        assert joined["profile"]["id"] == pal["id"] and key.startswith("spf_")
        assert joined["profile"]["is_friend"]  # invited = a friend's profile
        assert not other["is_friend"]
        assert c.post("/join", json={"code": code}).status_code == 404

        friend = {"Authorization": f"Bearer {key}"}
        # Always their own profile, whatever profile is asked for
        assert c.get("/me", headers=friend).json()["id"] == pal["id"]
        assert c.get("/me", headers={**friend, "X-Profile": "1"}).json()["id"] == pal["id"]
        assert c.get("/me", headers={**friend, "X-Profile": str(other["id"])}).json()["id"] == pal["id"]
        users = c.get("/users", headers=friend).json()
        assert [u["id"] for u in users] == [pal["id"]] and users[0]["is_friend_login"]

        # A friend can invite their own other devices (same key), not anyone else
        own = c.post(f"/users/{pal['id']}/invite", headers=friend)
        assert own.status_code == 200
        assert c.post("/join", json={"code": own.json()["code"]}).json()["token"] == key

        # Can't manage the server or other profiles
        for method, path in [("post", "/users"), ("delete", f"/users/{other['id']}"),
                             ("post", f"/users/{other['id']}/invite"), ("get", "/reports"),
                             ("post", "/server/update"), ("get", "/server-info")]:
            r = getattr(c, method)(path, headers=friend, **({"json": {"name": "x"}} if method == "post" else {}))
            assert r.status_code == 403, (method, path, r.status_code)
        assert c.put(f"/users/{other['id']}/pin", headers=friend, json={"pin": "1234"}).status_code == 403
        assert c.post("/users/1/unlock", headers=friend, json={"pin": "1234"}).status_code == 403
        # App updates still work for friends
        assert c.get("/updates/latest?platform=windows", headers=friend).status_code != 401

        # Their own settings save; the main profile's service keys are shared
        c.put("/settings/app", headers=OWNER, json={"data": {"tmdbKey": "owner-tmdb", "audioLang": "eng"}})
        r = c.put("/settings/app", headers=friend, json={"data": {"tmdbKey": "mine", "audioLang": "jpn"}}).json()
        assert r["shared"]["tmdbKey"] == "owner-tmdb"
        got = c.get("/settings/app", headers=friend).json()["data"]
        assert got["tmdbKey"] == "owner-tmdb" and got["audioLang"] == "jpn"

        # A second device with a new invite: both stay signed in
        code2 = c.post(f"/users/{pal['id']}/invite", headers=OWNER).json()["code"]
        assert c.post("/join", json={"code": code2}).json()["token"] == key
        assert c.get("/me", headers=friend).status_code == 200

        # Removing access signs the friend out; the profile stays
        assert c.delete(f"/users/{pal['id']}/access", headers=OWNER).status_code == 200
        assert c.get("/me", headers=friend).status_code == 401
        # Invited again later: a new key (the old one stays dead)
        code3 = c.post(f"/users/{pal['id']}/invite", headers=OWNER).json()["code"]
        assert c.post("/join", json={"code": code3}).json()["token"] != key
        assert any(u["id"] == pal["id"] for u in c.get("/users", headers=OWNER).json())
        # Moved back to the home's profiles
        assert not c.patch(f"/users/{pal['id']}", headers=OWNER, json={"friend": False}).json()["is_friend"]
        for u in (pal, other):
            c.delete(f"/users/{u['id']}", headers=OWNER)


def test_public_url_for_friends():
    with TestClient(app) as c:
        assert c.put("/server/public-url", headers=OWNER, json={"url": "http://x"}).status_code == 400
        assert c.put("/server/public-url", headers=OWNER, json={"url": "https://nucbox.tail1.ts.net/"}).json() == {
            "public_url": "https://nucbox.tail1.ts.net"}
        pal = c.post("/users", headers=OWNER, json={"name": "Pal2"}).json()
        code = c.post(f"/users/{pal['id']}/invite", headers=OWNER).json()["code"]
        assert "https://nucbox.tail1.ts.net/join/" in c.get(f"/join/{code}").text
        joined = c.post("/join", json={"code": code}).json()
        assert joined["public_url"] == "https://nucbox.tail1.ts.net"
        friend = {"Authorization": f"Bearer {joined['token']}"}
        assert c.get("/users", headers=friend).json()[0]["public_url"] == "https://nucbox.tail1.ts.net"
        assert c.put("/server/public-url", headers=friend, json={"url": ""}).status_code == 403
        assert c.get("/server-info", headers=OWNER).json()["public_url"] == "https://nucbox.tail1.ts.net"
        c.put("/server/public-url", headers=OWNER, json={"url": ""})
        c.delete(f"/users/{pal['id']}", headers=OWNER)


def test_no_invites_for_the_main_profile_and_bad_codes():
    with TestClient(app) as c:
        assert c.post("/users/1/invite", headers=OWNER).status_code == 400
        assert c.post("/join", json={"code": "ABCD-EFGH-JKMN"}).status_code == 404
        assert c.get("/me", headers={"Authorization": "Bearer spf_madeup"}).status_code == 401


def test_owner_can_let_a_friend_see_uncached_streams():
    from app.main import _cached_only
    from app.db import SessionLocal
    from app.models import User
    with TestClient(app) as c:
        assert "friend-uncached" in c.get("/health").json()["features"]
        pal = c.post("/users", headers=OWNER, json={"name": "Uncached Pal"}).json()
        home = c.post("/users", headers=OWNER, json={"name": "Home"}).json()
        code = c.post(f"/users/{pal['id']}/invite", headers=OWNER).json()["code"]
        key = c.post("/join", json={"code": code}).json()["token"]
        friend = {"Authorization": f"Bearer {key}"}
        assert c.get("/me", headers=friend).json()["uncached"] is False  # off by default

        # Only the main profile can flip it: not a friend, not another home profile
        assert c.patch(f"/users/{pal['id']}", headers=friend, json={"uncached": True}).status_code == 403
        as_home = {**OWNER, "X-Profile": str(home["id"])}
        assert c.patch(f"/users/{pal['id']}", headers=as_home, json={"uncached": True}).status_code == 403
        assert c.patch(f"/users/{pal['id']}", headers=OWNER, json={"uncached": True}).json()["uncached"]
        assert c.get("/users", headers=friend).json()[0]["uncached"] is True

        with SessionLocal() as db:
            u = db.get(User, pal["id"])
            u.is_friend = True
            assert not _cached_only(u)
            u.uncached = False
            assert _cached_only(u)
            h = db.get(User, home["id"])
            h.is_friend = False
            assert not _cached_only(h)  # home profiles always see everything

        # Only means something on a friend's profile
        assert c.patch(f"/users/{home['id']}", headers=OWNER, json={"uncached": True}).json()["uncached"] is False
