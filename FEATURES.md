# Features

Everything Stream Player can do (Windows app, Android phone / Fire TV app, and the self-hosted server).

## Setup and the app itself

- **Addons**: add any Stremio addon by its manifest link and drag them into order.
  The first addon with details for a title is used.
- **Tracker**: connects to your self-hosted server for watch progress, history,
  library and syncing.
- **Settings sync**: addons, preferences, Home layout and AniList login are saved to
  your server, so another device gets them just by connecting. A device that
  missed a newer change (say an older addon list) only sends what it changed
  itself, so it can't put old settings back.
- **Auto-update**: offers new builds from GitHub on startup or from
  Settings → Updates, and tells you if an update failed.
- **Settings in categories**: Profiles, Server, Addons, Playback, Audio & subtitles,
  Home & posters, Connected services, This device, Updates (side by side on PC and TV,
  a list you tap into on phones).
- **Tray mode**: closing the window keeps the app running in the system tray.
  Optional **Start with Windows**.
- **One window**: opening the app again brings the open window to the front.
  Right-click the taskbar or tray icon → **New window** for another one.
- Reopens at the same size and position, on the tab you last used.
- **Error screen**: if a page breaks, it shows a readable error instead of a gray screen.

## Watch together, family and more
- Watch together: start a lobby (profile menu or Settings → Profiles → Start watch together, or the group button in the player) and share the 6-digit code (same server) or the share code (another server). Friends wait in the lobby; whatever the leader plays opens for everyone, and only the leader controls play, pause, seeking and episodes (anyone else's pause or seek snaps back). A new title starts for everyone at the same instant once all have loaded it a few seconds ahead at the right spot (or Start now, or the leader pressing play). Started from the player, it waits for someone to join first. Someone joining while it plays pauses everyone until their video has loaded at the leader's spot (up to 45 s), then everyone starts again together. While anyone's video is loading, everyone waits for them (up to 25 s). The leader's pause and play always reach everyone (a press that gets lost is sent again). Small drift is fixed by playing a little faster or slower, not by reloading; only big gaps jump. Guests need no addons or profile and nothing is saved for them; if your stream is Real-Debrid they get a non-Real-Debrid copy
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
- Install on a phone or Fire TV straight from your server: open `http://<server>:<port>/app.apk` (on Fire TV, in the Downloader app)
- One APK (StreamPlayer-Android.apk) for phones and Fire TV / Android TV; the layout picks itself
- Phone: tabs along the bottom, sideways full-screen player with swipe for brightness (left) and volume (right), double-tap to skip, long-press posters for the menu
- Fire TV: works with the remote; OK plays/pauses or presses Skip intro / Next episode when they're showing, left/right skip 10 s, rewind/fast-forward 30 s, up/down opens the menu (audio & subtitles, next episode, other stream, stream info, playback, sleep timer), Back closes it; shows on the Fire TV home screen with its own banner; left from a page goes to the side menu, right goes back; Back on the main screen asks "Exit Stream Player?" first
- Set up another device without typing the key: the Fire TV shows a 4-digit code (Settings → Set up from another device, opens by itself on first start); on your phone or PC tap Settings → Set up another device, pick it from the list (found on your Wi-Fi) and type the code
- Play on TV: on a title page tap Play on TV, pick the Fire TV (or a PC with the app open) and your phone becomes the remote (play/pause, back 10 s, forward 30 s, skip intro, next episode, stop); it plays as the profile that sent it. Only TVs and PCs on the same Wi-Fi are listed, so a friend using your server never sees yours (and you don't see theirs)
- Casting: the same Play on TV list (and the cast button in the player) also finds Chromecasts / Google TVs, Roku TVs and sticks (through Roku's built-in Play on Roku player), and smart TVs that take DLNA (Samsung, LG, Sony, ...) on your Wi-Fi. On a Roku, back-a-few-seconds works but jumping ahead is done with the Roku remote. The TV plays the stream link itself and your phone is the remote (play/pause, seek, Other stream, stop); streams a TV can likely play go first (no TrueHD, no Dolby Vision only), progress and watched status are saved as usual. From the player it carries on from where you are
- Updates itself from GitHub (Android asks you to confirm), new-episode and download notifications (tap to open the episode), trailers, offline downloads saved in the app's storage

## Your own lists

- **Library → My lists → New list**: type a category ("time travel anime", "heist shows",
  "80s action movies", "korean dramas") and get matching movies, shows and anime. Tap the ones
  that don't belong, then save. Themes, genres, decades and languages can be mixed; words no
  title is tagged with are named instead of guessed at. Movies and shows need your TMDB key,
  anime doesn't.
- A list can **add new matches by itself** (your server looks once a day; titles you took off
  stay off) or stay as it is. You can also start an empty list.
- **Add to list** in every poster's menu and on title pages.
- **Show on Home**: a pinned list is a row under Next Up; move or hide it in Customize Home.
- Each profile has its own lists. Kids profiles only see titles that suit them.

## TV channels

- **Home → TV channels** (also in Library): your own always-on channels. Pick one and you land in the
  middle of whatever's on there, like real TV.
- **New channel**: *Toonami* (the shows Cartoon Network's Toonami had from 1997 to 2008), a typed
  category, or one of your lists (the channel follows the list).
- A typed category can be a **TV network**: "Discovery Channel", "90s Nickelodeon", "Adult Swim and
  Cartoon Network", "HGTV", "Netflix". It knows about 130 of them (US ones, plus some from Britain and
  Canada) and works in My lists too. "History", "food" and "travel" alone stay themes; add "channel".
- The **guide** has a row per channel: what's on now, then the next 24 hours with start times in your
  own time. *Schedule & shows* opens one channel's day from top to bottom.
- One episode of each show in turn, and every show carries on where it left off the next day. The day
  starts at 4 PM, so a show airs at about the same time each day.
- Only plays what's ready on your debrid service. A programme with nothing ready is swapped, for that
  show's next episode or another show, and the guide says what it stands in for. Shows that never have
  anything ready are skipped (see *Shows*; looked at again every week).
- Anime needs audio in your language (Channel → ⋮ → *Anime only in my audio language* turns that off).
- **Take off** shows you don't want under *Shows*; *Put back* undoes it.
- **Channel up / down**: up and down on the Fire TV remote (OK opens the menu), Page Up / Page Down on a
  PC, the arrows at the top on a phone.
- **Start over** plays the episode from its beginning, off the channel. Watching a channel saves nothing
  (no progress, history, AniList or MyAnimeList); from Start over on it's saved as usual.
- Not on kids profiles.

## Browse

- Your own catalogs, served and cached by your server (no catalog addon needed):
  - **Anime** tab (AniList): Trending, Airing now, Popular this season, Coming soon,
    All-time popular, Top rated, Anime movies, Isekai and genre rows.
  - A tab for **Netflix, HBO Max, Disney+, Prime Video, Hulu, Apple TV+, Paramount+,
    Peacock and Crunchyroll** (what's on each in the US, from TMDB; needs your TMDB key):
    popular, new and top-rated shows and movies.
- **See all** opens a whole row as a grid that keeps loading as you scroll.
- Anime are matched to your library whatever id your addons use, so badges and the
  right-click menu work.
- **Surprise me** (top right): a random movie, show, anime or anything from these
  catalogs, a few pages deep, with **Another one** to reroll.

## Home

- Posters everywhere show badges: 🔖 in your library, a blue tick for shows you've
  marked Completed, ✓ watched, and a progress bar for things you've started.
- **Ratings on posters**: IMDb ★, Rotten Tomatoes 🍅 and AniList (AL) scores, from your
  server (MDBList and/or OMDb key; AniList needs none). Saved for a week, so they show
  instantly. Settings → Home & posters.
- Rows for **Continue Watching** (things you stopped partway), **Next Up** (the episode
  after the last one you finished; a green **New season** tag when it starts a new season,
  including the next season of anime your server added), **New Episodes** (what aired in
  the last 2 weeks, leaving out what's already in Next Up; one card per show with how many
  more are waiting; **Clear all** on the row, or right-click a show → Clear from New
  Episodes, and only episodes that come out later bring it back), **Because you watched**
  (recommendations for the last few titles you watched, from TMDB and AniList, leaving out
  what you've seen or have in your library),
  **AniList Watching / Plan to Watch**, and any addon catalogs.
- **See all** on a catalog row opens the full catalog, which loads more as you scroll.
- Scroll arrows when you hover a row; click and drag to scroll it.
- **Customize**: reorder rows, hide them, or move one to the top.

## Right-click menu on any poster

- Opens instantly (it updates its labels if your server says something changed).

- View details, Play / Resume
- Add to or remove from library
- Mark watched / unwatched, or mark all episodes watched
- Remove from Continue Watching
- Download
- **Not interested**: hides the title from your rows and Surprise me (Undo right away,
  or Settings → Home → Hidden titles)

## Search

- Searches through your server (TMDB for movies and shows, AniList for anime), so it
  works without a search addon; your addons' search is only used if the server can't search
- Results appear as you type
- Filters: All, Movies, Shows, Anime
- Recent searches

## Title pages

- A big **Continue / Start watching / Resume** button that picks the right episode
  (the one you're partway through, otherwise the first unwatched one).
- **Trailer** button: plays in a popup player inside the app (Esc to close; "Open on YouTube"
  if a trailer can't be embedded).
- Optional **background trailers** (Settings → Playback): a muted trailer plays behind the artwork,
  Netflix-style, in YouTube's own player with a sound toggle. It starts after 3 seconds and pauses
  when you leave the page. On Fire TV, and for titles without a trailer, the artwork slowly zooms
  instead.
- Tabs that load only when opened: **Episodes**, **More like this** (from AIOMetadata, AniList
  for anime, or TMDB) and **Cast** (photos and characters; click an actor to see their page with
  bio and filmography).
- **Movie collections**: a single line like "Part 2 of 4 · The Matrix Collection · 1 of 4 watched"
  opens the whole franchise in release order with your progress (needs a TMDB key in Settings).
- Season tabs and episodes with thumbnails, descriptions and air dates.
- **Watch order** (anime): the Watch order button on a title page lists every season, movie and
  OVA of the series in order, with what you've watched and a Play button on each. It opens in
  release order; when a prequel was made later there's a Story order too. Recaps, shorts,
  spin-offs and other versions are listed apart, and where AniList doesn't say what comes
  first the page says so. Needs your server (AniList's links between titles).
- **Filler tags** on anime episodes (FILLER / MIXED FILLER, from Anime Filler List), and an
  option to skip filler in Next Up and when moving on to the next episode
  (Settings → Playback).
- Progress bars and "X min left" on started episodes; **Resume** on started movies.
- Watched checkmarks and add to library.
- **Right-click a season** to mark it watched/unwatched or download the whole season.
- Download buttons for movies and episodes.

## Library

- A grid of everything you've saved, sorted by **Recently added**, **Recently watched**
  or **A–Z**, with Movies / Shows, **Not started** and **Completed** filters.
- Completed shows stay out of the main list (and out of Next Up) until a new season
  brings them back.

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
- **Filter chips** above the list (All, 4K, 1080p, 720p, SD, Remux, BluRay, WEB-DL,
  WEBRip, Dolby Vision, HDR, Atmos, your-language audio and subs, Instant), each
  with a count. Only chips that split the list show. Chips in the same group add
  (4K or 1080p), different groups narrow (4K and Atmos). Picks are remembered per
  title on this device, and the best-match pick follows them.
- "Best" = your preferred audio language first (then subtitle language), then
  your addon's ranking, skipping streams above your screen's resolution, Dolby
  Vision without HDR, and uncached streams (all adjustable in Settings).
  The Windows and Android apps use a full mpv engine, so Dolby TrueHD audio and Blu-ray
  (PGS) subtitles play there too.
- **Same release per show**: later episodes prefer the release group and quality
  that worked before.
- **Fallback**: if a stream won't start, stalls, errors, or is a short error clip,
  the next one is tried automatically, keeping your place.
- Switch-stream button in the player, and a **Choose a stream** card if every stream fails.
- **Uncached streams wait for the download**: picking one shows a "Downloading on TorBox"
  card (progress, speed and time left from your server's TorBox key) instead of the addon's
  "try again" clip, and the video starts by itself once it's ready. Cancel goes back to the
  stream list (the download keeps going on TorBox); gives up after an hour.
- **Next episode ready on TorBox** (Settings → Playback, on by default): two minutes into an
  episode, if the stream the next one would play isn't cached, your server has TorBox start
  downloading it, so it usually plays right away instead of showing the wait card. Not on
  friends' profiles that only get cached streams.

- Your server does the addon work (Settings → Let my server do the work): finds and picks streams with each profile's settings, and serves Home rows, search, title pages and subtitles from its cache (Home rows refreshed in the background every 15 minutes); the app falls back to asking addons itself if the server can't be reached

## Player
- Subtitles only when the audio isn't your language (on by default): English audio means subtitles off, keeping "Signs & Songs" if the video has them; other audio languages turn your subtitles on, and switching audio tracks updates it
- **Seek preview** (Windows): hover the seek bar to see the picture at that point, with the time, before you click
- Stream info button (or I): resolution, codec, HDR/Dolby Vision, bit depth, frame rate, bitrate, hardware decoding, dropped frames, audio format and channels, subtitle track, file size, buffer and download speed
- **Garbled picture?** Some TV sticks' video chips can't show some files: Stream info has
  **Use software decoding** (switches right away, remembered on that device; also in Settings →
  Playback) and **Garbled picture: skip this release**, which plays the next stream and puts that
  release group last on that device only (Settings → Playback lists them, with Clear)

- Resumes where you stopped. Progress saves every 15 seconds; 90% watched counts
  as finished.
- **Skip intro, recap and credits** using SkipDB, IntroDB, AniSkip, or times you
  marked yourself. Optional auto-skip.
- **Chapter skip**: when none of those know an episode, the video's own chapters
  named like Opening / OP, Ending / ED, Credits or Recap give the Skip button
  (and the Up Next timing). Files without named chapters work as before.
- **Mark intro or credits** yourself with the clock button: saved for that episode
  (recaps and cold opens move the intro around), and used on other episodes of the
  season that have no time of their own (as a button only, never auto-skipped).
- **Next episode** button at the credits, and auto-play of the next episode
  (stays fullscreen if you were).
- **Episodes panel**: a button in the player slides in the season's episodes (watched
  ticks, progress, unaired dimmed); pick one to play it.
- **Progress bar colour**: bright by default, pick another in Settings → Playback.
- **Full video engine on Windows**: plays every audio format, Dolby TrueHD and DTS-HD
  included. On phones and Fire TV, an audio format that can't play switches to another
  audio track or stream by itself.
- **Audio and subtitles**: preferred languages picked automatically when a video
  loads; track picker including subtitles from your addons.
- **⚙ settings**: speed, subtitle size / height / background, subtitle and audio delay.
- **Styled subtitles**: ASS/SSA subtitles (most anime releases) and Blu-ray/DVD
  picture subtitles are drawn by mpv's libass with their own fonts, sign
  translations placed on screen and karaoke; fonts inside the video load by
  themselves (Android falls back to the system's Roboto). Your subtitle size /
  height / background apply to plain subtitles (SRT, WebVTT).
- **Volume** remembered between videos, plus optional **Even out loud scenes**.
- **Mini player**: a small always-on-top window you can drag around.
- **Per-show languages**: change audio or subtitles while watching a show and that
  show keeps them for every episode (Settings → Home to reset).
- **Up Next**: a 5-second countdown card at the credits with Play now / Cancel; the
  next episode's stream is found and warmed up in the last few minutes.
- **Catch-up prompt**: starting an episode with earlier ones unwatched offers to mark
  them watched or start at the first unwatched one.
- **Sleep timer** (🌙): end of episode or 15/30/60/90 minutes, with a volume fade-out.
- **Still watching?**: when episodes keep playing by themselves and nothing was pressed
  (key, click, touch, remote or the phone remote) for 2 episodes in a row, the next one
  doesn't start until you press Keep watching, so it isn't marked watched or sent to
  AniList while you sleep. Settings → Playback: never, or after 1 to 5 episodes.
- **Anime upscaling** (Windows): Anime4K shaders sharpen line art and upscale to your
  screen on the graphics card. On by itself for anime and animation (Settings →
  Playback: Anime only / Everything / Off, styles A, B, C); U or the ⚙ menu turns it on
  or off for the video you're watching. Needs hardware decoding.
- **Frame rate matching** (Fire TV / Android TV): the TV switches to the video's own
  rate (24 Hz for most films and anime) and back afterwards, so camera pans don't
  judder. On Fire TV also turn on Match Original Frame Rate (Settings → Display &
  Sounds → Display). Settings → Playback to turn it off.

### Player shortcuts

| Key | Action |
|---|---|
| Space | Play / pause |
| ← / → | Back / forward 2 seconds |
| J / L | Back / forward 10 seconds |
| ↑ / ↓ or mouse wheel | Volume |
| C | Subtitles on / off |
| U | Anime upscaling on / off (Windows) |
| I | Stream info |
| Z / X | Subtitle timing earlier / later |
| [ / ] | Slower / faster |
| F or double-click | Fullscreen |
| F11 | Cinema mode (whole app full screen) |
| Page Up / Page Down | Channel up / down (TV channels) |
| Esc | Exit fullscreen / mini player |

## Keyboard navigation (whole app)

- Arrow keys and Enter to move around; the focused poster is highlighted.
- Menu key or Shift+F10 opens the right-click menu.
- Esc or the mouse back button goes back a page.

## Tracking and notifications

- **Debrid accounts** (Settings → Connected services): your TorBox / Real-Debrid plan and
  days left, with a warning on Home a week before it runs out.
- **Hide streams from** (same place): pick debrid services whose streams you never want
  offered (Real-Debrid, TorBox, AllDebrid, Premiumize, ...). A service whose account has
  run out is hidden automatically.
- **Send a problem report** (Settings → This device): saves the app's recent log, what you
  were doing and the server's log on your server, including the log from before a crash
  (links are shortened to the site's name, so no keys are in it); download it from the server's page.
- **AniList**: finished episodes move your progress forward automatically (only
  when the show matches clearly).
- **New-episode alerts**: Windows notifications for shows you follow, while the app
  is running or in the tray.

## Profiles
- Everyone in the house gets their own history, Continue Watching, library, watched marks and settings (addons, languages, AniList and so on)
- All under your one login: profiles are saved on your server, so they show up on every device
- "Who's watching?" picker on start (can be turned off) and a profile button at the top of the sidebar to switch
- Add, rename and delete profiles in Settings → Profiles
- Every profile uses the main profile's addons: change them on the main profile and the new list reaches every profile and device within seconds (no restart), and the server finds streams for everyone with it. Only the main profile can add, remove or reorder addons (the server ignores other profiles' changes); other profiles see the list read-only. Every addon has a copy button for its manifest link. Each profile keeps its own languages, options and AniList login. Turn it off with `SHARE_ADDONS=0` in the server's .env
- New profile: copy this device's options (never your AniList or SkipDB logins), or start fresh
- Invite a friend (Settings → Profiles): makes their profile and a one-time link (7 days). They paste it in Settings → Server → Join with an invite; their app gets its own key that only opens that profile (no API key to share), can't see other profiles or manage the server, and Remove access signs them out without deleting their profile. Opening the link in a browser shows download links
- Debrid services the main profile hides (Settings → Playback) are hidden for every profile, friends included
- Friends' profiles get only cached streams (ones that play instantly) by default, so they never make your debrid account download something; the Skip uncached switch is replaced by a note for them. The main profile can turn on **Can see uncached streams** for each friend under Settings › Profiles › Friends: they then see uncached streams too (downloading on your debrid account), get the Skip uncached switch back, and get the Downloading on TorBox card (exact matches only, without the torrent's name)
- Friends can add their own other devices: Settings → Server → Add another device makes a one-time link for their own profile (never anyone else's)
- Friends' profiles (any profile you invite) stay out of "Who's watching?" and the profile menu, listed under Settings → Profiles → Friends with their invite link, Remove access, Rename, Move to my profiles and Delete. Friends' apps never show or copy your addon links
- Address for friends (Settings → Server): the server's Tailscale Funnel https address. Invite links and the join page use it, and friends' apps move to it by themselves once they can reach it, so friends don't need Tailscale
- TMDB, OMDb and MDBList keys come from the main profile too (read-only on other profiles)
- Settings that fit one device (volume, quality cap, hardware decoding, frame rate matching, upscaling, library sort) are kept per profile on each device
- Intro/outro skip times stay shared between everyone

## Server (tracker)

- Runs in Docker on your server; set up with a double-click on `setup.bat`.
- Stores progress, history, library, Next Up, your skip times and synced settings.
- Serves the Browse catalogs and poster ratings, and installs the Android app
  (`/app.apk`).
- **Updates itself** every 6 hours, or press **Update now** (Settings → Server in the
  app, or the server's own page at `http://<server>:<port>/server`, which also shows
  its version and status).
- The same release has **AIOStreams-Server.zip**: your own private AIOStreams with a one-click
  `setup.bat` that also updates it.
