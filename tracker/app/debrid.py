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
