"""Branch-only: asks the real public sites the app and server use (no keys, read only)."""
import asyncio, json, os, re, sys, tempfile, time
os.environ["API_TOKEN"] = "x" * 20
os.environ["DATABASE_URL"] = f"sqlite:///{tempfile.mkdtemp()}/t.db"
os.environ["BRAIN_WARM"] = "0"
sys.path.insert(0, "tracker")
from pathlib import Path
from app import brain, browse, categories, filler, seasons, ratings
from app.db import Base, engine
import app.main  # noqa
Base.metadata.create_all(engine)
C = brain.client()
bad = []
def ok(name, good, info=""):
    print(("PASS " if good else "FAIL ") + name, "|", info, flush=True)
    if not good: bad.append(name)
async def step(name, coro):
    try: await coro
    except Exception as e: ok(name, False, repr(e)[:300])
async def cats():
    for q in ["time travel anime", "isekai anime", "cooking anime", "90s mecha anime", "sports anime", "vampire anime",
              "romance comedy anime", "post apocalyptic anime", "heist anime", "music anime", "anime movies about robots", "spy anime"]:
        r = await categories.find("", q)
        a = r["anime"]
        ok(f"category {q!r}", bool(a), f"{len(a)} | matched {r.get('matched')} missed {r.get('missed')} problem {r.get('problem')} | " + ", ".join(i["name"] for i in a[:12]))
        await asyncio.sleep(8)
async def br():
    for r in browse.ANIME_ROWS:
        got = await browse.row("", "anime", r["key"], 1)
        ok(f"browse anime {r['key']}", len(got["items"]) > 5, f"{len(got['items'])} | " + ", ".join(i["name"] for i in got["items"][:4]))
        await asyncio.sleep(2.2)
async def srch():
    for q in ["frieren", "zoids"]:
        r = await browse.search("", q)
        await asyncio.sleep(3); ok(f"search {q}", bool(r["anime"]), ", ".join(i["name"] for i in r["anime"][:6]) + f" | {r.get('problem')}")
async def fil():
    for n, want in [("Naruto Shippuden", 200), ("Bleach", 150), ("One Piece", 90)]:
        r = await filler.lookup([n]); ok(f"filler {n}", len(r["filler"]) > want / 2, f"{r['show']} {len(r['filler'])} filler {len(r['mixed'])} mixed")
async def seq():
    for i in ["anilist:154587", "mal:52991", "kitsu:46474"]:
        r = await seasons.sequels(i); ok(f"sequel {i}", bool(r), str(r)); await asyncio.sleep(3)
async def rat():
    d, p = await ratings.lookup({"mdblist": "", "omdb": ""}, ["kitsu:46474", "mal:52991"])
    for _ in range(10):
        if len(d) >= 2: break
        await asyncio.sleep(2); d, p = await ratings.lookup({"mdblist": "", "omdb": ""}, ["kitsu:46474", "mal:52991"])
    ok("AniList scores", len(d) >= 2, f"{d} pending {p}")
def dart_query(file, start):
    s = Path(file).read_text(); i = s.index(start); return s[s.index("'''", i) + 3: s.index("'''", s.index("'''", i) + 3)]
async def app_queries():
    now = int(time.time())
    async def gql(name, q, v, pick):
        r = await C.post("https://graphql.anilist.co", json={"query": q, "variables": v}, timeout=30)
        j = r.json(); d = j.get("data"); ok(name, r.status_code == 200 and bool(d) and bool(pick(d)), f"{r.status_code} {str(j.get('errors'))[:200]} {str(pick(d) if d else '')[:200]}")
        await asyncio.sleep(2.2)
    s = Path("app/lib/schedule.dart").read_text(); qs = re.findall(r"r'''(.*?)'''", s, re.S)
    await gql("calendar week", qs[0], {"start": now - 86400 * 3, "end": now + 86400 * 4, "page": 1}, lambda d: d["Page"]["airingSchedules"])
    await gql("season browser", qs[1], {"season": "FALL", "year": 2023, "page": 1}, lambda d: [m["title"]["romaji"] for m in d["Page"]["media"]])
    await gql("season search", qs[1], {"season": "FALL", "year": 2023, "page": 1, "search": "frieren"}, lambda d: [m["title"]["romaji"] for m in d["Page"]["media"]])
    a = Path("app/lib/anilist.dart").read_text(); aq = re.findall(r"r'''(.*?)'''", a, re.S)
    rec = next(q for q in aq if "recommendations" in q)
    await gql("recommendations", rec, {"id": 154587}, lambda d: d["Media"]["recommendations"]["nodes"])
async def ids():
    async def g(name, url, params, pick):
        r = await C.get(url, params=params, timeout=30)
        try: v = pick(r.json()) if r.status_code == 200 else None
        except Exception as e: v = None; print(repr(e))
        ok(name, bool(v), f"{r.status_code} {str(v)[:250] if v else r.text[:250]}")
    await g("arm kitsu->anilist", "https://arm.haglund.dev/api/v2/ids", {"source": "kitsu", "id": "46474", "include": "anilist"}, lambda j: j.get("anilist"))
    await g("arm imdb->anilist", "https://arm.haglund.dev/api/v2/imdb", {"id": "tt22248376", "include": "anilist,themoviedb-season,thetvdb-season"}, lambda j: j)
    await g("arm mal", "https://arm.haglund.dev/api/v2/ids", {"source": "kitsu", "id": "46474", "include": "myanimelist"}, lambda j: j.get("myanimelist"))
    await g("aniskip", "https://api.aniskip.com/v2/skip-times/52991/1", [("types[]", "op"), ("types[]", "ed"), ("types[]", "recap"), ("episodeLength", "0")], lambda j: j.get("results"))
    await g("introdb", "https://api.introdb.app/segments", {"imdb_id": "tt0903747", "season": "1", "episode": "2"}, lambda j: j)
    await g("skipdb", "https://api.skipdb.tv/api/segments", {"imdb_id": "tt0903747", "season": "1", "episode": "2"}, lambda j: j)
async def main():
    for n, f in [("cats", cats), ("browse", br), ("search", srch), ("filler", fil), ("sequels", seq), ("ratings", rat), ("app queries", app_queries), ("ids", ids)]:
        await step(n, f()); await asyncio.sleep(65)
    print("FAILED:", bad)
asyncio.run(main())
