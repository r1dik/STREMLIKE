"""Reads public anime pages and prints the graph and the orders."""
import asyncio, base64, json, sys, time, zlib
from dataclasses import asdict
sys.path.insert(0, "tracker")
import httpx
from app import brain, franchise, watch_order

STARTS = ["tt1480925","tt2560140","tt9335498","tt0434665","tt0988818","tt12343534","tt2359704","tt5626028","tt1910272","tt2250192","tt2051178","tt0374407","tt0988824","tt9054364",
 "anilist:20464","anilist:934","anilist:1412","anilist:20605","anilist:467","anilist:136","anilist:356","anilist:1575","anilist:2167","anilist:530","anilist:527"]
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
        videos = {}
        if s.startswith("tt"):
            videos = await franchise.episode_lists(got[1], ids, ["https://v3-cinemeta.strem.io/manifest.json"])
        page = franchise.page(got[0], got[1], ids, s, [], set(), videos)
        print("OK", s, got[1].name, len(got[1].entries), "new titles", len(franchise._titles) - n, "lists", {k: len(v) for k, v in videos.items()}, flush=True)
        if videos:
            for e in page["entries"]:
                if ids[e["key"]].imdb in videos and got[1].entries[e["key"]].title.is_series:
                    print("  SPOT", e["name"][:60], e["episodes"], e["first"], e["last"], sorted(ids[e["key"]].seasons), e["ids"][:2])
    blob = {"titles": {i: asdict(t) if t else None for i, (_, t) in franchise._titles.items()},
            "ids": {i: d for i, (_, d) in franchise._ids.items()},}
    for t in blob["titles"].values():
        if t: t["poster"] = None
    open("live.json", "w").write(json.dumps(blob))
    b = base64.b64encode(zlib.compress(json.dumps(blob).encode(), 9)).decode()
    print("BLOB-START"); [print("B:" + b[i:i+4000]) for i in range(0, len(b), 4000)]; print("BLOB-END")
asyncio.run(main())
