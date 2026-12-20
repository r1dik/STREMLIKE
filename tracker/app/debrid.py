"""Debrid account status (TorBox, Real-Debrid): plan and when it runs out.

Uses the API keys saved in the profile's settings. Checked at most every 30
minutes per key, so opening Settings or Home doesn't keep asking.
"""

from __future__ import annotations

import time
from datetime import datetime, timezone

from . import brain

CACHE_SECONDS = 1800
WARN_DAYS = 7
_TORBOX_PLANS = {0: "Free", 1: "Essential", 2: "Pro", 3: "Standard"}

_cache: dict[tuple[str, str], tuple[float, dict]] = {}


def _when(value) -> datetime | None:
    if not value:
        return None
    try:
        d = datetime.fromisoformat(str(value).replace("Z", "+00:00"))
    except ValueError:
        return None
    return d if d.tzinfo else d.replace(tzinfo=timezone.utc)


def _account(service: str, plan: str | None, expires: datetime | None, now: datetime) -> dict:
    days = None if expires is None else max(0, (expires - now).total_seconds() / 86400)
    return {
        "service": service,
        "ok": True,
        "plan": plan,
        "expires": expires.isoformat() if expires else None,
        "days_left": None if days is None else int(days),
        "expired": expires is not None and expires <= now,
        "warn": days is not None and days <= WARN_DAYS,
    }


def parse_torbox(data: dict, now: datetime) -> dict:
    d = data.get("data") or {}
    plan = _TORBOX_PLANS.get(d.get("plan"), str(d.get("plan")) if d.get("plan") is not None else None)
    expires = _when(d.get("premium_expires_at"))
    acc = _account("TorBox", plan, expires, now)
    if d.get("plan") == 0:
        acc["warn"] = False  # the free plan doesn't run out
    return acc


def parse_realdebrid(data: dict, now: datetime) -> dict:
    premium = data.get("type") == "premium"
    acc = _account("Real-Debrid", "Premium" if premium else "Free", _when(data.get("expiration")) if premium else None, now)
    if not premium:
        acc["expired"] = True
        acc["warn"] = True
    return acc


async def _check(service: str, key: str) -> dict:
    hit = _cache.get((service, key))
    if hit and time.monotonic() - hit[0] < CACHE_SECONDS:
        return hit[1]
    name = "TorBox" if service == "torbox" else "Real-Debrid"
    url = ("https://api.torbox.app/v1/api/user/me" if service == "torbox"
           else "https://api.real-debrid.com/rest/1.0/user")
    try:
        r = await brain.client().get(url, headers={"Authorization": f"Bearer {key}"}, timeout=15)
    except Exception as e:  # noqa: BLE001
        return {"service": name, "ok": False, "error": f"Couldn't reach {name}: {e.__class__.__name__}"}
    if r.status_code in (401, 403):
        out = {"service": name, "ok": False, "error": f"{name} didn't accept the API key"}
    elif r.status_code != 200:
        return {"service": name, "ok": False, "error": f"{name} returned {r.status_code}"}
    else:
        now = datetime.now(timezone.utc)
        try:
            data = r.json()
            out = parse_torbox(data, now) if service == "torbox" else parse_realdebrid(data, now)
        except Exception:  # noqa: BLE001
            return {"service": name, "ok": False, "error": f"Couldn't read {name}'s answer"}
    _cache[(service, key)] = (time.monotonic(), out)
    return out


async def status(keys: dict[str, str]) -> list[dict]:
    """One entry per service you added a key for."""
    import asyncio

    jobs = [_check(s, k) for s, k in keys.items() if k]
    return list(await asyncio.gather(*jobs)) if jobs else []


# ------------------------------------------------------------ download progress
#
# An uncached stream makes TorBox download it first. The app shows how far
# along it is: TorBox's list of your torrents, matched to the stream by info
# hash, else by file name, else the newest unfinished one (a guess). The list
# is read at most every few seconds per key, however many players ask.

PROGRESS_SECONDS = 8
GUESS_WINDOW = 20 * 60  # a guess only looks at torrents added in the last 20 min
_lists: dict[str, tuple[float, list]] = {}


def _base(name) -> str:
    return str(name or "").replace("\\", "/").rsplit("/", 1)[-1].strip().lower()


def _fraction(value) -> float | None:
    try:
        p = float(value)
    except (TypeError, ValueError):
        return None
    if p > 1.0:  # some answers give a percentage
        p /= 100.0
    return max(0.0, min(1.0, p))


