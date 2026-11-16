# Features

Everything Stream Player can do (Windows app + self-hosted tracker).

## Setup and the app itself

- **Addons**: add any Stremio addon by its manifest link and drag them into order.
  The first addon with details for a title is used.
- **Tracker**: connects to your self-hosted server for watch progress, history,
  library and syncing.
- **Settings sync**: addons, preferences, Home layout and AniList login are saved to
  your server, so another device gets them just by connecting.
- **Auto-update**: offers new builds from GitHub on startup or from
  Settings → Updates, and tells you if an update failed.
- **Tray mode**: closing the window keeps the app running in the system tray.
  Optional **Start with Windows**.
- Reopens at the same size and position, on the tab you last used.
- **Error screen**: if a page breaks, it shows a readable error instead of a gray screen.

## Watch together, family and more
- Watch together: press the group button in the player, share the 6-digit code (same server) or the share code (another server). Play, pause and seeking are shared, drifting players catch up, and the host moves everyone to the next episode. Guests need no addons or profile and nothing is saved for them; if your stream is Real-Debrid they get a non-Real-Debrid copy
- Calendar → Seasons: browse any anime season back to 1990 (Winter/Spring/Summer/Fall), grouped by the day it aired with its time in your time zone, with search, Popular only and My AniList filters; click to open
- Completed shows: Mark as completed (poster menu) keeps a show saved but out of your main Library (Library → Completed). Finished shows move there by themselves a month after the last episode. When a new season airs your server brings it back with a "New season" label; for anime listed season by season (Kitsu/MAL/AniList ids) it adds the new season to your library
- Profile PINs (each device unlocks once) and kids profiles (young or older kids) that only see family-friendly titles everywhere; turning a kids profile off needs the main profile's PIN
- New-episode alerts on Android even when the app is closed (your server checks your followed shows)
- Stats and year in review per profile (Library → Stats): hours, episodes, movies, streaks, biggest day, by month and weekday, top 10
- Wake my server: when the server can't be reached, Home and Library offer Wake-on-LAN (home network)
- Picture-in-picture on phones: leave the app while playing and it keeps going in a small window
- Voice search with the mic button (where the device supports speech), and Search on TV from the phone's remote screen
- Automatic server backups every 24 hours (14 kept, optional copy folder), restore-backup.bat; Settings shows the last backup

