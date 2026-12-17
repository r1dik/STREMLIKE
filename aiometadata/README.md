# AIOMetadata (self-hosted)

[AIOMetadata](https://github.com/cedya77/aiometadata) gives Stream Player its
title pages, episode lists and anime matching. The free public instance
(`https://aiometadata.elfhosted.com/configure`) works fine; running your own on
the server makes title pages faster and doesn't depend on a shared service.

Stream Player reaches addons through your server, so this only needs to be
reachable from the server itself: no HTTPS or domain needed.

## 1. Run it

**One click:** download
[AIOMetadata-Server.zip](https://github.com/r1dik/STREMLIKE/releases/download/server/AIOMetadata-Server.zip),
extract it somewhere permanent (e.g. `C:\Users\<you>\aiometadata`) and
double-click **setup.bat** (allow the admin prompt). It works out your
server's address, starts AIOMetadata, opens port 3232 in the firewall and
opens the configure page. Run setup.bat again any time to update.

Already running it in Dockge? Keep that; there's no need to switch.

**Or in Dockge / `docker compose` yourself:**

In Dockge: **+ Compose**, name it `aiometadata`, paste this, **Deploy**.
Change the address in `HOST_NAME` to your server's (Tailscale) address.

```yaml
services:
  aiometadata:
    image: ghcr.io/cedya77/aiometadata:latest
    container_name: aiometadata
    restart: unless-stopped
    init: true
    tty: true
    ports:
      - 3232:3232
    environment:
      HOST_NAME: http://<server-address>:3232
      REDIS_URL: redis://aiometadata_redis:6379
      DATABASE_URI: sqlite://addon/data/db.sqlite
    volumes:
      - aiometadata_data:/app/addon/data
    depends_on:
      aiometadata_redis:
        condition: service_healthy
    healthcheck:
      test: ["CMD", "wget", "--no-verbose", "--tries=1", "--spider", "http://localhost:3232/health"]
      interval: 30s
      timeout: 10s
      retries: 3
      start_period: 40s

  aiometadata_redis:
    image: redis:latest
    container_name: aiometadata_redis
    restart: unless-stopped
    command: redis-server --appendonly yes --save 3600 1
    volumes:
      - aiometadata_cache:/data
    healthcheck:
      test: ["CMD", "redis-cli", "ping"]
      interval: 10s
      timeout: 5s
      retries: 5

# Kept in Docker's own storage, not a Windows folder: AIOMetadata's
# database (SQLite) can lose saved setups on a folder shared from Windows.
volumes:
  aiometadata_data:
  aiometadata_cache:
```

## 2. Set it up

Open `http://<server-address>:3232/configure`.

- **Moving from another AIOMetadata?** Export your config there
  (Configuration tab) and import it here, so your library and history keep
  matching. Exports leave out API keys: add them again.
- **API keys:** TMDB (required), TVDB (if TVDB is your series or anime
  provider). Fanart.tv and Gemini (AI search) are optional.
- **Providers:** movies TMDB, series TVDB. Anime: keep the same ID provider as
  before (Kitsu if your library has `kitsu:` ids).
- **Catalogs:** you can turn them all off; Stream Player's Browse page has its
  own. Keep **search** on (the app's Search page uses it).
- **Poster ratings:** leave off; Stream Player adds its own rating badges.
- **Integrations (Trakt, Simkl, ...):** not needed; your server tracks watching.
- Set a password, save, and copy the **manifest link**.

## 3. Use it in the app

Settings → Addons: add the new link (keep it first), check a few titles open,
then remove the old AIOMetadata. Other devices and profiles follow through
settings sync.

## Updating

Dockge → `aiometadata` → **Update** (or `docker compose pull && docker compose up -d`).
