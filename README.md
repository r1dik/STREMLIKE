# STREMLIKE

A personal media player that uses Stremio addons (AIOStreams, AIOMetadata,
StremThru, ...) plus a self-hosted tracker for Continue Watching, library and
watched episodes.

**[See all features →](FEATURES.md)**

| Folder | What it is |
|---|---|
| `app/` | The Flutter app (Windows now, Android later) |
| `tracker/` | The self-hosted tracker (Docker). See `tracker/README.md`. |
| `aiostreams/` | One-click self-hosted AIOStreams package. See `aiostreams/README.md`. |

## Getting the Windows app

Every change pushed to `main` builds automatically. Open the **Releases**
section on the repo page, download `StreamPlayer-Windows.zip` from
**latest**, extract it to a folder you can write to (e.g. Documents, not Program Files),
and run `Stream Player.exe`.

After that the app updates itself: on startup it checks for a newer build,
and **Update now** downloads it, swaps the files and reopens the app. If the
repo is private, add a GitHub token in **Settings → Updates** (a
fine-grained token with read-only *Contents* access to this repo).

## First run

1. **Settings → Addons**: paste the manifest link for each addon. Put
   AIOMetadata first so its details and episode lists are used.
2. **Settings → Tracker**: enter your server address
   (e.g. `http://<server-tailscale-ip>:8080`) and API token, then
   **Save & test**.

## Features

See **[FEATURES.md](FEATURES.md)** for the full list, including keyboard shortcuts.

## Server packages

The **server** release on the Releases page has two ready-to-run packages for a
Windows PC/server with Docker Desktop (extract, double-click `setup.bat`; run it
again any time to update):

- `MediaTracker-Server.zip` - the tracker. Updating? Extract over your
  `media-tracker` folder (keep your `.env`).
- `AIOStreams-Server.zip` - your own private AIOStreams. See `aiostreams/README.md`.