def _int(value) -> int | None:
    try:
        return int(float(value))
    except (TypeError, ValueError):
        return None


def match_torrent(items: list, hash_: str = "", filename: str = "", name: str = "",
                  now: datetime | None = None) -> tuple[dict | None, bool]:
    """(torrent, guessed). guessed = matched only as the newest unfinished one."""
    items = [t for t in items if isinstance(t, dict)]
    h = (hash_ or "").strip().lower()
    if h:
        for t in items:
            if str(t.get("hash") or "").lower() == h:
                return t, False
    f = _base(filename)
    if f:
        for t in items:
            files = t.get("files") or []
            if any(_base(x.get("short_name") or x.get("name")) == f for x in files if isinstance(x, dict)):
                return t, False
        for t in items:
            if _base(t.get("name")) == f:
                return t, False
    n = (name or "").strip().lower()
    if len(n) >= 6:
        for t in items:
            if n in str(t.get("name") or "").lower():
                return t, False
    now = now or datetime.now(timezone.utc)
    recent = []
    for t in items:
        if t.get("download_finished") or t.get("download_present"):
            continue
        added = _when(t.get("created_at"))
        if added and 0 <= (now - added).total_seconds() <= GUESS_WINDOW:
            recent.append((added, t))
    if recent:
        recent.sort(key=lambda x: x[0], reverse=True)
        return recent[0][1], True
    return None, False


def describe_torrent(t: dict, guessed: bool) -> dict:
    state = str(t.get("download_state") or "").strip()
    finished = bool(t.get("download_finished")) or state.lower() in ("completed", "cached", "uploading", "seeding")
    return {
        "found": True,
        "guessed": guessed,
        "name": t.get("name"),
        "progress": 1.0 if finished else _fraction(t.get("progress")),
        "speed": _int(t.get("download_speed")),
        "eta": None if finished else _int(t.get("eta")),
        "state": state or None,
        "finished": finished,
        "seeds": _int(t.get("seeds")),
        "size": _int(t.get("size")),
    }


async def _torbox_list(key: str) -> list:
    hit = _lists.get(key)
    if hit and time.monotonic() - hit[0] < PROGRESS_SECONDS:
        return hit[1]
    r = await brain.client().get(
        "https://api.torbox.app/v1/api/torrents/mylist",
        params={"bypass_cache": "true"},
        headers={"Authorization": f"Bearer {key}"},
        timeout=10,
    )
    if r.status_code in (401, 403):
        raise PermissionError("TorBox didn't accept the API key")
    r.raise_for_status()
    data = r.json().get("data") or []
    items = data if isinstance(data, list) else [data]
    if len(_lists) > 50:
        _lists.clear()
    _lists[key] = (time.monotonic(), items)
    return items


async def torbox_progress(key: str, hash_: str = "", filename: str = "", name: str = "") -> dict:
    if not key:
        return {"found": False, "reason": "no_key"}
    try:
        items = await _torbox_list(key)
    except PermissionError as e:
        return {"found": False, "reason": "bad_key", "error": str(e)}
    except Exception as e:  # noqa: BLE001
        return {"found": False, "reason": "unreachable", "error": f"Couldn't reach TorBox: {e.__class__.__name__}"}
    t, guessed = match_torrent(items, hash_, filename, name)
    return describe_torrent(t, guessed) if t else {"found": False, "reason": "not_listed"}


# ------------------------------------------------------------ next episode
#
# While you watch, the app sends the stream it would play for the next
# episode. When that stream isn't cached, asking its link once is what makes
# the addon (AIOStreams, Torrentio, ...) hand it to TorBox, so the server does
# that right away: TorBox downloads it while this episode plays, and the next
# one opens without the "Downloading on TorBox" wait. Only the redirects are
# followed; the video itself is never downloaded here.

# Clips addons send while the debrid service is still downloading (same list
# as app/lib/debrid_wait.dart).
DOWNLOADING_CLIPS = {
    "downloading.mp4", "downloading_v2.mp4", "downloading.mkv", "uncached.mp4",
    "torrent_not_downloaded.mp4", "torrent_downloading.mp4",
}
ERROR_CLIPS = {
    "download_failed": "the download failed",
    "no_matching_file": "the torrent doesn't have this episode",
    "store_limit_exceeded": "TorBox has too many downloads going",
    "payment_required": "TorBox needs a paid plan for this",
    "unavailable_for_legal_reasons": "TorBox blocked this file",
    "content_proxy_limit_reached": "too many streams are playing at once",
    "429": "TorBox is getting too many requests",
    "403": "TorBox refused it",
    "401": "TorBox didn't accept the key",
    "500": "the addon had an error",
}
READY_AGAIN_SECONDS = 6 * 3600  # the same link isn't asked again for this long
READY_TIMEOUT = 75
_readied: dict[str, tuple[float, dict]] = {}


