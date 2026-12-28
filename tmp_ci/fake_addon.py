"""A pretend Stremio addon with made-up titles and small test videos."""
import json, os, re, struct, sys, threading, time, zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote, urlsplit

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 7001
HERE = os.path.dirname(os.path.abspath(__file__))
MEDIA = {n: open(os.path.join(HERE, "media", n), "rb").read() for n in ("long.mkv", "show.mkv", "clip.mp4", "movie.mkv", "addon.srt")}
# Downloads under 5 MB count as an error clip: a bigger copy for those.
MEDIA["big.mkv"] = MEDIA["movie.mkv"] + bytes([0xEC, 0x01]) + struct.pack(">Q", 6 << 20)[1:] + bytes(6 << 20)
BASE = f"http://127.0.0.1:{PORT}"
LOG, HITS, CFG = [], {}, {"ready_after": 3, "down": False}
LOCK = threading.Lock()


def png(r, g, b, w=100, h=150):
    raw = b"".join(b"\0" + bytes([r, g, b]) * w for _ in range(h))
    ch = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    return b"\x89PNG\r\n\x1a\n" + ch(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + ch(b"IDAT", zlib.compress(raw)) + ch(b"IEND", b"")


def poster(i):
    return f"{BASE}/poster/{i}.png"


def day(n):
    return time.strftime("%Y-%m-%dT00:00:00.000Z", time.gmtime(time.time() + n * 86400))


MOVIES = [{"id": f"tt91{i:03}", "type": "movie", "name": f"Test Movie {i}", "poster": poster(i), "releaseInfo": str(1980 + i),
           "genres": ["Comedy", "Family"] if i % 2 else ["Horror"]} for i in range(60)]
SHOWS = [
    {"id": "tt9001", "type": "series", "name": "Harbor Lights", "poster": poster(101), "genres": ["Drama"]},
    {"id": "tt9002", "type": "series", "name": "Stream Trouble", "poster": poster(102), "genres": ["Drama"]},
    {"id": "kitsu:9003", "type": "series", "name": "Robot Garden", "poster": poster(103), "genres": ["Animation", "Anime"]},
    {"id": "tt9010", "type": "series", "name": "Space Couriers", "poster": poster(110), "genres": ["Animation"]},
    {"id": "kitsu:9012", "type": "series", "name": "Blade Academy", "poster": poster(112), "genres": ["Anime"]},
    {"id": "tt9013", "type": "series", "name": "Broken Show", "poster": poster(113), "genres": ["Drama"]},
    {"id": "kitsu:9014", "type": "series", "name": "Japan Only", "poster": poster(114), "genres": ["Anime"]},
]
LONG = ("tt9010", "kitsu:9012")


def videos(mid):
    if mid.startswith("kitsu"):
        return [{"id": f"{mid}:{e}", "title": f"Seed {e}", "season": 1, "episode": e, "released": day(-20 + e)} for e in range(1, 5)]
    out = [{"id": f"{mid}:{s}:{e}", "title": f"Chapter {s}-{e}", "season": s, "episode": e,
            "released": day(-60 + s * 10 + e)} for s in (1, 2) for e in range(1, 5)]
    out.append({"id": f"{mid}:2:5", "title": "Not out yet", "season": 2, "episode": 5, "released": day(6)})
    return out


def meta(mid):
    m = next((x for x in MOVIES + SHOWS if x["id"] == mid), None)
    if not m:
        return None
    m = dict(m, description="A made-up title for testing.", runtime="24 min", background=poster(500), imdbRating="7.5",
             cast=["Alex Example", "Sam Sample"])
    if mid in LONG or mid in ("tt9013", "kitsu:9014"):
        m["runtime"] = "20 min"
    if m["type"] != "movie":
        m["videos"] = videos(mid)
    return m


def good(name, path="/v/show.mkv", q="1080p", **kw):
    return {"name": f"Test {q}", "title": f"{name}.{q}.WEB-DL.x264-TESTGRP.mkv\n⚡ cached\n🇯🇵 🇺🇸", "url": f"{BASE}{path}?q={q}",
            "behaviorHints": {"filename": f"{name}.{q}.WEB-DL.x264-TESTGRP.mkv", "bingeGroup": f"test|{q}|TESTGRP"}, **kw}


def streams(vid):
    n = re.sub(r"\W+", ".", vid)
    if vid.startswith("tt91"):
        return [good(n, "/v/movie.mkv"), good(n, "/v/big.mkv", "720p")]
    if vid.startswith(LONG):
        return [good(n, "/v/long.mkv"), good(n, "/v/long.mkv", "720p")]
    if vid.startswith("tt9013"):
        return [good(n, "/missing.mkv"), good(n, "/missing2.mkv", "720p")]
    if vid.startswith("kitsu:9014"):
        return [dict(good(n, "/v/long.mkv"), title=f"{n}.1080p.mkv\n⚡ cached\n🇯🇵")]
    bad = lambda q, p: dict(good(n, p, q), name=f"Bad {q}")
    if vid == "tt9002:1:1":  # error clip, 404, then one that works
        return [bad("1080p", "/redirect/download_failed.mp4"), bad("1080p", "/missing.mkv"), good(n)]
    if vid == "tt9002:1:2":  # uncached: downloading for a while, then plays
        return [{"name": "[TB⏳] Test 1080p", "title": f"{n}.1080p.WEB-DL.mkv\n⏳ uncached", "url": f"{BASE}/uncached/{n}",
                 "behaviorHints": {"filename": f"{n}.1080p.WEB-DL.mkv"}}]
    if vid == "tt9002:1:3":  # nothing works
        return [bad("1080p", "/redirect/download_failed.mp4"), bad("720p", "/redirect/500.mp4")]
    if vid == "tt9002:1:4":  # no streams
        return []
    if vid == "tt9002:2:1":  # uncached and never ready, with another choice
        return [{"name": "[TB⏳] Test 1080p", "title": f"{n}.1080p.WEB-DL.mkv\n⏳ uncached", "url": f"{BASE}/uncached/never",
                 "behaviorHints": {"filename": f"{n}.1080p.WEB-DL.mkv"}}, good(n, q="720p")]
    return [good(n), good(n, q="720p"), dict(good(n, q="2160p"), name="Test 4K")]


MANIFEST = {
    "id": "test.addon", "version": "1.0.0", "name": "Test Addon", "description": "Made up", "types": ["movie", "series"],
    "resources": ["catalog", "meta", "stream", "subtitles"],
    "catalogs": [{"type": "movie", "id": "movies", "name": "Test movies", "extra": [{"name": "skip"}, {"name": "search"}, {"name": "genre", "options": ["Comedy", "Horror"]}]},
                 {"type": "series", "id": "shows", "name": "Test shows", "extra": [{"name": "search"}]}]}


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def send(self, body, ctype="application/json", status=200, headers=()):
        if not isinstance(body, bytes):
            body = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        for k, v in headers:
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def media(self, name):
        data = MEDIA[name]
        ctype = {"mkv": "video/x-matroska", "mp4": "video/mp4", "srt": "application/x-subrip"}[name.split(".")[-1]]
        m = re.match(r"bytes=(\d+)-(\d*)", self.headers.get("Range") or "")
        if not m:
            return self.send(data, ctype, headers=[("Accept-Ranges", "bytes")])
        a = int(m[1])
        b = min(int(m[2]) if m[2] else len(data) - 1, len(data) - 1)
        if a >= len(data):
            return self.send(b"", ctype, 416, [("Content-Range", f"bytes */{len(data)}")])
        self.send(data[a:b + 1], ctype, 206, [("Accept-Ranges", "bytes"), ("Content-Range", f"bytes {a}-{b}/{len(data)}")])

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        try:
            self.answer()
        except (ConnectionError, OSError):
            self.close_connection = True

    def answer(self):
        path = unquote(urlsplit(self.path).path)
        if path == "/_log":
            return self.send(LOG)
        if path.startswith("/_set/"):  # /_set/key/value
            _, _, k, v = path.split("/")
            CFG[k] = json.loads(v)
            HITS.clear()
            return self.send(CFG)
        with LOCK:
            LOG.append(f"{self.command} {path} {self.headers.get('Range') or ''}".strip())
            HITS[path] = HITS.get(path, 0) + 1
        if path.startswith("/v/") or path.startswith("/static/"):
            n = path.split("/")[-1]
            return self.media("clip.mp4" if path.startswith("/static/") else n)
        if path.startswith("/poster/"):
            i = int(re.search(r"\d+", path)[0])
            return self.send(png(40 + i * 37 % 200, 40 + i * 71 % 200, 40 + i * 13 % 200), "image/png")
        if path.startswith("/redirect/"):
            return self.send(b"", "text/plain", 302, [("Location", "/static/" + path.split("/")[-1])])
        if path.startswith("/uncached/"):
            ready = not path.endswith("never") and HITS[path] > CFG["ready_after"]
            return self.send(b"", "text/plain", 302, [("Location", "/v/show.mkv" if ready else "/static/downloading.mp4")])
        if CFG["down"]:
            return self.send({"err": "down"}, status=503)
        if path == "/manifest.json":
            return self.send(MANIFEST)
        m = re.match(r"/(catalog|meta|stream|subtitles)/(\w+)/(.+?)(?:/([^/]+))?\.json$", path)
        if not m:
            return self.send({"err": "not found"}, status=404)
        res, typ, i, extra = m.groups()
        ex = dict(x.split("=", 1) for x in (extra or "").split("&") if "=" in x)
        if res == "catalog":
            items = MOVIES if i == "movies" else SHOWS
            if "search" in ex:
                items = [x for x in items if ex["search"].lower() in x["name"].lower()]
            if "genre" in ex:
                items = [x for x in items if ex["genre"] in x["genres"]]
            skip = int(ex.get("skip", 0))
            return self.send({"metas": items[skip:skip + 20]})
        if res == "meta":
            return self.send({"meta": meta(i)})
        if res == "stream":
            return self.send({"streams": streams(i)})
        self.send({"subtitles": [{"id": "s1", "url": f"{BASE}/v/addon.srt", "lang": "eng"}]})


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
