"""Reads public anime pages and prints the graph and the orders."""
import asyncio, base64, json, sys, time, zlib
from dataclasses import asdict
sys.path.insert(0, "tracker")
import httpx
from app import brain, franchise, watch_order

STARTS = ["anilist:5081","anilist:16498","anilist:101922","anilist:30","anilist:9253","anilist:356","anilist:10087","anilist:1575","anilist:849","anilist:13601",
 "anilist:97986","anilist:4654","anilist:6213","anilist:121","anilist:5114","anilist:223","anilist:80","anilist:21459","anilist:113415","anilist:11061","anilist:269",
 "anilist:918","anilist:14719","anilist:11757","anilist:43","anilist:2001","anilist:101280","anilist:1","anilist:199","anilist:777","anilist:20","anilist:21","anilist:235",
 "tt0388629","tt2560140","tt9335498","tt1910272","tt0213338","tt5311514","tt2098220","tt0877057","tt5626028"]
last = [0.0]
async def pace(req):
    if "anilist" in req.url.host:
        await asyncio.sleep(max(0, last[0] + 2.2 - time.monotonic())); last[0] = time.monotonic()
real = franchise.fetch
async def patient(ids):
    for _ in range(6):
        try: return await real(ids)
        except httpx.HTTPStatusError as e:
            if e.response.status_code != 429: raise
            w = int(e.response.headers.get("retry-after") or 60); print("429, waiting", w, flush=True); await asyncio.sleep(w + 1)
    return await real(ids)
franchise.fetch = patient
async def main():
    brain._client = httpx.AsyncClient(timeout=25, follow_redirects=True, headers={"User-Agent": "MediaTracker"}, event_hooks={"request": [pace]})
    rounds = {}
    for s in STARTS:
        n = len(franchise._titles)
        try: got = await franchise.order_for(s, None, "movie" if s == "tt5311514" else "series")
        except Exception as e: print("FAIL", s, type(e).__name__, str(e)[:200], flush=True); continue
        if not got: print("NONE", s); continue
        ids = await franchise.ids_for(got[1])
        print("OK", s, got[1].name, len(got[1].entries), "new titles", len(franchise._titles) - n, flush=True)
    blob = {"titles": {i: asdict(t) if t else None for i, (_, t) in franchise._titles.items()},
            "ids": {i: d for i, (_, d) in franchise._ids.items()},
            "shows": {k: [{**a, "seasons": sorted(a["seasons"])} for a in v] for k, (_, v) in franchise._shows.items()}}
    for t in blob["titles"].values():
        if t: t["poster"] = None
    open("live.json", "w").write(json.dumps(blob))
    b = base64.b64encode(zlib.compress(json.dumps(blob).encode(), 9)).decode()
    print("BLOB-START"); [print("B:" + b[i:i+4000]) for i in range(0, len(b), 4000)]; print("BLOB-END")
asyncio.run(main())
