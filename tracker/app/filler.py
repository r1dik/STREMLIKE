"""Filler episodes for anime, from Anime Filler List (animefillerlist.com).

Each show page has a quick list: "Filler Episodes: 29, 66, 123-125, ..." and
"Mixed Canon/Filler Episodes: ...". Numbers count from the first episode of
the whole show. Results are kept for a day (shows that aren't listed: also a
day, so new seasons get picked up).
"""

from __future__ import annotations

import re
import time
from html import unescape

from . import brain

BASE = "https://www.animefillerlist.com/shows/"
TTL = 24 * 3600

_pages: dict[str, tuple[float, dict | None]] = {}  # slug -> (when, result)

_TAGS = re.compile(r"<[^>]+>")
_FILLER = re.compile(r"(?<![/\w])Filler Episodes:\s*([\d,\-\s]+)", re.IGNORECASE)
_MIXED = re.compile(r"Mixed Canon/Filler Episodes:\s*([\d,\-\s]+)", re.IGNORECASE)


def episode_numbers(text: str) -> list[int]:
    """"29, 66, 123-125" -> [29, 66, 123, 124, 125]."""
    out: list[int] = []
    for part in text.split(","):
        part = part.strip()
        m = re.fullmatch(r"(\d+)\s*-\s*(\d+)", part)
        if m:
            a, b = int(m.group(1)), int(m.group(2))
            if 0 < a <= b and b - a < 2000:
                out.extend(range(a, b + 1))
        elif part.isdigit():
            out.append(int(part))
    return sorted(set(out))


def parse(html: str) -> dict:
    text = re.sub(r"\s+", " ", unescape(_TAGS.sub(" ", html)))
    filler = _FILLER.search(text)
    mixed = _MIXED.search(text)
    return {
        "filler": episode_numbers(filler.group(1)) if filler else [],
        "mixed": episode_numbers(mixed.group(1)) if mixed else [],
    }


def slugs(names: list[str]) -> list[str]:
    """Anime Filler List page names to try for these titles."""
    out: list[str] = []
    for name in names:
        n = name.lower().replace("&", "and")
        n = re.sub(r"['’`]", "", n)
        # Only the full title: a shortened one ("Bleach: Thousand-Year Blood
        # War" -> "bleach") would be a different show with other numbering.
        slug = re.sub(r"[^a-z0-9]+", "-", n).strip("-")
        if slug and slug not in out:
            out.append(slug)
    return out[:6]


async def _page(slug: str) -> dict | None:
    hit = _pages.get(slug)
    if hit and time.monotonic() - hit[0] < TTL:
        return hit[1]
    try:
        r = await brain.client().get(BASE + slug, timeout=15, follow_redirects=True)
    except Exception:  # noqa: BLE001
        return None  # couldn't ask: try again next time
    result = None
    if r.status_code == 200 and "Episodes:" in r.text:
        result = {"show": slug, **parse(r.text)}
    elif r.status_code not in (404, 410):
        return None
    _pages[slug] = (time.monotonic(), result)
    return result


async def lookup(names: list[str]) -> dict:
    """{"show": slug, "filler": [...], "mixed": [...]} or {"show": None}."""
    for slug in slugs([n for n in names if n and n.strip()]):
        found = await _page(slug)
        if found:
            return found
    return {"show": None, "filler": [], "mixed": []}
