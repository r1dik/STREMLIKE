"""Trailer links for the app's own video player.

The app plays background trailers with the same player it uses for shows
(lighter than a hidden browser, and works where WebView2 doesn't). YouTube
only gives a page, so yt-dlp turns the video id into a direct video link
here: video only (trailers behind the artwork play muted), 720p at most.

YouTube's links are tied to the address that asked for them, so they work
for devices at home (same internet connection as the server). Links last a
few hours; they're cached for less than that.
"""

from __future__ import annotations

import asyncio
import re
import time

_ID = re.compile(r"^[A-Za-z0-9_-]{11}$")
TTL = 2 * 3600
_cache: dict[str, tuple[float, dict]] = {}
_locks: dict[str, asyncio.Lock] = {}

FORMAT = (
    "bestvideo[height<=720][vcodec^=avc1]/bestvideo[height<=720][vcodec^=vp9]"
    "/bestvideo[height<=720]/best[height<=720]/best"
)


class TrailerError(Exception):
    pass


def valid(yt_id: str) -> bool:
    return bool(_ID.match(yt_id))


def _extract(yt_id: str) -> dict:
    try:
        import yt_dlp  # noqa: PLC0415 - only needed here
    except ImportError as e:
        raise TrailerError("yt-dlp isn't installed on the server") from e
    opts = {"quiet": True, "no_warnings": True, "skip_download": True, "noplaylist": True, "format": FORMAT}
    try:
        with yt_dlp.YoutubeDL(opts) as ydl:
            info = ydl.extract_info(f"https://www.youtube.com/watch?v={yt_id}", download=False)
    except Exception as e:  # noqa: BLE001
        raise TrailerError(str(e).splitlines()[0][:200]) from e
    fmt = info
    if not info.get("url") and info.get("requested_formats"):
        fmt = info["requested_formats"][0]
    url = fmt.get("url")
    if not url:
        raise TrailerError("No playable format")
    return {
        "url": url,
        "height": fmt.get("height"),
        "headers": {k: v for k, v in (fmt.get("http_headers") or info.get("http_headers") or {}).items()
                    if k.lower() in ("user-agent", "referer", "origin")},
    }


async def link(yt_id: str) -> dict:
    if not valid(yt_id):
        raise TrailerError("Not a YouTube video id")
    hit = _cache.get(yt_id)
    if hit and time.monotonic() - hit[0] < TTL:
        return hit[1]
    lock = _locks.setdefault(yt_id, asyncio.Lock())
    async with lock:
        hit = _cache.get(yt_id)
        if hit and time.monotonic() - hit[0] < TTL:
            return hit[1]
        try:
            out = await asyncio.wait_for(asyncio.to_thread(_extract, yt_id), timeout=60)
        except asyncio.TimeoutError as e:
            raise TrailerError("YouTube took too long") from e
        if len(_cache) > 500:
            for k in sorted(_cache, key=lambda k: _cache[k][0])[:100]:
                _cache.pop(k, None)
        _cache[yt_id] = (time.monotonic(), out)
        return out
