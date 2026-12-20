import httpx
from fastapi.testclient import TestClient

from app import brain, debrid
from app.main import app
from tests.conftest import TOKEN

AUTH = {"Authorization": f"Bearer {TOKEN}"}
AIO = "https://aio.example.com"
MANIFEST = f"{AIO}/stremio/abc/def/manifest.json"


def test_clip_kind_and_same_host():
    assert debrid.clip_kind(f"{AIO}/static/downloading.mp4") == ("downloading", None)
    assert debrid.clip_kind("https://torrentio.strem.fun/videos/downloading_v2.mp4") == ("downloading", None)
    assert debrid.clip_kind(f"{AIO}/static/store_limit_exceeded.mp4")[0] == "failed"
    assert debrid.clip_kind(f"{AIO}/api/v1/debrid/playback/x/y.mkv") is None
    assert debrid.clip_kind("https://cdn.example.com/static/Show.S01E01.mkv") is None

    assert debrid.same_host(f"{AIO}/api/v1/debrid/playback/x", [MANIFEST])
    assert debrid.same_host("https://AIO.example.com/x", [MANIFEST])
    assert not debrid.same_host("https://evil.example.com/x", [MANIFEST])
    assert not debrid.same_host("https://aio.example.com:8443/x", [MANIFEST])
    assert not debrid.same_host("file:///etc/passwd", [MANIFEST])
    assert not debrid.same_host(f"{AIO}/x", [])


def test_clean_headers():
    h = debrid.clean_headers({"User-Agent": "x", "Host": "y", "Range": "bytes=0-", "Bad\nName": "z", "A": "b\r\nc"})
    assert h == {"User-Agent": "x"}


def test_ready_next_endpoint(monkeypatch):
    debrid._readied.clear()
    asked = []

    def handler(req: httpx.Request) -> httpx.Response:
        asked.append(str(req.url))
        p = req.url.path
        if p.endswith("/uncached"):
            return httpx.Response(307, headers={"location": "/static/downloading.mp4"})
        if p.endswith("/cached"):
            return httpx.Response(302, headers={"location": "https://cdn.example.net/Show.S01E02.mkv"})
        if p == "/Show.S01E02.mkv":
            assert "range" not in req.headers
            return httpx.Response(200, content=b"x" * 10)
        if p.endswith("/full"):
            return httpx.Response(307, headers={"location": "/static/store_limit_exceeded.mp4"})
        if p.endswith("/broken"):
            return httpx.Response(500)
        raise AssertionError(f"unexpected request {req.url}")

    monkeypatch.setattr(brain, "_client", httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    with TestClient(app) as c:
        assert "ready-next" in c.get("/health").json()["features"]
        c.put("/settings/app", headers=AUTH, json={"data": {"addonUrls": [MANIFEST]}})

        def ask(path: str, auth=AUTH, link_headers=None):
            body = {"url": f"{AIO}/api/v1/debrid/playback/{path}"}
            if link_headers:
                body["headers"] = link_headers
            return c.post("/debrid/ready-next", headers=auth, json=body)

        r = ask("uncached", link_headers={"User-Agent": "Stremlike"})
        assert r.status_code == 200 and r.json()["status"] == "downloading"
        # The clip itself is never fetched
        assert not any(u.endswith("downloading.mp4") for u in asked)
        n = len(asked)
        r = ask("uncached").json()
        assert r["status"] == "downloading" and r["already"] and len(asked) == n  # asked lately

        assert ask("cached").json()["status"] == "ready"
        r = ask("full").json()
        assert r["status"] == "failed" and "too many" in r["reason"]
        assert ask("broken").json() == {"status": "unknown", "reason": "HTTP 500"}
        # Failures aren't remembered, so a later try asks again
        n = len(asked)
        ask("broken")
        assert len(asked) == n + 1

        # Only links from this profile's own addons
        r = c.post("/debrid/ready-next", headers=AUTH, json={"url": "https://elsewhere.example.com/uncached"})
        assert r.status_code == 403

        # Friends who only get cached streams can't start downloads on the
        # main profile's TorBox; friends allowed uncached streams can
        pal = c.post("/users", headers=AUTH, json={"name": "Pal3"}).json()
        code = c.post(f"/users/{pal['id']}/invite", headers=AUTH).json()["code"]
        pal_h = {"Authorization": f"Bearer {c.post('/join', json={'code': code}).json()['token']}"}
        assert ask("uncached2/uncached", auth=pal_h).status_code == 403
        c.patch(f"/users/{pal['id']}", headers=AUTH, json={"uncached": True})
        assert ask("uncached2/uncached", auth=pal_h).json()["status"] == "downloading"
