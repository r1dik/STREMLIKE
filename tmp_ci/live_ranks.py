import asyncio, os, sys, tempfile
os.environ["API_TOKEN"] = "x" * 20
os.environ["DATABASE_URL"] = f"sqlite:///{tempfile.mkdtemp()}/t.db"
sys.path.insert(0, "tracker")
from app import categories as k, brain
async def main():
    tags = await k.anilist_tags()
    print("TAGS", len(tags), ", ".join(t["name"] for t in tags))
    for q in ["time travel anime", "isekai anime", "cooking anime", "vampire anime", "music anime", "post apocalyptic anime", "school anime", "samurai anime", "zombie anime"]:
        cat = await k.parse("", q, tags)
        want = {x for t in cat.terms for x in t.tags}; gen = next((t.genre[2] for t in cat.terms if t.genre and t.genre[2]), None)
        if gen: print("RANK", q, "uses genre", gen); continue
        got = {}
        for tag in list(want)[:3]:
            await asyncio.sleep(2.5)
            d = await k._anilist(k._ANIME_QUERY, {"page": 1, "sort": ["POPULARITY_DESC"], "tag": [tag], "rank": 40, "formats": ["TV", "MOVIE", "ONA"]})
            for m in d["Page"]["media"]: got[m["id"]] = m
        rows = sorted(got.values(), key=lambda m: -m["popularity"])
        print("RANK", q, want, "|", "; ".join(f"{(m['title']['english'] or m['title']['romaji'])[:28]} {max(t['rank'] for t in m['tags'] if t['name'] in want)}" for m in rows[:40]))
asyncio.run(main())
