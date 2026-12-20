from tests.conftest import TOKEN

from fastapi.testclient import TestClient  # noqa: E402

from app.main import app  # noqa: E402

H = {"Authorization": f"Bearer {TOKEN}"}


def test_flow():
    with TestClient(app) as c:
        assert c.get("/health").json()["ok"] is True
        assert c.get("/continue-watching").status_code == 401
        assert c.get("/continue-watching", headers={"Authorization": "Bearer nope"}).status_code == 401

        # Partial episode -> continue watching
        r = c.put("/progress", headers=H, json={
            "video_id": "tt0903747:1:2", "type": "series",
            "position": 600, "duration": 2800, "title": "Breaking Bad",
        })
        assert r.json()["status"] == "saved"
        assert r.json()["progress"]["season"] == 1 and r.json()["progress"]["episode"] == 2

        # Movie in progress, then a too-short play that shouldn't show
        c.put("/progress", headers=H, json={"video_id": "tt0133093", "type": "movie", "position": 3000, "duration": 8160})
        c.put("/progress", headers=H, json={"video_id": "tt0111161", "type": "movie", "position": 10, "duration": 8520})

        c.put("/progress", headers=H, json={"video_id": "tt0903747:1:4", "type": "series", "position": 900, "duration": 2800})
        listed = {p["video_id"] for p in c.get("/progress?meta_id=tt0903747", headers=H).json()}
        assert listed == {"tt0903747:1:2", "tt0903747:1:4"}
        c.delete("/progress/tt0903747:1:4", headers=H)

        cw = c.get("/continue-watching", headers=H).json()
        assert [i["video_id"] for i in cw] == ["tt0133093", "tt0903747:1:2"]
        assert c.get("/progress/tt0903747:1:2", headers=H).json()["position"] == 600

        # Finish the episode -> moves to history
        r = c.put("/progress", headers=H, json={"video_id": "tt0903747:1:2", "type": "series", "position": 2700, "duration": 2800})
        assert r.json()["status"] == "watched"
        assert c.get("/progress/tt0903747:1:2", headers=H).status_code == 404

        # Mark another episode watched manually
        c.post("/history", headers=H, json={"video_id": "tt0903747:1:3", "type": "series"})
        assert c.get("/watched/tt0903747", headers=H).json()["watched"] == ["tt0903747:1:2", "tt0903747:1:3"]

        nu = c.get("/next-up", headers=H).json()
        assert nu[0]["meta_id"] == "tt0903747"
        assert (nu[0]["last_season"], nu[0]["last_episode"]) == (1, 3)

        # Explicit ids for non-IMDb schemes
        c.post("/history", headers=H, json={"video_id": "kitsu:1376:5", "type": "series", "meta_id": "kitsu:1376", "season": 1, "episode": 5})
        assert c.get("/watched/kitsu:1376", headers=H).json()["watched"] == ["kitsu:1376:5"]

        # Unwatch
        c.delete("/watched/tt0903747:1:3", headers=H)
        assert c.get("/watched/tt0903747", headers=H).json()["watched"] == ["tt0903747:1:2"]

        # Library
        c.put("/library/tt0903747", headers=H, json={"type": "series", "title": "Breaking Bad"})
        c.put("/library/tt0133093", headers=H, json={"type": "movie", "title": "The Matrix"})
        assert len(c.get("/library", headers=H).json()) == 2
        assert len(c.get("/library?type=movie", headers=H).json()) == 1
        c.delete("/library/tt0133093", headers=H)
        assert len(c.get("/library", headers=H).json()) == 1

        # Saved skip times: season entry beats whole-title entry
        c.put("/skips/tt0903747", headers=H, json={"kind": "intro", "start": 30, "end": 60})
        c.put("/skips/tt0903747", headers=H, json={"kind": "intro", "season": 2, "start": 45, "end": 80})
        c.put("/skips/tt0903747", headers=H, json={"kind": "intro", "season": 2, "start": 46, "end": 81})
        assert c.get("/skips/tt0903747?season=1", headers=H).json()["intro"]["start"] == 30
        s2 = c.get("/skips/tt0903747?season=2", headers=H).json()["intro"]
        assert (s2["start"], s2["end"]) == (46, 81)
        assert c.put("/skips/tt0903747", headers=H, json={"kind": "outro", "start": 50, "end": 40}).status_code == 422
        c.delete(f"/skips/{s2['id']}", headers=H)
        assert c.get("/skips/tt0903747?season=2", headers=H).json()["intro"]["start"] == 30
        # One episode with a longer recap: only that episode moves.
        c.put("/skips/tt0903747", headers=H, json={"kind": "intro", "season": 3, "start": 40, "end": 70})
        c.put("/skips/tt0903747", headers=H,
              json={"kind": "intro", "season": 3, "episode": 5, "start": 150, "end": 180})
        e5 = c.get("/skips/tt0903747?season=3&episode=5", headers=H).json()["intro"]
        assert (e5["start"], e5["scope"]) == (150, "episode")
        e6 = c.get("/skips/tt0903747?season=3&episode=6", headers=H).json()["intro"]
        assert (e6["start"], e6["scope"]) == (40, "season")
        assert c.get("/skips/tt0903747?season=3", headers=H).json()["intro"]["start"] == 40
        # Same episode saved again replaces it.
        c.put("/skips/tt0903747", headers=H,
              json={"kind": "intro", "season": 3, "episode": 5, "start": 151, "end": 181})
        assert c.get("/skips/tt0903747?season=3&episode=5", headers=H).json()["intro"]["start"] == 151
        assert c.put("/skips/tt0903747", headers=H,
                     json={"kind": "intro", "episode": 2, "start": 1, "end": 5}).status_code == 422

        # Settings sync
        assert c.get("/settings/app", headers=H).status_code == 404
        c.put("/settings/app", headers=H, json={"data": {"addons": ["https://x/manifest.json"], "n": 1}})
        r = c.get("/settings/app", headers=H).json()
        assert r["data"]["addons"] == ["https://x/manifest.json"] and r["updated_at"]

        # Clear from continue watching
        c.delete("/progress/tt0133093", headers=H)
        assert c.get("/continue-watching", headers=H).json() == []


