# Media Tracker

A small self-hosted watch tracker for your Stremio-addon app: resume positions,
Continue Watching, watched episodes, Next Up, and a library. FastAPI + Postgres,
runs with one `docker compose up`.

## Easy setup (Windows + Docker Desktop)

Double-click `setup.bat` and approve the admin prompt. It starts Docker Desktop
if needed, creates the passwords, builds and starts the tracker, opens port 8080
in the firewall, and shows the server address and API token (also copied to the
clipboard). Running it again is safe: it keeps the existing passwords.

## Manual setup

```bash
cp .env.example .env
# put a value from `openssl rand -hex 32` in API_TOKEN and in POSTGRES_PASSWORD
docker compose up -d --build
curl http://localhost:8080/health        # {"ok":true}
```

Interactive API docs: `http://<server>:8080/docs`

### Reaching it from your phone / TV

Use Tailscale: with the server on your tailnet, point the app at
`http://<server-tailscale-name>:8080`. Don't port-forward 8080 to the internet.
If you ever need public access, put Caddy in front for HTTPS.

The compose file publishes port 8080 on all interfaces (LAN + tailnet). To limit it
to the tailnet only, change the port line to `"<server-tailscale-ip>:8080:8080"`.

### Backups

```bash
docker exec media-tracker-db pg_dump -U tracker tracker > tracker-backup.sql
```

## Profiles

Everyone has their own history, Continue Watching, library and settings. Skip
times you mark are shared. The token in `.env` (`API_TOKEN`) is the **owner**;
the owner creates logins for friends from the app (Settings → People). Data
recorded before profiles existed is moved to the owner automatically.

## Auth

Every endpoint except `/health` needs:

```
Authorization: Bearer <API_TOKEN>
```

## IDs

Uses Stremio's id format, so you can pass through whatever your addons give you:

| What | `video_id` | `meta_id` |
|---|---|---|
| Movie | `tt0133093` | `tt0133093` |
| Episode | `tt0903747:1:2` (S1E2) | `tt0903747` |

For other id schemes (e.g. `kitsu:1376:5`), send `meta_id`, `season` and `episode`
explicitly alongside `video_id`.

## Endpoints

| Method | Path | Use it for |
|---|---|---|
| `PUT` | `/progress` | Every ~15 s while playing, and on pause/stop. Past 90% it's moved to history automatically (response `status: "watched"`). |
| `GET` | `/progress?meta_id=...` | Every in-progress episode of a title (progress bars). |
| `GET` | `/progress/{video_id}` | Resume position when opening a video (404 = start from 0). |
| `DELETE` | `/progress/{video_id}` | "Remove from Continue Watching". |
| `GET` | `/continue-watching?limit=20` | Home row. Newest first, one entry per movie/series, plays under 60 s hidden. |
| `POST` | `/history` | "Mark as watched" button. |
| `GET` | `/history?meta_id=&limit=50` | Watch history. |
| `DELETE` | `/history/{id}` | Remove one history entry. |
| `GET` | `/watched/{meta_id}` | Watched video ids for a title, for episode checkmarks. |
| `DELETE` | `/watched/{video_id}` | "Mark as unwatched". |
| `GET` | `/next-up` | Series you're working through, with the furthest episode finished. |
| `GET` | `/skips/{meta_id}?season=N` | Intro/outro times you marked yourself (season entry beats whole-title). |
| `PUT` | `/skips/{meta_id}` | Save one. Body: `{"kind": "intro"\|"outro", "season": 1, "start": 30, "end": 60}`. |
| `DELETE` | `/skips/{id}` | Remove a saved skip. |
| `GET` / `PUT` | `/settings/{name}` | App settings shared between your devices. Body for PUT: `{"data": {...}}`. |
| `GET` | `/library?type=movie\|series` | Saved titles. |
| `GET` / `PATCH` | `/me` | Who this login is; rename yourself. |
| `GET` | `/users` | Everyone with a login (owner only). |
| `POST` | `/users` | Create a login for a friend: `{"name": "Sam"}`. Returns their token once (owner only). |
| `POST` | `/users/{id}/token` | New token for someone; the old one stops working (owner only). |
| `PATCH` / `DELETE` | `/users/{id}` | Rename, or remove someone and all their data (owner only). |
| `PUT` | `/library/{meta_id}` | Add to library. Body: `{"type", "title", "poster"}`. |
| `DELETE` | `/library/{meta_id}` | Remove from library. |

`PUT /progress` body:

```json
{
  "video_id": "tt0903747:1:2",
  "type": "series",
  "position": 612.4,
  "duration": 2810,
  "title": "Breaking Bad",
  "poster": "https://..."
}
```

### Next Up

`/next-up` returns `last_season` / `last_episode` per series. The app finds the
episode after that in the series' `videos` list from AIOMetadata, since only the
metadata addon knows season lengths and specials. Skip series that already have
an entry in Continue Watching.

## Settings (.env)

| Variable | Default | |
|---|---|---|
| `API_TOKEN` | required | Refuses to start without a 16+ char token. |
| `WATCHED_THRESHOLD` | `0.90` | Fraction watched that counts as finished. |
| `MIN_RESUME_SECONDS` | `60` | Shorter plays don't show in Continue Watching. |

## Tests

```bash
pip install -r requirements.txt httpx pytest
python -m pytest -q
```

Tests run against a throwaway SQLite file; no Postgres needed.
