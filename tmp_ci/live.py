"""Do the Toonami ids open the right shows? (Live: arm, Kitsu, Cinemeta.)"""
import asyncio, os, sys
sys.path.insert(0, "tracker")
import httpx
from app import toonami

async def main():
    async with httpx.AsyncClient(timeout=30, follow_redirects=True, headers={"User-Agent": "MediaTracker"}) as c:
        async def j(u, **k):
            for n in range(4):
                try:
                    r = await c.get(u, **k)
                    if r.status_code == 200: return r.json()
                    if r.status_code == 404: return {}
                except Exception as e: err = e
                await asyncio.sleep(2 + 3 * n)
            return {"_err": 1}
        async def cine(tt, season=None):
            m = (await j(f"https://v3-cinemeta.strem.io/meta/series/{tt}.json")).get("meta") or {}
            v = [x for x in m.get("videos") or [] if (x.get("season") or 0) > 0 and (season is None or x.get("season") == season)]
            return f"{m.get('name')} ({m.get('releaseInfo')}) eps={len(v)} rt={m.get('runtime')}"
        seen = {}
        for s in toonami.SHOWS:
            if s.get("imdb"):
                print("IMDB ", s["name"], "|", s["imdb"], "|", await cine(s["imdb"], s.get("season")), flush=True)
                seen.setdefault(s["imdb"], []).append(s["name"])
                continue
            for mal in s["mal"]:
                a = await j("https://arm.haglund.dev/api/v2/ids", params={"source": "myanimelist", "id": mal})
                k = {}
                if a.get("kitsu"):
                    k = ((await j(f"https://kitsu.io/api/edge/anime/{a['kitsu']}")).get("data") or {}).get("attributes") or {}
                tt = a.get("imdb")
                seen.setdefault(tt, []).append(s["name"])
                print("ANIME", s["name"], "exact" if s["exact"] else "-", "| mal", mal, "kitsu", a.get("kitsu"), "|", (k.get("titles") or {}).get("en") or k.get("canonicalTitle"),
                      "/", k.get("canonicalTitle"), (k.get("startDate") or "")[:4], "eps", k.get("episodeCount"), "| imdb", tt, "|", await cine(tt) if tt else "", flush=True)
        print("SHARED", {t: n for t, n in seen.items() if len(set(n)) > 1})
asyncio.run(main())