## Android (phone and Fire TV)
- Windows: Ctrl+Shift+R (or Restart in the tray icon's menu) restarts the app
- One APK (StreamPlayer-Android.apk) for phones and Fire TV / Android TV; the layout picks itself
- Phone: tabs along the bottom, sideways full-screen player with swipe for brightness (left) and volume (right), double-tap to skip, long-press posters for the menu
- Fire TV: works with the remote; OK plays/pauses or presses Skip intro / Next episode when they're showing, left/right skip 10 s, rewind/fast-forward 30 s, up/down opens the menu (audio & subtitles, next episode, other stream, stream info, playback, sleep timer), Back closes it; shows on the Fire TV home screen with its own banner
- Set up a TV without typing the key: the Fire TV shows a 4-digit code (Settings → Set up from my phone, opens by itself on first start); on your phone or PC tap Settings → Set up a TV, pick it from the list (found on your Wi-Fi) and type the code
- Play on TV: on a title page tap Play on TV, pick the Fire TV (or a PC with the app open) and your phone becomes the remote (play/pause, back 10 s, forward 30 s, skip intro, next episode, stop); it plays as the profile that sent it
- Updates itself from GitHub (Android asks you to confirm), new-episode and download notifications (tap to open the episode), trailers, offline downloads saved in the app's storage

## Home

- Posters everywhere show badges: 🔖 in your library, ✓ watched, and a progress bar
  for things you've started.
- Rows for **Continue Watching**, **New Episodes**, **Next Up**,
  **AniList Watching / Plan to Watch**, and every addon catalog.
- **See all** on a catalog row opens the full catalog, which loads more as you scroll.
- Scroll arrows when you hover a row; click and drag to scroll it.
- **Customize**: reorder rows, hide them, or move one to the top.
- **Surprise me**: a random pick from popular titles (anything, movie, show or anime),
  with **Another one** to reroll.

## Right-click menu on any poster

- View details, Play / Resume
- Add to or remove from library
- Mark watched / unwatched, or mark all episodes watched
- Remove from Continue Watching
- Download
- **Not interested**: hides the title from your rows and Surprise me (Undo right away,
  or Settings → Home → Hidden titles)

## Search

- Results appear as you type
- Filters: All, Movies, Shows, Anime
- Recent searches

## Title pages

- A big **Continue / Start watching / Resume** button that picks the right episode
  (the one you're partway through, otherwise the first unwatched one).
- **Trailer** button: plays in a popup player inside the app (Esc to close; "Open on YouTube"
  if a trailer can't be embedded).
- Optional **background trailers** (Settings → Playback): a muted trailer plays behind the artwork,
  Netflix-style, with a sound toggle. It pauses when you leave the page.
- Tabs that load only when opened: **Episodes**, **More like this** (from AIOMetadata, AniList
  for anime, or TMDB) and **Cast** (photos and characters; click an actor to see their page with
  bio and filmography).
- **Movie collections**: a single line like "Part 2 of 4 · The Matrix Collection · 1 of 4 watched"
  opens the whole franchise in release order with your progress (needs a TMDB key in Settings).
- Season tabs and episodes with thumbnails, descriptions and air dates.
- Progress bars and "X min left" on started episodes; **Resume** on started movies.
- Watched checkmarks and add to library.
- **Right-click a season** to mark it watched/unwatched or download the whole season.
- Download buttons for movies and episodes.

## Library

- A grid of everything you've saved, sorted by **Recently added**, **Recently watched**
  or **A–Z**, with Movies / Shows and **Not started** filters.

## Calendar

- **Anime simulcasts**: the weekly AniList schedule in your time zone, with
  **Popular only** and **My AniList** filters.
- **My shows**: new episodes this week from your library and shows you're watching.
- Move between weeks, today highlighted. Clicking a show opens it in your addons.

## Downloads

- Download movies, episodes or whole seasons using the best stream, two at a time.
- Pause, resume, retry and delete. Interrupted downloads continue where they stopped.
- Play offline, open the download folder, and get a notification when one finishes.
- Download folder can be changed in Settings → Downloads.

## Picking streams

- Streams grouped by addon, with the best match auto-played after a 4-second
  countdown. **Choose myself** stops it.
- "Best" = your preferred audio language first (then subtitle language), then
  your addon's ranking, skipping streams above your screen's resolution, Dolby
  Vision without HDR, and uncached streams (all adjustable in Settings).
- **Same release per show**: later episodes prefer the release group and quality
  that worked before.
- **Fallback**: if a stream won't start, stalls, errors, or is a short error clip,
  the next one is tried automatically, keeping your place.
- Switch-stream button in the player, and a **Choose a stream** card if every stream fails.

- Your server does the addon work (Settings → Let my server do the work): finds and picks streams with each profile's settings, and serves Home rows, search, title pages and subtitles from its cache (Home rows refreshed in the background every 15 minutes); the app falls back to asking addons itself if the server can't be reached

## Player
- Subtitles only when the audio isn't your language (on by default): English audio means subtitles off, keeping "Signs & Songs" if the video has them; other audio languages turn your subtitles on, and switching audio tracks updates it
- Stream info button (or I): resolution, codec, HDR/Dolby Vision, bit depth, frame rate, bitrate, hardware decoding, dropped frames, audio format and channels, subtitle track, file size, buffer and download speed

- Resumes where you stopped. Progress saves every 15 seconds; 90% watched counts
  as finished.
- **Skip intro, recap and credits** using SkipDB, IntroDB, AniSkip, or times you
  marked yourself. Optional auto-skip.
- **Mark intro or credits** yourself with the clock button (saved per season,
  optionally shared with SkipDB).
- **Next episode** button at the credits, and auto-play of the next episode.
- **Audio and subtitles**: preferred languages picked automatically when a video
  loads; track picker including subtitles from your addons.
- **⚙ settings**: speed, subtitle size / height / background, subtitle and audio delay.
- **Volume** remembered between videos, plus optional **Even out loud scenes**.
- **Mini player**: a small always-on-top window you can drag around.
- **Per-show languages**: change audio or subtitles while watching a show and that
  show keeps them for every episode (Settings → Home to reset).
- **Up Next**: a 5-second countdown card at the credits with Play now / Cancel; the
  next episode's stream is found and warmed up in the last few minutes.
- **Catch-up prompt**: starting an episode with earlier ones unwatched offers to mark
  them watched or start at the first unwatched one.
- **Sleep timer** (🌙): end of episode or 15/30/60/90 minutes, with a volume fade-out.

### Player shortcuts

| Key | Action |
|---|---|
| Space | Play / pause |
| ← / → | Back / forward 2 seconds |
| J / I | Back / forward 10 seconds |
| ↑ / ↓ or mouse wheel | Volume |
| C | Subtitles on / off |
| I | Stream info |
| Z / X | Subtitle timing earlier / later |
| [ / ] | Slower / faster |
| F or double-click | Fullscreen |
| Esc | Exit fullscreen / mini player |

## Keyboard navigation (whole app)

- Arrow keys and Enter to move around; the focused poster is highlighted.
- Menu key or Shift+F10 opens the right-click menu.
- Esc or the mouse back button goes back a page.

## Tracking and notifications

- **AniList**: finished episodes move your progress forward automatically (only
  when the show matches clearly).
- **New-episode alerts**: Windows notifications for shows you follow, while the app
  is running or in the tray.

## Profiles
- Everyone in the house gets their own history, Continue Watching, library, watched marks and settings (addons, languages, AniList and so on)
- All under your one login: profiles are saved on your server, so they show up on every device
- "Who's watching?" picker on start (can be turned off) and a profile button at the top of the sidebar to switch
- Add, rename and delete profiles in Settings → Profiles
- New profile: copy this device's addons and options (never your AniList or SkipDB logins), or start fresh
- Intro/outro skip times stay shared between everyone

## Server (tracker)

- Runs in Docker on your server; set up with a double-click on `setup.bat`.
- Stores progress, history, library, Next Up, your skip times and synced settings.
- The **server** release on the Releases page has **MediaTracker-Server.zip** for updating it: extract over
  your `media-tracker` folder (keep `.env`) and run `setup.bat`.
- The same release has **AIOStreams-Server.zip**: your own private AIOStreams with a one-click
  `setup.bat` that also updates it.
