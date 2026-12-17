# STREMLIKE

**Stream Player** is a personal media app that plays from Stremio addons
(AIOStreams, AIOMetadata, ...) with your debrid service, plus a small
self-hosted server that keeps your watch history, profiles and settings and
does the heavy lifting.

**[See everything it can do →](FEATURES.md)**

| Folder | What it is |
|---|---|
| `app/` | The app: Windows, plus one Android APK for phones and Fire TV / Android TV |
| `tracker/` | The server ("Media Tracker"), runs in Docker. See [tracker/README.md](tracker/README.md) |
| `aiostreams/` | One-click package for your own private AIOStreams. See [aiostreams/README.md](aiostreams/README.md) |
| `aiometadata/` | How to run your own AIOMetadata (optional). See [aiometadata/README.md](aiometadata/README.md) |

## What you need

- A Windows PC that stays on (the "server") with
  [Docker Desktop](https://www.docker.com/products/docker-desktop/).
- A debrid account (TorBox, Real-Debrid, ...) for AIOStreams.
- [Tailscale](https://tailscale.com/download) on the server and your devices if
  you want to watch away from home (no port forwarding or domain needed).
- Free API keys, added in the app later:
  - **TMDB** (themoviedb.org → Settings → API): the Browse page's streaming
    service tabs, movie collections, and AIOMetadata.
  - **MDBList** and/or **OMDb**: IMDb and Rotten Tomatoes scores on posters
    (with both, OMDb takes over when MDBList's daily limit runs out).

## Install

Everything is on this repo's **Releases** page: the **server** release has the
server packages, **latest** has the apps.

### 1. The server (Media Tracker)

1. Download **MediaTracker-Server.zip**, extract it somewhere permanent (e.g.
   `C:\Users\<you>\media-tracker`).
2. Double-click **setup.bat** and allow the admin prompt.
3. It shows the **server address** (port 8080, or 8090 if 8080 is taken) and
   your **API key**, already copied to the clipboard. Keep the key private.

It keeps itself up to date (every 6 hours), and you can update it right away
with **Update now**: in the app (Settings → Server) or on the server's own page,
`http://<server>:<port>/server`. Backups run every 24 hours.
More in [tracker/README.md](tracker/README.md).

### 2. AIOStreams (your streams)

1. Download **AIOStreams-Server.zip**, extract it, double-click **setup.bat**.
2. On the configure page that opens, add your debrid service and scrapers,
   then copy the **manifest link** at the end.

Details in [aiostreams/README.md](aiostreams/README.md). Using a public
AIOStreams instance works too; just copy its manifest link instead.

### 3. AIOMetadata (title pages and episodes)

Use the public instance (`https://aiometadata.elfhosted.com/configure`) or run
your own: [aiometadata/README.md](aiometadata/README.md). Either way, save your
setup and copy its manifest link.

### 4. The Windows app

Download **StreamPlayer-Windows.zip** from **latest**, extract it to a folder
you can write to (Documents, not Program Files) and run `Stream Player.exe`.
It updates itself from then on.

### 5. Phones and Fire TV / Android TV

- **Phone:** open `http://<server>:<port>/app.apk` in the phone's browser and
  install it (allow installing from your browser when Android asks).
- **Fire TV:** install **Downloader** from the Amazon app store, enter
  `http://<server>:<port>/app.apk`, install. The app shows a 4-digit code on
  first start: on your phone or PC (already set up) open **Settings → Set up a
  TV**, pick the TV and type the code. No typing the key with a remote.

The APK is also on the **latest** release (`StreamPlayer-Android.apk`).
It updates itself too (Android asks you to confirm).

## First run (on your first device)

1. **Settings → Server:** enter the server address and API key, **Save & test**.
2. **Settings → Profiles:** add a profile for everyone in the house (optional).
3. **Settings → Addons:** paste the AIOMetadata link first, then AIOStreams.
4. **Settings → Connected services:** your TMDB key (and AniList login if you use it).
5. **Settings → Home & posters:** your MDBList and/or OMDb key for ratings.

Settings are saved on your server, so every other device just needs step 1
(or the TV code) and gets the rest.

## Friends on your server

A friend away from your home can use your server with their own profile:

1. **Share only the server through Tailscale:** in the Tailscale admin console →
   **Machines** → the server's **⋯** → **Share**, and send them the invite link.
   They install Tailscale, sign in with any account and accept it. They see that
   one machine, nothing else on your network.
   **No Tailscale for friends (optional):** turn on Tailscale Funnel for the
   server's port, so it also has a public https address. On the server, in an
   admin terminal: `tailscale funnel --bg 8090` (first time: allow HTTPS
   certificates when it asks). Put the https address it prints in Settings →
   Server → **Address for friends**. Invites then use it, friends' apps that
   already joined switch to it by themselves, and friends need nothing but
   Stream Player. Only Stream Player's server goes public (nothing else on the
   machine or your network); `tailscale funnel --https=443 off` turns it off.
2. **Send them an invite:** Settings → Profiles → **Invite a friend**. Type their
   name and copy the link it shows (check it uses the server's Tailscale address,
   `http://100.x.x.x:8090/...`). It makes them a profile and works once, for 7 days.
3. On their device they install the app (opening the link in a browser shows the
   download links), go to Settings → Server → **Join with an invite** and paste
   the link. Their app is signed in to only their profile: they can't see or open
   other profiles, change addons or manage the server. No API key to send.
   For more devices in their home, make another invite link for the same
   profile (one per device), or use **Set up a TV** from a device that's
   already signed in. All their devices stay signed in.

Every profile uses your addons, server settings and TMDB / ratings keys; everything
else (languages, subtitles, playback options, library, history, AniList, debrid)
is their own. To cut someone off, use **Remove access** on their profile (their
history stays) or remove their Tailscale share.

Video goes straight from their debrid to their device; your server only sends
lists, progress and settings, so it barely uses your internet. Each person's
Play on TV list only shows the TVs and PCs on their own Wi-Fi.

## Casting to TVs

**Play on TV** on a title page (and the cast button in the player) lists:

- TVs and PCs with Stream Player open (Fire TV, Android TV, Windows)
- **Chromecast / Google TV** and **smart TVs that take DLNA** (Samsung, LG, Sony, ...)
- **Roku TVs and sticks**, through Roku's built-in "Play on Roku" player. On the
  Roku, set **Settings → System → Advanced system settings → Control by mobile
  apps → Network access** to **Permissive**. If the Roku is missing Play on Roku,
  the app opens it in the Roku Channel Store: press Add with the Roku remote.

The TV plays the stream itself; your phone or PC is the remote.

## Troubleshooting

- **Something's wrong:** Settings → This device → **Send a problem report** sends the
  app's log and the server's log to your server (read them at
  `http://<server>:<port>/server` → Problem reports).
- **Garbled, striped picture on a TV stick:** the player's **Stream info** has
  **Use software decoding** and **Garbled picture: skip this release**.
- **Background trailers:** your server fetches them (yt-dlp, updated with every
  server update) and the app plays them with its own player. The Trailer popup on
  Windows needs Microsoft's WebView2; if it's broken, it opens YouTube in your
  browser instead.

## Updating

- **Apps:** update themselves (Settings → Updates to check now).
- **Server:** updates itself every 6 hours, or press **Update now**.
- **AIOStreams:** run its `setup.bat` again.
- **AIOMetadata (self-hosted):** Dockge → the stack → **Update**.

## For developers

Every push to `main` is built and tested by GitHub Actions: the Windows app and
Android APK go to the **latest** release, the server packages to the **server**
release once the server tests pass. Server tests: see
[tracker/README.md](tracker/README.md#tests).
