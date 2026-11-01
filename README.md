# STREMLIKE

A personal media player that uses Stremio addons (AIOStreams, AIOMetadata,
StremThru, ...) plus a self-hosted tracker for Continue Watching, library and
watched episodes.

| Folder | What it is |
|---|---|
| `app/` | The Flutter app (Windows now, Android later) |
| `tracker/` | The self-hosted tracker (Docker). See `tracker/README.md`. |

## Getting the Windows app

Every change pushed to `main` builds automatically. Open the **Releases**
section on the repo page, download `StreamPlayer-Windows.zip` from
**latest**, extract it to a folder you can write to (e.g. Documents, not Program Files),
and run `Stream Player.exe`.

After that the app updates itself: on startup it checks for a newer build,
and **Update now** downloads it, swaps the files and reopens the app. While
the repo is private, add a GitHub token in **Settings → Updates** (a
fine-grained token with read-only *Contents* access to this repo).

## First run

1. **Settings → Addons**: paste the manifest link for each addon. Put
   AIOMetadata first so its details and episode lists are used.
2. **Settings → Tracker**: enter your server address
   (e.g. `http://<server-tailscale-ip>:8080`) and API token, then
   **Save & test**.

## Player

- Remembers where you stopped and resumes there.
- Skip intro / recap / credits buttons, using SkipDB and IntroDB for shows
  and movies and AniSkip for anime. Turn on auto-skip in Settings.
- Missing skip times? Press the clock button in the player to mark where the
  intro starts and ends, or where credits start. It's saved for the whole
  season in your tracker.
- Next episode button at the credits, and auto-play of the next episode using
  a stream from the same source when your addon supports it.
- Audio and subtitle track picker, including subtitles from subtitle addons.

Keyboard: Space play/pause, ← → 2 s, J / I 10 s, ↑ ↓ volume, C subtitles on/off,
F fullscreen, Esc exit fullscreen. Double-click for fullscreen, scroll for volume.