def test_backup_status(tmp_path, monkeypatch):
    from app.main import app
    from fastapi.testclient import TestClient

    monkeypatch.setenv("BACKUP_DIR", str(tmp_path))
    with TestClient(app) as c:
        h = {"Authorization": f"Bearer {TOKEN}"}
        assert c.get("/backups/status", headers=h).json()["count"] == 0
        (tmp_path / "tracker-2026-11-15_0400.dump").write_bytes(b"x" * 10)
        (tmp_path / "tracker-2026-11-16_0400.dump").write_bytes(b"y" * 20)
        (tmp_path / "backup.log").write_text("2026-11-16 04:00 ok tracker-2026-11-16_0400.dump 20 bytes\n")
        r = c.get("/backups/status", headers=h).json()
        assert r["count"] == 2 and r["size"] == 20 and r["log"].endswith("20 bytes")


def test_stats_and_durations():
    with TestClient(app) as c:
        h = {"Authorization": f"Bearer {TOKEN}"}
        p = c.post("/users", headers=h, json={"name": "Stats"}).json()
        sh = {**h, "X-Profile": str(p["id"])}
        # Watched to the end: the length comes from the progress
        c.put("/progress", headers=sh, json={"video_id": "tt55:1:1", "type": "series", "position": 600, "duration": 1440})
        c.post("/history", headers=sh, json={"video_id": "tt55:1:1", "type": "series"})
        c.post("/history", headers=sh, json={"video_id": "tt55:1:2", "type": "series"})  # estimated from the show
        c.post("/history", headers=sh, json={"video_id": "tt66", "type": "movie", "title": "Film"})
        s = c.get("/stats", headers=sh).json()
        assert s["episodes"] == 2 and s["movies"] == 1 and s["titles"] == 2
        assert s["estimated"] is True
        assert s["hours"] == round((1440 * 2 + 110 * 60) / 3600, 1)
        assert s["top"][0]["meta_id"] in ("tt55", "tt66") and s["longest_streak_days"] == 1
        y = s["years"][0]
        assert c.get("/stats", headers=sh, params={"year": y}).json()["hours"] == s["hours"]
        assert c.get("/stats", headers=sh, params={"year": 1999}).json()["hours"] == 0


