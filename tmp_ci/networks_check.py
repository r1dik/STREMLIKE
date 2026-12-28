"""Temporary: which TMDB networks have these names, from TMDB's own public
network list and network pages. No key."""
import gzip, html, json, re, time, unicodedata, urllib.request
from datetime import date, timedelta

NAMES = """ABC;CBS;NBC;FOX;Fox;The CW;PBS;The WB;UPN;Discovery Channel;Discovery;History;The History Channel;History Channel;TLC;Animal Planet;
National Geographic;Nat Geo;National Geographic Channel;Nat Geo Wild;National Geographic Wild;Food Network;HGTV;Travel Channel;Science Channel;Science;Investigation Discovery;
MotorTrend;Motor Trend;Velocity;Cooking Channel;DIY Network;Magnolia Network;American Heroes Channel;Military Channel;Smithsonian Channel;A&E;Lifetime;
Hallmark Channel;FYI;Oxygen;OWN;Oprah Winfrey Network;Bravo;E!;truTV;Court TV;Spike;Spike TV;Paramount Network;Comedy Central;MTV;VH1;BET;TBS;TNT;USA Network;USA;
Syfy;Sci-Fi Channel;Sci Fi Channel;FX;FXX;AMC;IFC;HBO;Showtime;Starz;Cinemax;Freeform;ABC Family;Fox Family;Fox Family Channel;Cartoon Network;Adult Swim;Boomerang;
Nickelodeon;Nick Jr.;Nick Jr;Nick at Nite;Nicktoons;TeenNick;Disney Channel;Disney XD;Disney Junior;Playhouse Disney;Toon Disney;Fox Kids;Kids' WB;Kids WB;Hub Network;The Hub;Discovery Family;
Discovery Kids;Discovery Life;Discovery Health;Destination America;PBS Kids;G4;G4techTV;TechTV;TV Land;CMT;The Weather Channel;ESPN;WE tv;Game Show Network;GSN;MTV2;Logo;Logo TV;Outdoor Channel;BBC America;Pop;Pop TV;Fuse;
BBC One;BBC Two;BBC Three;BBC Four;ITV;ITV1;Channel 4;Channel 5;Sky One;Sky Atlantic;Dave;E4;CBC;CBC Television;CTV;Teletoon;YTV;
Netflix;Hulu;Prime Video;Amazon;Disney+;Apple TV+;Apple TV;HBO Max;Max;Peacock;Paramount+;CBS All Access;discovery+;Crunchyroll;YouTube Premium;Tubi;Shudder;Telemundo;Univision;Fox Sports 1;WWE Network;Reelz;ION;Ion Television;MeTV;CNN;MSNBC;Fox News;Fox News Channel;CNBC;Up;UPtv;Sundance TV;SundanceTV;MGM+;EPIX;Viceland;Vice TV;AXS TV;Great American Family;Chiller;Speed;Speed Channel;Sportsman Channel;Universal Kids;Sprout;Qubo;Aniplus;Tokyo MX;TV Tokyo;Fuji TV"""
UA = {"User-Agent": "Mozilla/5.0 (network check)", "Accept-Language": "en-US"}

def n(t):
    t = unicodedata.normalize("NFKD", t.lower().replace("+", " plus ").replace("&", " and "))
    return " ".join(re.findall(r"[a-z0-9]+", t))

def get(u):
    with urllib.request.urlopen(urllib.request.Request(u, headers=UA), timeout=40) as r:
        return r.read()

rows = None
for back in range(0, 4):
    d = date.today() - timedelta(days=back)
    try:
        rows = [json.loads(x) for x in gzip.decompress(get(f"https://files.tmdb.org/p/exports/tv_network_ids_{d:%m_%d_%Y}.json.gz")).splitlines() if x.strip()]
        print("export", d, len(rows)); break
    except Exception as e:
        print(d, e)
want = {n(x): x.strip() for x in NAMES.replace("\n", "").split(";") if x.strip()}
hits = [r for r in rows if n(r["name"]) in want]
found = {n(r["name"]) for r in hits}
print("NO MATCH:", [v for k, v in want.items() if k not in found])
for r in sorted(hits, key=lambda r: (n(r["name"]), r["id"])):
    line = f"{r['id']}\t{r['name']}"
    try:
        p = get(f"https://www.themoviedb.org/network/{r['id']}").decode("utf8", "replace")
        title = html.unescape((re.search(r"<title>(.*?)</title>", p, re.S) or [0, "?"])[1]).strip()
        txt = html.unescape(re.sub(r"<[^>]+>", " ", re.sub(r"<(script|style).*?</\1>", " ", p, flags=re.S)))
        txt = re.sub(r"\s+", " ", txt)
        count = re.search(r"([\d,]+)\s+(?:TV )?shows", txt, re.I)
        shows = list(dict.fromkeys(html.unescape(x) for x in re.findall(r'<h2[^>]*>\s*<a[^>]*href="/tv/[^"]*"[^>]*>(?:\s*<span>)?([^<]+)', p)))[:8]
        if r is hits[0]:
            i = p.find("/tv/"); print("RAW", re.sub(r"\s+", " ", p[max(0, i-3000):i+1200]))
            j = txt.find(title[:3]); print("TXT", txt[:1500])
        head = re.search(r"facts.{0,600}", p, re.S)
        line += f"\t{title}\t{count and count[1]}\t{re.sub(r'\s+', ' ', re.sub(r'<[^>]+>', ' ', head[0]))[:200] if head else ''}\t{shows}"
    except Exception as e:
        line += f"\tERR {e}"
    print(line, flush=True)
    time.sleep(0.7)
print("=== ALL")
line = ""
for r in rows:
    line += f"{r['id']}={r['name']} | "
    if len(line) > 3000:
        print(line); line = ""
print(line)
