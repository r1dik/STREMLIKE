# Media Tracker

The self-hosted server behind Stream Player: resume positions, Continue
Watching, watched episodes, Next Up, library, profiles and synced settings, plus
stream picking, the Browse catalogs, poster ratings and app downloads.
FastAPI + Postgres, runs with one `docker compose up`.

Its own page, `http://<server>:<port>/server` (also just the address), shows
whether it's running, its version and an **Update now** button.

## Easy setup (Windows + Docker Desktop)

Double-click `setup.bat` and approve the admin prompt. It starts Docker Desktop
if needed, creates the passwords, builds and starts the tracker, opens the port (8080, or 8090 if something else already uses 8080; saved as `TRACKER_PORT` in `.env`)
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

Everyone in the house can have their own profile with its own history,
Continue Watching, library and settings, all under the one login (`API_TOKEN`).
Skip times and the addon list (the main profile's) are shared. Add profiles in the app (Settings → Profiles). Profile 1
is the main one; data recorded before profiles existed is moved there.

Pick a profile by sending `X-Profile: <id>` with each request (no header =
profile 1).

## Stream finding

The app can let the server ask your addons for streams and pick the best one
(Settings → "Let my server find and pick streams"). It uses the profile's synced
settings, so every device gets the same picks; the device only sends how tall its
screen is. Video still plays straight from your debrid, not through the server.

The app also sends Home rows, search, title pages and subtitles through the
server, which caches them and refreshes every profile's Home rows every 15 minutes
(set `BRAIN_WARM=0` in `.env` to turn the refresh off).

## Backups

A small `backup` container saves the whole database when the server starts and
then every 24 hours, into the `backups` folder here, keeping 14 days
(`BACKUP_KEEP_DAYS` in `.env`). To keep a copy somewhere else as well (another
drive, a OneDrive folder), set `BACKUP_COPY_DIR=D:\\TrackerBackups` in `.env` and
run `setup.bat`. The app shows the last backup in Settings.

To go back to a backup, run **restore-backup.bat** and pick one. Anything
recorded after that backup is lost.

## Wake my server

`setup.bat` saves this computer's network card (`SERVER_MAC`, `SERVER_LAN_IP`,
`SERVER_BROADCAST` in `.env`) and turns on "wake on magic packet" for it. When the
app can't reach the server it shows **Wake my server**, which sends a Wake-on-LAN
packet. It works from your home network; the server also needs Wake-on-LAN on in
its BIOS/UEFI if it's fully shut down rather than asleep.

## Automatic server updates

`setup.bat` adds a Windows scheduled task ("Media Tracker updates") that runs
`update-server.ps1` every 6 hours and when you sign in. If a new
MediaTracker-Server.zip is in the GitHub "server" release, it copies the new files
in (your `.env` and data stay) and restarts the tracker. What it did is in
`update.log`.

**Update now** (in the app under Settings → Server, or on the `/server` page)
updates right away. It works through a small helper, `update-watch.ps1`, that the
updater starts in the background on the server (and at sign-in): the tracker
leaves a note in the `control` folder and the helper runs the updater. The first
time, run the "Media Tracker updates" task twice (once to update, once to start
the helper).

## App downloads and updates through the server

Phones and TVs can install the app from `http://<server>:<port>/app.apk`, and every
device gets new app builds through the server. If the GitHub repo is ever made
private, put a GitHub token that can read it in `.env` (`GITHUB_TOKEN=github_pat_...`)
and run `setup.bat` again; devices never need their own token.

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
| `GET` | `/skips/{meta_id}?season=N&episode=M` | Intro/outro times you marked yourself: this episode beats this season beats the whole title (`scope` says which). |
| `PUT` | `/skips/{meta_id}` | Save one. Body: `{"kind": "intro"\|"outro", "season": 1, "episode": 5, "start": 30, "end": 60}` (leave out `episode` for the whole season). |
| `DELETE` | `/skips/{id}` | Remove a saved skip. |
| `GET` / `PUT` | `/settings/{name}` | App settings shared between your devices. Body for PUT: `{"data": {...}}`. |
| `GET` | `/library?type=movie\|series` | Saved titles. |
| `GET` | `/brain/streams?type=&id=&meta_id=&max_height=` | Ask this profile's addons for streams and rank them with its languages, quality rules and last release. Returns `addons` (per addon) and `ranked` (`[addon, stream]` pairs, best first). |
| `GET` | `/brain/addon?url=` | Fetch one of this profile's addon URLs (manifest, catalog, meta, subtitles) through the server's cache. |
| `GET` / `PATCH` | `/me` | The current profile; rename it. |
| `GET` | `/users` | All profiles. |
| `POST` | `/users` | Add a profile: `{"name": "Sam"}`. |
| `PATCH` / `DELETE` | `/users/{id}` | Rename, or delete a profile and all its data (not profile 1). |
| `PUT` | `/library/{meta_id}` | Add to library. Body: `{"type", "title", "poster"}`. |
| `DELETE` | `/library/{meta_id}` | Remove from library. |
| `PATCH` | `/library/{meta_id}` | Mark completed / watching. |
| `GET` | `/categories?q=` | Titles for a typed category ("time travel anime"): movies and shows from TMDB genres and keywords, anime from AniList genres and tags. Says which words it couldn't use. |
| `GET` / `POST` | `/lists` | Your own lists; make one: `{"name", "query", "kind", "auto", "pinned", "items", "skip"}`. `?has=<title id>` says which lists a title is on. |
| `GET` / `PATCH` / `DELETE` | `/lists/{id}` | One list with its titles; change `{"name", "auto", "pinned"}`; delete it. |
| `POST` / `DELETE` | `/lists/{id}/items`, `/lists/{id}/items/{meta_id}` | Add titles `{"items": [...]}`; take one off (it stays off). |
| `POST` | `/lists/{id}/check` | Look for new matches now. Lists with `auto` are checked once a day. |
| `GET` | `/browse` | Browse tabs: Anime (AniList) and streaming services (TMDB, needs the profile's TMDB key). |
| `GET` | `/browse/{tab}/{row}?page=N` | One Browse row: `{"items", "more"}`. TMDB titles come back with IMDb ids. |
| `GET` | `/ratings?ids=a,b` | Poster scores `{id: {"imdb", "rt", "anilist"}}` (MDBList, then OMDb, from the profile's settings; AniList needs no key). Saved a week. |
| `GET` / `POST` | `/server/update` | Update status / ask the server to update now. |
| `GET` | `/server` | The server's status page (updating from it asks for the API key). |
| `GET` | `/app.apk` | The Android app, for installing on phones and Fire TV. |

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
| `SHARE_ADDONS` | `1` | Every profile uses the main profile's addon list. `0` gives each profile its own. |
| `WATCHED_THRESHOLD` | `0.90` | Fraction watched that counts as finished. |
| `MIN_RESUME_SECONDS` | `60` | Shorter plays don't show in Continue Watching. |

## Tests

```bash
pip install -r requirements.txt httpx pytest
python -m pytest -q
```

Tests run against a throwaway SQLite file; no Postgres needed.
