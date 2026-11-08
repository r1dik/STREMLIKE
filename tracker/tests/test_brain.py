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
    def handler(req: httpx.Request):
        if req.url.path.endswith("manifest.json"):
            if req.url.host == "broken":
                return httpx.Response(500)
            return httpx.Response(200, json={"id": "a", "name": "Addon A", "types": ["movie"], "resources": ["stream"],
                                             "idPrefixes": ["tt"]})
        return httpx.Response(200, json={"streams": [s("720p Spanish"), s("1080p English")]})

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

        # Another profile has no addons, so nothing comes back
        p = c.post("/users", headers=AUTH, json={"name": "Kid"}).json()
        r2 = c.get("/brain/streams", headers={**AUTH, "X-Profile": str(p["id"])},
                   params={"type": "movie", "id": "tt123"}).json()
        assert r2["addons"] == [] and r2["ranked"] == []