def test_update_now_button(tmp_path, monkeypatch):
    from datetime import datetime, timezone

    from app import main as m

    monkeypatch.setattr(m, "CONTROL_DIR", tmp_path / "control")
    with TestClient(app) as c:
        assert "Update now" in c.get("/server").text
        assert c.get("/server/update").status_code in (401, 403)
        # Old setup: no control folder yet.
        st = c.get("/server/update", headers=H).json()
        assert st["helper"] is False and "once more" in st["helper_note"]
        assert c.post("/server/update", headers=H).status_code == 503
        # Helper running (checked in just now), last check said up to date.
        (tmp_path / "control").mkdir()
        now = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.1234567Z")
        (tmp_path / "control" / "watcher-alive").write_text(now)
        (tmp_path / "control" / "update-status.json").write_text(
            '﻿{"state": "up-to-date", "message": "Already up to date", "at": "' + now + '"}', encoding="utf-8")
        st = c.get("/server/update", headers=H).json()
        assert st["helper"] is True and st["status"]["state"] == "up-to-date"
        st = c.post("/server/update", headers=H).json()
        assert st["requested"] is True
        assert (tmp_path / "control" / "update-requested").exists()


def test_problem_reports(tmp_path, monkeypatch):
    from app import server_log

    monkeypatch.setenv("REPORTS_DIR", str(tmp_path))

    with TestClient(app) as c:
        server_log.note("something odd happened on the server")
        server_log.note("slow addon https://aio.example.net/stremio/SECRETCONFIG/manifest.json")
        r = c.post("/reports", headers=H, json={
            "device": "windows · bryan-pc", "app_version": "build 99", "note": "no sound",
            "log": "12:00:00  Player error: Failed to initialize a decoder"})
        rid = r.json()["id"]
        listed = c.get("/reports", headers=H).json()
        assert listed[0]["id"] == rid and listed[0]["note"] == "no sound"
        text = c.get(f"/reports/{rid}", headers=H)
        assert "attachment" in text.headers["content-disposition"]
        body = text.text
        assert "no sound" in body and "decoder" in body and "something odd happened" in body
        assert "SECRETCONFIG" not in body and "https://aio.example.net/..." in body
        assert c.get(f"/reports/{rid}").status_code in (401, 403)
        # Also a text file in the reports folder, removed with the report
        files = list(tmp_path.glob(f"report-{rid}-*.txt"))
        assert len(files) == 1
        saved = files[0].read_text(encoding="utf-8")
        assert "no sound" in saved and "decoder" in saved and "something odd happened" in saved
        c.delete(f"/reports/{rid}", headers=H)
        assert list(tmp_path.iterdir()) == []
        # A folder that can't be used doesn't stop the report
        monkeypatch.setenv("REPORTS_DIR", str(tmp_path / "missing"))
        r = c.post("/reports", headers=H, json={"log": "x"})
        assert r.status_code == 200
        c.delete(f"/reports/{r.json()['id']}", headers=H)
        assert c.get("/reports", headers=H).json() == []


def test_kitsu_episode_has_no_season():
    from app.main import _season_is_show_id, parse_video_id

    assert parse_video_id("kitsu:47481:1", "series") == ("kitsu:47481", None, 1)
    assert parse_video_id("tt0903747:1:2", "series") == ("tt0903747", 1, 2)
    assert parse_video_id("tvdb:81189:1:2", "series") == ("tvdb:81189", 1, 2)
    assert _season_is_show_id("kitsu:47481:1", 47481)
    assert not _season_is_show_id("kitsu:47481:1", 1)
    assert not _season_is_show_id("tt0903747:1:2", 1)
    with TestClient(app) as c:
        r = c.put("/progress", headers=H, json={
            "video_id": "kitsu:47481:1", "type": "series", "meta_id": "kitsu:47481",
            "position": 600, "duration": 1400})
        p = r.json()["progress"]
        assert p["season"] is None and p["episode"] == 1
        c.delete("/progress/kitsu:47481:1", headers=H)
