import json

import pytest
from fastapi.testclient import TestClient

from app.main import app, merge_stale

from tests.conftest import TOKEN

OWNER = {"Authorization": f"Bearer {TOKEN}"}


@pytest.fixture(autouse=True)
def _clear_main_settings():
    # Other tests expect the main profile to have no addon list to share.
    yield
    with TestClient(app) as c:
        c.put("/settings/app", headers=OWNER, json={"data": {}})


def addons(*urls):
    # The app keeps its addon list as JSON text (Dart's jsonEncode).
    return json.dumps(list(urls), separators=(",", ":"))


GOOD = "https://meta.example/new/manifest.json"
OLD = "https://meta.example/old/manifest.json"
STREAMS = "https://streams.example/manifest.json"


def test_stale_device_keeps_newer_addon_list():
    with TestClient(app) as c:
        # The phone syncs, then the PC replaces the metadata addon.
        first = c.put("/settings/app", headers=OWNER, json={"data": {
            "addonUrls": addons(STREAMS, OLD), "subSize": 40}}).json()
        phone_base = first["updated_at"]
        phone_has = {"addonUrls": addons(STREAMS, OLD), "subSize": 40}
        c.put("/settings/app", headers=OWNER, json={
            "data": {"addonUrls": addons(STREAMS, GOOD), "subSize": 40},
            "base": first["updated_at"], "was": {"addonUrls": addons(STREAMS, OLD)}})

        # The phone, still on the old list, changes only the subtitle size.
        r = c.put("/settings/app", headers=OWNER, json={
            "data": {**phone_has, "subSize": 48}, "base": phone_base, "was": {"subSize": 40}}).json()
        assert r["current"] == {"addonUrls": addons(STREAMS, GOOD), "subSize": 48}
        saved = c.get("/settings/app", headers=OWNER).json()
        assert saved["data"] == {"addonUrls": addons(STREAMS, GOOD), "subSize": 48}

        # A device that's up to date saves as before, with nothing to take back.
        r2 = c.put("/settings/app", headers=OWNER, json={
            "data": {"addonUrls": addons(STREAMS, GOOD), "subSize": 50},
            "base": r["updated_at"], "was": {"subSize": 48}}).json()
        assert "current" not in r2
        assert c.get("/settings/app", headers=OWNER).json()["data"]["subSize"] == 50


def test_deliberate_addon_change_on_stale_device_still_counts():
    with TestClient(app) as c:
        first = c.put("/settings/app", headers=OWNER, json={"data": {"addonUrls": addons(STREAMS, OLD)}}).json()
        c.put("/settings/app", headers=OWNER, json={"data": {"addonUrls": addons(STREAMS, GOOD)}})
        # The stale device adds an addon: it's added to the newer list.
        extra = "https://extra.example/manifest.json"
        r = c.put("/settings/app", headers=OWNER, json={
            "data": {"addonUrls": addons(STREAMS, OLD, extra)}, "base": first["updated_at"],
            "was": {"addonUrls": addons(STREAMS, OLD)}}).json()
        assert r["current"]["addonUrls"] == addons(STREAMS, GOOD, extra)


def test_old_apps_still_save_everything():
    with TestClient(app) as c:
        c.put("/settings/app", headers=OWNER, json={"data": {"addonUrls": addons(STREAMS, GOOD)}})
        r = c.put("/settings/app", headers=OWNER, json={"data": {"addonUrls": addons(STREAMS, OLD)}}).json()
        assert "current" not in r
        assert c.get("/settings/app", headers=OWNER).json()["data"]["addonUrls"] == addons(STREAMS, OLD)
        c.put("/settings/app", headers=OWNER, json={"data": {"addonUrls": addons(STREAMS, GOOD)}})


def test_friend_profile_stale_push_keeps_shared_list():
    with TestClient(app) as c:
        c.put("/settings/app", headers=OWNER, json={"data": {"addonUrls": addons(STREAMS, GOOD)}})
        pal = c.post("/users", headers=OWNER, json={"name": "Merge pal"}).json()
        pp = {**OWNER, "X-Profile": str(pal["id"])}
        first = c.put("/settings/app", headers=pp, json={"data": {"audioLang": "jpn"}}).json()
        c.put("/settings/app", headers=pp, json={"data": {"audioLang": "eng"}})
        r = c.put("/settings/app", headers=pp, json={
            "data": {"audioLang": "jpn", "subSize": 30, "addonUrls": addons(OLD)},
            "base": first["updated_at"], "was": {"subSize": None, "addonUrls": addons(STREAMS)}}).json()
        # Its own newer option stays, its change goes in, the main profile's addons come back.
        assert r["current"] == {"audioLang": "eng", "subSize": 30, "addonUrls": addons(STREAMS, GOOD)}
        c.delete(f"/users/{pal['id']}", headers=OWNER)


def test_merge_rules():
    stored = {"a": 1, "list": ["x", "y", "z"], "gone": True}
    # Removed setting, changed value, list edits applied to the newer list
    got = merge_stale(stored, {"a": 2, "list": ["x", "w"]}, {"a": 1, "gone": True, "list": ["x", "y"]})
    assert got == {"a": 2, "list": ["x", "z", "w"]}
    # Only a reorder on the device: its order, newer items kept at the end
    assert merge_stale({"l": ["a", "b", "c"]}, {"l": ["b", "a"]}, {"l": ["a", "b"]}) == {"l": ["b", "a", "c"]}
    # Text lists come back the way the app writes them
    assert merge_stale({"l": '["a"]'}, {"l": '["b"]'}, {"l": '["c"]'}) == {"l": '["a","b"]'}