def clip_kind(url: str) -> tuple[str, str | None] | None:
    """("downloading", None) or ("failed", reason) when the link is one of the
    addon's clips, else None."""
    try:
        path = _url_path(url)
    except Exception:  # noqa: BLE001
        return None
    segs = [s.lower() for s in path.split("/") if s]
    if not segs:
        return None
    last = segs[-1]
    if last in DOWNLOADING_CLIPS:
        return ("downloading", None)
    if "static" in segs or "exceptions" in segs:
        stem, _, ext = last.rpartition(".")
        if stem and ext in ("mp4", "mkv", "webm") and stem in ERROR_CLIPS:
            return ("failed", ERROR_CLIPS[stem])
    return None


def _url_path(url: str) -> str:
    from urllib.parse import unquote, urlsplit

    return unquote(urlsplit(url).path)


def same_host(url: str, addon_urls: list[str]) -> bool:
    """The link is on the same site as one of this profile's addons (the
    server only asks links your own addons gave out)."""
    from urllib.parse import urlsplit

    try:
        u = urlsplit(url)
    except ValueError:
        return False
    if u.scheme not in ("http", "https") or not u.hostname:
        return False
    for a in addon_urls:
        try:
            m = urlsplit(brain.normalize_url(a))
        except ValueError:
            continue
        if m.hostname and m.hostname.lower() == u.hostname.lower() and (m.port or 0) == (u.port or 0):
            return True
    return False


_BAD_HEADERS = {"host", "content-length", "connection", "transfer-encoding", "range", "cookie"}


def clean_headers(headers: dict | None) -> dict[str, str]:
    out: dict[str, str] = {}
    for k, v in (headers or {}).items():
        k, v = str(k).strip(), str(v)
        if not k or k.lower() in _BAD_HEADERS or len(k) > 64 or len(v) > 1000 or "\n" in k + v or "\r" in k + v:
            continue
        out[k] = v
        if len(out) >= 10:
            break
    return out


async def _follow(url: str, headers: dict[str, str]) -> dict:
    """Ask the link (redirects by hand, no body) and say where it led."""
    import httpx

    at = url
    for _ in range(8):
        kind = clip_kind(at)
        if kind:
            return {"status": kind[0], **({"reason": kind[1]} if kind[1] else {})}
        req = brain.client().build_request("GET", at, headers=headers)
        r = await brain.client().send(req, stream=True, follow_redirects=False)
        try:
            location = r.headers.get("location")
            if r.is_redirect and location:
                at = str(httpx.URL(at).join(location))
                continue
            if 200 <= r.status_code < 300:
                return {"status": "ready"}
            return {"status": "unknown", "reason": f"HTTP {r.status_code}"}
        finally:
            await r.aclose()
    return {"status": "unknown", "reason": "too many redirects"}


async def get_ready(url: str, headers: dict | None = None) -> dict:
    """Make the addon start the debrid download for this stream link.
    status: downloading (TorBox has it now), ready (already downloaded),
    failed (reason says why), unknown (couldn't tell), already (asked lately)."""
    import asyncio

    now = time.monotonic()
    hit = _readied.get(url)
    if hit and now - hit[0] < READY_AGAIN_SECONDS:
        return {**hit[1], "already": True}
    try:
        out = await asyncio.wait_for(_follow(url, clean_headers(headers)), timeout=READY_TIMEOUT)
    except asyncio.TimeoutError:
        out = {"status": "unknown", "reason": "timed out"}
    except Exception as e:  # noqa: BLE001
        out = {"status": "unknown", "reason": f"Couldn't reach the addon: {e.__class__.__name__}"}
    if out["status"] in ("downloading", "ready"):
        if len(_readied) > 200:
            for k, (at, _) in list(_readied.items()):
                if now - at >= READY_AGAIN_SECONDS:
                    _readied.pop(k, None)
        _readied[url] = (now, out)
    return out
