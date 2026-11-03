# AIOStreams (self-hosted)

Runs your own private [AIOStreams](https://github.com/Viren070/AIOStreams) on a
Windows PC or server with Docker Desktop. Works great with Stream Player over
Tailscale - no domain or HTTPS certificates needed.

## Setup (and updating)

1. Install [Docker Desktop](https://www.docker.com/products/docker-desktop/)
   and (recommended) [Tailscale](https://tailscale.com/download).
2. Extract this folder somewhere permanent, e.g. `C:\Users\<you>\aiostreams`.
3. Double-click **setup.bat** and allow the admin prompt.

It creates your settings, downloads AIOStreams, opens port 3000 in the firewall,
starts it, and opens the configure page. **Run setup.bat again any time to
update to the newest version** - your settings are kept.

## After setup

1. On the configure page, add your debrid services and scrapers and sort/filter
   the way you like.
2. Copy the manifest link at the end and paste it into **Stream Player →
   Settings → Addons** (remove the old public AIOStreams link).

## Files

| File | What it is |
|---|---|
| `.env` | Your settings: address, secret key, dashboard login. Keep it private and **never change `SECRET_KEY`**. |
| `data/` | Your saved configs. Back this up together with `.env`. |

To change the address (e.g. you set up Tailscale later), edit `BASE_URL` in
`.env`, run setup.bat again, and re-copy your manifest link from the configure page.

## Using the official Stremio app

Stremio only accepts addons over **HTTPS** (except on the same PC). Stream Player
doesn't need that. If you want it in Stremio too, use Tailscale's free HTTPS
(`tailscale serve --bg 3000`) and set `BASE_URL` to the `https://<name>.ts.net`
address it gives you.

## Sharing with friends

Send them this zip (or the link to the **Server packages** release). Each person
runs their own copy with their own debrid accounts - don't share your `.env`.
