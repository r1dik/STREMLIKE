"""BRANCH ONLY: next seasons and AniList scores, asked slowly."""
import asyncio, os, sys
os.environ["API_TOKEN"] = "test-token-0123456789abcdef"
sys.path.insert(0, "tracker")
from app import ratings, seasons
from app.main import setup_database
setup_database()
async def main():
    for i in ["anilist:154587", "mal:52991", "kitsu:46474"]:
        r = await seasons.sequels(i); print("PASS" if r else "FAIL", "sequel", i, r); await asyncio.sleep(4)
    for _ in range(12):
        d, p = await ratings.lookup({"mdblist": "", "omdb": ""}, ["kitsu:46474", "mal:52991"])
        if len(d) >= 2: break
        await asyncio.sleep(3)
    print("PASS" if len(d) >= 2 else "FAIL", "AniList scores", d, p)
asyncio.run(main())
