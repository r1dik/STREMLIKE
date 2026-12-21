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
| `aiometadata/` | One-click package for your own AIOMetadata. See [aiometadata/README.md](aiometadata/README.md) |

## Downloads

These links always get the newest version.

| What | Download | What it does |
|---|---|---|
| **Stream Player for Windows** | [StreamPlayer-Windows.zip](https://github.com/r1dik/STREMLIKE/releases/download/latest/StreamPlayer-Windows.zip) | The app for PCs |
| **Stream Player for Android / Fire TV** | [StreamPlayer-Android.apk](https://github.com/r1dik/STREMLIKE/releases/download/latest/StreamPlayer-Android.apk) | One app for phones, tablets, Fire TV and Android TV |
| **Media Tracker (the server)** | [MediaTracker-Server.zip](https://github.com/r1dik/STREMLIKE/releases/download/server/MediaTracker-Server.zip) | Profiles, watch history, library, settings sync, finding streams, invites, watch together |
| **AIOStreams** | [AIOStreams-Server.zip](https://github.com/r1dik/STREMLIKE/releases/download/server/AIOStreams-Server.zip) | Your own private AIOStreams: finds streams with your debrid service |
| **AIOMetadata** | [AIOMetadata-Server.zip](https://github.com/r1dik/STREMLIKE/releases/download/server/AIOMetadata-Server.zip) | Your own AIOMetadata: title pages, episode lists, anime matching |

All releases: [Releases page](https://github.com/r1dik/STREMLIKE/releases) (**latest** = the apps,
**server** = the server packages).

## Self-hosting everything

Everything runs on one Windows PC that stays on (the "server"). Each server
package is a zip with a **setup.bat**: extract it somewhere permanent, double-click
setup.bat, allow the admin prompt. Running setup.bat again later updates it and
keeps your settings.

### What you need

- A Windows PC that stays on, with
  [Docker Desktop](https://www.docker.com/products/docker-desktop/) (start it once
  and let it finish setting up).
- [Tailscale](https://tailscale.com/download) on the server (free), so your own
  devices can reach it away from home. No port forwarding or domain needed.
- A debrid account (TorBox recommended: several places can stream at once;
  Real-Debrid allows one place at a time).
- Free API keys, added later: **TMDB** (themoviedb.org → Settings → API) for
  AIOMetadata and the Browse page; **MDBList** and/or **OMDb** for ratings on
  posters; **TVDB** if AIOMetadata uses TVDB for shows.

### 1. Media Tracker (the server)

1. Download [MediaTracker-Server.zip](https://github.com/r1dik/STREMLIKE/releases/download/server/MediaTracker-Server.zip) and
   extract it to e.g. `C:\Users\<you>\media-tracker`.
2. Double-click **setup.bat**.
3. It shows the **server address** (port 8080, or 8090 if 8080 is taken) and your
   **API key** (already copied to the clipboard). Keep the key private.

It updates itself every 6 hours (or **Update now** in the app, Settings → Server,
or on `http://<server>:<port>/server`) and makes a backup every 24 hours. More in
[tracker/README.md](tracker/README.md).

### 2. AIOStreams (finds your streams)

1. Download [AIOStreams-Server.zip](https://github.com/r1dik/STREMLIKE/releases/download/server/AIOStreams-Server.zip), extract it
   to e.g. `C:\Users\<you>\aiostreams`, double-click **setup.bat**.
2. The configure page opens: add your debrid service and scrapers, sort and
   filter how you like, then copy the **manifest link** at the end.

Keep the `.env` file and `data` folder safe (never change `SECRET_KEY`). Details:
[aiostreams/README.md](aiostreams/README.md).

### 3. AIOMetadata (title pages and episodes)

1. Download [AIOMetadata-Server.zip](https://github.com/r1dik/STREMLIKE/releases/download/server/AIOMetadata-Server.zip), extract
   it to e.g. `C:\Users\<you>\aiometadata`, double-click **setup.bat**.
2. The configure page opens: add your TMDB key (and TVDB if you use it), set a
   password, save, and copy the **manifest link**.
3. **Export** your setup (Configuration tab) and keep the file: importing it puts
   everything back if a setup is ever lost.

Settings and tips (providers, catalogs, Dockge): [aiometadata/README.md](aiometadata/README.md).
The public instance (`https://aiometadata.elfhosted.com/configure`) works too.

### 4. The apps

- **Windows:** download [StreamPlayer-Windows.zip](https://github.com/r1dik/STREMLIKE/releases/download/latest/StreamPlayer-Windows.zip),
  extract it to a folder you can write to (Documents, not Program Files), run
  `Stream Player.exe`.
- **Phone / tablet:** open [StreamPlayer-Android.apk](https://github.com/r1dik/STREMLIKE/releases/download/latest/StreamPlayer-Android.apk)
  (or `http://<server>:<port>/app.apk`) in the phone's browser and install it
  (allow installing from your browser when Android asks).
- **Fire TV / Android TV:** install **Downloader** from the app store, enter
  `http://<server>:<port>/app.apk`, install. On first start it shows a 4-digit
  code: on your phone or PC (already set up) open **Settings → Server → Set up a
  TV**, pick the TV and type the code.

The apps update themselves.

### 5. First run (on your first device)

1. **Settings → Server:** the server address and API key, then **Save & test**.
2. **Settings → Addons:** paste the AIOMetadata link first, then AIOStreams.
3. **Settings → Connected services:** your TMDB key (and AniList login if you use it).
4. **Settings → Home & posters:** your MDBList and/or OMDb key for ratings.
5. **Settings → Profiles:** a profile for everyone in your home (optional).

Settings live on your server, so other devices only need step 1 (or the TV code).
Every profile uses the main profile's addons and keys.

### 6. Away from home and friends (optional)

- **Your own devices away from home:** install Tailscale on them and sign in with
  your account; use the server's Tailscale address (`http://100.x.x.x:<port>`).
- **A public address (so friends need nothing but the app, and your phone works
  without Tailscale):** on the server, in an admin terminal:
  `tailscale funnel --bg <port>`. The first time it asks you to allow HTTPS and
  Funnel. It prints an address like `https://<server>.<tailnet>.ts.net`; put it in
  **Settings → Server → Address for friends**. Only Stream Player's server becomes
  public, nothing else on the PC or your network. `tailscale funnel --https=443 off`
  turns it off.
- **Invite a friend:** see [Friends on your server](#friends-on-your-server).

### Updating

- **Apps:** update themselves (Settings → Updates to check now).
- **Media Tracker:** updates itself every 6 hours, or **Update now**.
- **AIOStreams / AIOMetadata:** run their setup.bat again (or **Update** in Dockge).

## Friends on your server

A friend can use your server from their own home with their own profile:

1. **Invite them:** Settings → Profiles → **Invite a friend**, type their name,
   **Copy link** and send it. It makes them a profile and works once, for 7 days.
   With an **Address for friends** set (above), the link uses it and they need
   nothing but Stream Player. Without it they need Tailscale: share only the
   server with them (Tailscale admin console → **Machines** → the server's **⋯** →
   **Share**).
2. **They join:** install the app (opening the link in a browser shows the
   download links), then Settings → Server → **Join with an invite** and paste it.
   For more devices they choose **Add another device** in Settings → Server on a
   device that's already signed in (a one-time link for their own profile), or
   **Set up another device**. You can also make one with **New link** on their profile.

What friends get:

- Their own profile, history, library, languages, subtitles, playback options,
  AniList. Your addons, server settings and TMDB / ratings keys.
- Only cached streams, and none from debrid services you've hidden (Settings →
  Playback on your main profile).
- They can't see or open other profiles, change addons, see addon links, or manage
  the server. Their profiles are listed under **Settings → Profiles → Friends**,
  not in "Who's watching?".
- **Remove access** signs out all their devices (their profile stays).
- Video goes straight from the debrid service to their device; your server only
  sends lists, progress and settings.

## Casting to TVs

**Play on TV** on a title page (and the cast button in the player) lists:

- TVs and PCs with Stream Player open (Fire TV, Android TV, Windows)
- **Chromecast / Google TV** and **smart TVs that take DLNA** (Samsung, LG, Sony, ...)
- **Roku TVs and sticks**, through the free **Media Assistant** app on the Roku
  (or Roku's own "Play on Roku" player, which some Rokus no longer have). On the
  Roku, set **Settings → System → Advanced system settings → Control by mobile
  apps → Network access** to **Permissive**. If Media Assistant isn't installed,
  the app opens it in the Roku Channel Store: press **Add app** with the Roku
  remote, then cast again. Rokus play some audio formats (DD+, DTS, Atmos) out of
  sync, so the app prefers other releases when casting to one.

The TV plays the stream itself; your phone or PC is the remote.

## Troubleshooting

- **Something's wrong:** Settings → This device → **Send a problem report** sends the
  app's log and the server's log to your server (read them at
  `http://<server>:<port>/server` → Problem reports, or in the `reports`
  folder inside your media-tracker folder). If the app crashed, just open it
  again and send one: the log from before the crash is included.
- **Garbled, striped picture on a TV stick:** the player's **Stream info** has
  **Use software decoding** and **Garbled picture: skip this release**.
- **Background trailers:** they play in YouTube's own player. One that won't play is
  left alone for 6 hours, and the artwork shows instead. On Windows, trailers need
  Microsoft's WebView2; if it's broken, the Trailer button opens YouTube in your
  browser instead.

## For developers

Every push to `main` is built and tested by GitHub Actions: the Windows app and
Android APK go to the **latest** release, the server packages to the **server**
release once the server tests pass. Server tests: see
[tracker/README.md](tracker/README.md#tests).
