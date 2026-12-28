"""TV channels: flip to one and land in the middle of whatever's on.

A channel is a set of shows (one of your lists, a typed category, or the
ready-made Toonami) and a schedule that runs on its own clock:

- The day's line-up starts at 4 PM where you watch and keeps the same order
  every day, one episode of each show in turn. So a show is on at about the
  same time each day, and carries on with its next episode the day after.
  With more shows than fit in a day, the ones at the end take turns.
- The next 24 hours are planned, and only when someone looks at the guide, so
  shows don't run ahead for days while nobody is watching.
- Streams are looked up once per show (spread out) to leave out shows with
  nothing ready to play, then only for what's on and what comes right after.
  Never for the whole schedule: that would hammer the addons and TorBox.
- Only streams that are ready to play count. A channel never starts a
  download.

Nothing here touches progress, history or AniList.
"""

from __future__ import annotations

import asyncio
import json
import re
import threading
import time
from types import SimpleNamespace
from typing import Any, Awaitable, Callable
from urllib.parse import quote

from sqlalchemy import delete, func, select
from sqlalchemy.orm import Session

from . import brain, categories, lists, seasons, server_log, toonami
from .db import SessionLocal
from .models import Channel, ChannelShow, ChannelSlot, CustomList

HOUR = 3600
DAY = 86400
DAY_START = 16 * 3600  # the line-up starts at 4 PM local time
EARLY = 12 * 60  # the new day may start this much before that
AHEAD = DAY  # how far the schedule is planned
MAX_CHANNELS = 30
MAX_SHOWS = 150
RELOAD_EVERY = 7 * DAY  # episode lists, and shows that had no stream
PAUSE = 6  # seconds between shows while checking them for streams
FOUND_TTL = 40 * 60
FAILED_TTL = 10 * 60

# Changes to a schedule happen one at a time (they're quick; looking up
# streams happens outside of it).
_lock = threading.RLock()


def now_s() -> int:
    return int(time.time())


# ---------------------------------------------------------------- set by main.py

async def _none(*_: Any) -> Any:
    return None


class _Hooks:
    """What this module needs from main.py (settings, keys)."""
    settings: Callable[[int], dict] = staticmethod(lambda _uid: {})
    hidden: Callable[[Any, dict], Awaitable[set[str]]] = staticmethod(_none)
    tmdb_key: Callable[[int], Awaitable[str]] = staticmethod(_none)


hooks = _Hooks()


# ---------------------------------------------------------------- what a show is

def shows_from_items(items: list[dict]) -> list[dict]:
    """Titles as lists and category search give them -> channel shows. Anime
    go by their Kitsu id first (one exact season), then IMDb."""
    out = []
    for i in items:
        ids = [i.get("id"), *(i.get("aliases") or [])]
        ids = [x for x in ids if isinstance(x, str) and x]
        if not ids:
            continue
        anime = i.get("kind") == "anime" or bool(i.get("anime"))
        if anime:
            order = ("kitsu:", "tt", "mal:", "anilist:")
            tries = [x for p in order for x in ids if x.startswith(p)] or ids[:1]
        else:
            tries = ids[:1]
        out.append({
            "key": ids[0], "name": i.get("name") or ids[0], "poster": i.get("poster"),
            "movie": i.get("type") == "movie", "anime": anime,
            "sources": [[{"id": x}] for x in dict.fromkeys(tries)],
        })
    return out


def toonami_shows() -> list[dict]:
    out = []
    for s in toonami.SHOWS:
        if s.get("mal"):
            src: dict[str, Any] = {"mal": s["mal"]}
            key = f"mal:{s['mal'][0]}"
        else:
            src = {"id": s["imdb"], **{k: s[k] for k in ("season", "minutes") if s.get(k)}}
            key = s["imdb"] + (f":{s['season']}" if s.get("season") else "")
        out.append({"key": key, "name": s["name"], "poster": None, "movie": False, "anime": s["anime"],
                    "sources": [[src]]})
    return out


async def _resolve(sources: list) -> list | None:
    """MyAnimeList ids -> the ids addons know. None: the id site didn't
    answer, so ask again later."""
    out = []
    for parts in sources:
        if not (len(parts) == 1 and parts[0].get("mal")):
            out.append(parts)
            continue
        maps = [await seasons._map_ids("myanimelist", str(m)) for m in parts[0]["mal"]]
        if not all(maps):
            return None
        out.append([{"id": f"kitsu:{m['kitsu']}" if m.get("kitsu") else f"mal:{mal}"}
                    for m, mal in zip(maps, parts[0]["mal"])])
        out.append([{"id": f"mal:{mal}"} for mal in parts[0]["mal"]])
        tts = [m.get("imdb") for m in maps]
        if all(isinstance(t, str) and t.startswith("tt") for t in tts):
            out.append([{"id": t} for t in dict.fromkeys(tts)])
    seen, unique = set(), []
    for parts in out:
        k = json.dumps(parts, sort_keys=True)
        if k not in seen:
            seen.add(k)
            unique.append(parts)
    return unique


def minutes_of(text: Any) -> float | None:
    """ "24 min", "1h 45min", "1:45:00", 24 -> minutes."""
    if isinstance(text, (int, float)):
        return float(text) if 0 < text < 600 else None
    s = str(text or "").lower()
    clock = re.match(r"^\s*(\d+):(\d\d)(?::(\d\d))?\s*$", s)
    if clock:
        a, b, c = clock.groups()
        return (int(a) * 60 + int(b) if c else int(a) + int(b) / 60) or None
    h = re.search(r"(\d+)\s*h", s)
    m = re.search(r"(\d+)\s*(?:m|$)", s)
    total = (int(h.group(1)) * 60 if h else 0) + (int(m.group(1)) if m else 0)
    return float(total) if 0 < total < 600 else None


def episodes_of(meta: dict, *, season: int | None = None, movie: bool = False, minutes: float | None = None,
                now: float | None = None) -> list[list]:
    """[video id, meta id, type, season, episode, title, minutes] for every
    episode that's out, in order, without specials."""
    now = time.time() if now is None else now
    mid, type_ = str(meta.get("id") or ""), str(meta.get("type") or ("movie" if movie else "series"))
    if movie:
        return [[mid, mid, type_, None, None, "", minutes_of(meta.get("runtime")) or 105]]
    # Some sites give a show's length as "1 min" or "160 min".
    usual = minutes_of(meta.get("runtime")) or 0
    usual = minutes or (usual if 15 <= usual <= 70 else 24)
    rows = []
    for v in meta.get("videos") or []:
        if not isinstance(v, dict) or not v.get("id"):
            continue
        s = v.get("season") if isinstance(v.get("season"), int) else 1
        e = v.get("episode") if isinstance(v.get("episode"), int) else v.get("number")
        if s <= 0 or (season is not None and s != season):
            continue
        out = seasons._released(v)
        if out is not None and out.timestamp() > now:
            continue
        rows.append((s, e if isinstance(e, int) else 0,
                     [str(v["id"]), mid, type_, s, e if isinstance(e, int) else None,
                      str(v.get("title") or v.get("name") or ""), own if (own := minutes_of(v.get("runtime")) or 0) >= 3 else usual]))
    rows.sort(key=lambda r: r[:2])
    return [r[2] for r in rows]


async def _meta(addons: list[str], id_: str, movie: bool) -> tuple[dict | None, bool]:
    """(details, an addon failed) from the first of the profile's addons that
    knows this id."""
    failed = False
    for type_ in (("movie",) if movie else ("series", "anime")):
        for u in addons:
            url = brain.normalize_url(u)
            try:
                m = await brain.fetch_json(url)
                if not isinstance(m, dict) or not brain.supports(m, "meta", type_, id_):
                    continue
                base = url[: -len("/manifest.json")]
                mid = quote(id_, safe="!~*'()")
                data = await brain.fetch_json(f"{base}/meta/{type_}/{mid}.json")
            except Exception as e:  # noqa: BLE001
                # "Not found" is an answer; anything else is worth another try.
                failed = failed or getattr(getattr(e, "response", None), "status_code", 500) != 404
                continue
            meta = data.get("meta") if isinstance(data, dict) else None
            if isinstance(meta, dict) and meta.get("id") and (movie or meta.get("videos")):
                return meta, failed
    return None, failed


async def _load(addons: list[str], parts: list[dict], movie: bool) -> tuple[list[list], str | None, bool]:
    """(episodes of every part in order, poster, an addon failed)."""
    eps: list[list] = []
    poster = None
    failed = False
    for p in parts:
        meta, bad = await _meta(addons, p["id"], movie)
        if meta is None:
            failed = failed or bad
            continue
        eps += episodes_of(meta, season=p.get("season"), movie=movie, minutes=p.get("minutes"))
        poster = poster or meta.get("poster")
    return eps, poster, failed


# ---------------------------------------------------------------- the schedule

def day_of(t: int, tz: int) -> int:
    """The broadcast day a programme starting now belongs to."""
    return (t + EARLY + tz * 60 - DAY_START) // DAY


def day_start(day: int, tz: int) -> int:
    return day * DAY + DAY_START - tz * 60


def day_order(shows: list[int], minutes: float, day: int) -> list[int]:
    """The day's order. Everything that fits keeps its place every day; when
    there's more than a day of shows, the last places take turns."""
    n = len(shows)
    fit = max(1, int(1440 // max(minutes, 1)))
    if n <= fit:
        return shows
    fixed = max(0, 2 * fit - n)
    shared = shows[fixed:]
    turn = (day * (fit - fixed)) % len(shared)
    return shows[:fixed] + shared[turn:] + shared[:turn]


def _eps(show: ChannelShow) -> list[list]:
    try:
        return json.loads(show.episodes) or []
    except ValueError:
        return []


def _active(db: Session, ch: Channel) -> list[ChannelShow]:
    rows = db.scalars(select(ChannelShow).where(
        ChannelShow.channel_id == ch.id, ChannelShow.removed.is_(False), ChannelShow.status.in_(("new", "ok")),
        ChannelShow.loaded_at > 0).order_by(ChannelShow.pos, ChannelShow.id))
    return [s for s in rows if s.episodes not in ("", "[]")]


def _fill(slot: ChannelSlot, show: ChannelShow, eps: list[list], ep: int, instead: str | None = None) -> int:
    """Puts an episode in a slot; returns its length in seconds. [instead]:
    the show it was swapped in for (the guide says so)."""
    video, meta, type_, season, number, title, minutes = eps[ep]
    slot.show_id, slot.ep = show.id, ep
    slot.data = json.dumps({"video_id": video, "meta_id": meta, "type": type_, "season": season, "episode": number,
                            "name": show.name, "title": title, "poster": show.poster,
                            **({"instead": instead} if instead else {})})
    return max(60, int(minutes * 60))


def plan(db: Session, ch: Channel, now: int, until: int | None = None) -> None:
    """Fills the schedule up to [until] (a day from now)."""
    until = until or now + AHEAD
    db.execute(delete(ChannelSlot).where(ChannelSlot.channel_id == ch.id, ChannelSlot.ends < now - DAY))
    last = db.scalars(select(ChannelSlot).where(ChannelSlot.channel_id == ch.id)
                      .order_by(ChannelSlot.starts.desc(), ChannelSlot.id.desc()).limit(1)).first()
    if last is not None and last.ends >= until:
        return
    shows = _active(db, ch)
    if not shows:
        return
    by_id = {s.id: s for s in shows}
    eps = {s.id: _eps(s) for s in shows}
    ids = [s.id for s in shows]
    usual = sum(sum(e[6] for e in v) / len(v) for v in eps.values()) / len(eps)
    today = day_of(now, ch.tz)
    if last is not None and (last.ends > now or last.day == today):
        t, day, idx = last.ends, last.day, last.idx + 1
    else:
        t, day, idx = min(day_start(today, ch.tz), now), today, 0
    for _ in range(3000):
        if t >= until:
            break
        d = day_of(t, ch.tz)
        if d > day:
            day, idx = d, 0
        order = day_order(ids, usual, day)
        show = by_id[order[idx % len(order)]]
        ep = show.next_ep % len(eps[show.id])
        slot = ChannelSlot(channel_id=ch.id, starts=t, day=day, idx=idx)
        length = _fill(slot, show, eps[show.id], ep)
        slot.ends = t + length
        # What was on before anyone looked isn't kept, and the show doesn't
        # move on for it.
        if slot.ends > now + 60:
            db.add(slot)
            show.next_ep = ep + 1
        t += length
        idx += 1
    db.flush()


def replan(db: Session, ch: Channel, now: int) -> None:
    """The shows changed: plan again from the next programme on."""
    later = list(db.scalars(select(ChannelSlot).where(ChannelSlot.channel_id == ch.id, ChannelSlot.starts > now)
                            .order_by(ChannelSlot.starts, ChannelSlot.id)))
    back: dict[int, int] = {}
    for s in later:
        back.setdefault(s.show_id, s.ep)
        db.delete(s)
    for show_id, ep in back.items():
        show = db.get(ChannelShow, show_id)
        if show is not None:
            show.next_ep = ep
    db.flush()
    plan(db, ch, now)


def on_at(db: Session, channel_id: int, t: int) -> ChannelSlot | None:
    return db.scalars(select(ChannelSlot).where(ChannelSlot.channel_id == channel_id, ChannelSlot.ends > t)
                      .order_by(ChannelSlot.starts, ChannelSlot.id).limit(1)).first()


def after(db: Session, slot: ChannelSlot) -> ChannelSlot | None:
    return db.scalars(select(ChannelSlot).where(ChannelSlot.channel_id == slot.channel_id, ChannelSlot.starts > slot.starts)
                      .order_by(ChannelSlot.starts, ChannelSlot.id).limit(1)).first()


def _set_end(db: Session, slot: ChannelSlot, ends: int) -> None:
    """Changes when a programme ends; everything after it moves along."""
    by = ends - slot.ends
    if not by:
        return
    for s in db.scalars(select(ChannelSlot).where(ChannelSlot.channel_id == slot.channel_id,
                                                  ChannelSlot.starts > slot.starts)):
        s.starts += by
        s.ends += by
    slot.ends = ends
    db.flush()


def set_length(db: Session, slot: ChannelSlot, seconds: float, now: int) -> None:
    """The player opened it and knows how long it really is."""
    if slot.timed or not 60 <= seconds <= 6 * 3600 or slot.starts > now + 60:
        return
    slot.timed = True
    _set_end(db, slot, slot.starts + int(seconds))


_bad: dict[int, float] = {}  # shows that were swapped out lately: not the first pick as a stand-in


def swap(db: Session, ch: Channel, slot: ChannelSlot, ep: int | None = None) -> bool:
    """This one can't be played: another episode of the same show ([ep]), or
    another show in its place. False when there's nothing else."""
    if ep is not None:
        show = db.get(ChannelShow, slot.show_id)
        eps = _eps(show) if show else []
        if not eps:
            return False
        length = _fill(slot, show, eps, ep % len(eps))
        show.next_ep = max(show.next_ep, ep + 1)
    else:
        planned = list(db.scalars(select(ChannelSlot.show_id).where(
            ChannelSlot.channel_id == ch.id, ChannelSlot.ends > slot.starts - 3 * 3600)
            .order_by(ChannelSlot.starts)))
        shows = [s for s in _active(db, ch) if s.id != slot.show_id]
        if not shows:
            return False
        # One that isn't on for a while, and that's known to play if possible.
        _bad[slot.show_id] = time.monotonic()
        shows.sort(key=lambda s: (time.monotonic() - _bad.get(s.id, -HOUR) < HOUR, s.id in planned, s.status != "ok", -planned.index(s.id) if s.id in planned else 0, s.pos))
        show = shows[0]
        eps = _eps(show)
        ep = show.next_ep % len(eps)
        had = json.loads(slot.data)
        length = _fill(slot, show, eps, ep, instead=had.get("instead") or had.get("name"))
        show.next_ep = ep + 1
    slot.timed = False
    _set_end(db, slot, slot.starts + length)
    return True


# ---------------------------------------------------------------- streams

_READY = re.compile(r"⚡|(?<!un)(?<!not )\bcached\b|\binstant\b|\[(?:TB|RD|AD|PM|DL|ED|OC)\s?\+\]", re.IGNORECASE)
_found: dict[tuple, tuple[float, list[dict], bool]] = {}
_screen: dict[int, tuple[int, bool]] = {}  # channel -> the last device's (height, TrueHD)


def fits(stream: dict, lang: str, anime: bool, my_audio: bool) -> bool:
    """Ready to play, and in your language. An anime release that doesn't say
    its language is usually Japanese, so it has to say it (or be "multi")."""
    if not str(stream.get("url") or "").startswith("http") or brain.parse_info(stream).uncached:
        return False
    if not my_audio:
        return True
    l = brain.parse_languages(stream)
    score = l.audio_score(lang)
    return score == 2 or l.multi_audio or (score == 1 and not anime)


def pick(found: dict, lang: str, anime: bool, my_audio: bool, most: int = 8) -> list[dict]:
    """The streams a channel may play, best first: the profile's own ranking,
    with the ones that say they're ready ahead of the ones that don't say."""
    groups = found.get("addons") or []
    out = []
    for gi, si in found.get("ranked") or []:
        s = groups[gi]["streams"][si]
        if fits(s, lang, anime, my_audio):
            out.append({"addon": groups[gi].get("addon") or "", "stream": s})
    out.sort(key=lambda o: _READY.search(" ".join(brain._text_parts(o["stream"]))) is None)
    return out[:most]


async def look_up(ch: Channel, data: dict, anime: bool) -> tuple[list[dict], bool]:
    """(streams ready to play, whether the addons answered at all)."""
    height, truehd = _screen.get(ch.id, (1080, False))
    ck = (ch.user_id, data["video_id"], height, truehd, ch.my_audio)
    hit = _found.get(ck)
    if hit and time.monotonic() - hit[0] < (FOUND_TTL if hit[1] else FAILED_TTL):
        return hit[1], hit[2]
    settings = await asyncio.to_thread(hooks.settings, ch.user_id)
    hidden = await hooks.hidden(SimpleNamespace(id=ch.user_id), settings) or set()
    found = await brain.find_streams(settings, data["type"], data["video_id"], data["meta_id"], height,
                                     truehd_ok=truehd, auto_hidden=hidden, cached_only=True)
    lang = str(settings.get("audioLang") or "") or "eng"
    streams = pick(found, lang, anime, ch.my_audio)
    groups = found.get("addons") or []
    answered = not groups or any(not g.get("error") for g in groups)
    if answered:
        if len(_found) > 400:
            for k in sorted(_found, key=lambda k: _found[k][0])[:100]:
                _found.pop(k, None)
        _found[ck] = (time.monotonic(), streams, answered)
    return streams, answered


def forget(ch: Channel, video_id: str) -> None:
    for k in [k for k in _found if k[0] == ch.user_id and k[1] == video_id]:
        _found.pop(k, None)


# ---------------------------------------------------------------- getting shows ready

_working: set[int] = set()
_again: set[int] = set()  # changed while being worked on
_tasks: set[asyncio.Task] = set()


def start_work(channel_id: int) -> None:
    """Loads and checks a channel's new shows in the background."""
    if channel_id in _working:
        _again.add(channel_id)
        return
    t = asyncio.create_task(work(channel_id))
    _tasks.add(t)
    t.add_done_callback(_tasks.discard)


def _read(channel_id: int) -> tuple[Channel | None, list[ChannelShow]]:
    with SessionLocal() as db:
        ch = db.get(Channel, channel_id)
        rows = list(db.scalars(select(ChannelShow).where(ChannelShow.channel_id == channel_id, ChannelShow.removed.is_(False))
                               .order_by(ChannelShow.pos, ChannelShow.id))) if ch else []
        return ch, rows


def _change(channel_id: int, what: Callable[[Session, Channel], Any]) -> Any:
    """Runs a change to a channel in one go (None if it was deleted)."""
    with _lock, SessionLocal() as db:
        ch = db.get(Channel, channel_id)
        if ch is None:
            return None
        out = what(db, ch)
        db.commit()
        return out


def _needs_load(s: ChannelShow, now: int) -> bool:
    return s.loaded_at == 0 or now - s.loaded_at > RELOAD_EVERY


def _needs_check(s: ChannelShow, now: int) -> bool:
    return s.checked_at == 0 or (s.status == "none" and now - s.checked_at > RELOAD_EVERY)


async def _use_source(ch: Channel, show_id: int, sources: list, first: int, keep: bool) -> str:
    """Loads episodes from the first source (from number [first]) that has
    any. "ok", "missing" (no addon knows it) or "later" (couldn't ask)."""
    settings = await asyncio.to_thread(hooks.settings, ch.user_id)
    addons = brain.profile_setup(settings, None, 1080)[0]
    movie = await asyncio.to_thread(lambda: getattr(_show(show_id), "movie", False))
    later = False
    for n in range(first, len(sources)):
        eps, poster, failed = await _load(addons, sources[n], movie)
        later = later or failed
        if not eps or (failed and not movie and len(sources[n]) > 1):
            continue

        def save(db: Session, c: Channel, n: int = n, eps: list = eps, poster: str | None = poster) -> None:
            s = db.get(ChannelShow, show_id)
            if s is None:
                return
            old = _eps(s)
            s.sources = json.dumps(sources)
            if keep and s.source == n and old:
                # New episodes may be in it now: stay at the same one.
                want = old[s.next_ep % len(old)][0]
                s.next_ep = next((i for i, e in enumerate(eps) if e[0] == want), 0)
            else:
                s.next_ep = 0
                db.execute(delete(ChannelSlot).where(ChannelSlot.show_id == show_id, ChannelSlot.starts > now_s()))
            s.source, s.episodes, s.loaded_at = n, json.dumps(eps, ensure_ascii=False), now_s()
            s.poster = s.poster or poster
            if s.status == "missing":
                s.status, s.checked_at = "new", 0
        await asyncio.to_thread(_change, ch.id, save)
        return "ok"
    if later:
        return "later"

    def missing(db: Session, c: Channel) -> None:
        s = db.get(ChannelShow, show_id)
        if s is not None and first == 0:
            s.sources, s.loaded_at, s.status, s.checked_at = json.dumps(sources), now_s(), "missing", now_s()
    await asyncio.to_thread(_change, ch.id, missing)
    return "missing"


def _show(show_id: int) -> ChannelShow | None:
    with SessionLocal() as db:
        return db.get(ChannelShow, show_id)


def _data_of(show: ChannelShow, eps: list[list], ep: int) -> dict:
    tmp = ChannelSlot()
    _fill(tmp, show, eps, ep % len(eps))
    return json.loads(tmp.data)


async def check_show(ch: Channel, show_id: int) -> str:
    """Whether a show has anything ready to play: "ok", "none" or "later".
    Asks for its next episode, then two more, on each id it goes by."""
    while True:
        show = await asyncio.to_thread(_show, show_id)
        if show is None or show.removed:
            return "none"
        eps = _eps(show)
        if not eps:
            return "later"
        status = "none"
        for ep in dict.fromkeys((show.next_ep + d) % len(eps) for d in (0, 1, 4)):
            streams, answered = await look_up(ch, _data_of(show, eps, ep), show.anime)
            if streams:
                status = "ok"
                break
            if not answered:
                return "later"
        sources = json.loads(show.sources or "[]")
        if status == "none" and show.source + 1 < len(sources):
            moved = await _use_source(ch, show_id, sources, show.source + 1, keep=False)
            if moved == "ok":
                await asyncio.to_thread(_change, ch.id, lambda db, c: replan(db, c, now_s()))
                continue
            if moved == "later":
                return "later"

        def save(db: Session, c: Channel) -> None:
            s = db.get(ChannelShow, show_id)
            if s is None:
                return
            was = s.status
            s.status, s.checked_at = status, now_s()
            db.flush()
            if (status == "ok") != (was in ("ok", "new")):
                replan(db, c, now_s())
        await asyncio.to_thread(_change, ch.id, save)
        return status


async def work(channel_id: int) -> None:
    """Gets a channel's shows ready: episode lists first (the schedule needs
    them), then a look for streams, a show at a time."""
    if channel_id in _working:
        return
    _working.add(channel_id)
    try:
        ch, shows = await asyncio.to_thread(_read, channel_id)
        if ch is None:
            return
        now = now_s()
        sem = asyncio.Semaphore(4)

        async def load(s: ChannelShow) -> None:
            async with sem:
                sources = await _resolve(json.loads(s.sources or "[]"))
                if sources:
                    fresh = s.status == "none"
                    await _use_source(ch, s.id, sources, 0 if fresh else min(s.source, len(sources) - 1), keep=not fresh)

        todo = [s for s in shows if _needs_load(s, now)]
        await asyncio.gather(*(load(s) for s in todo), return_exceptions=True)
        await asyncio.to_thread(_change, channel_id, lambda db, c: replan(db, c, now_s()) if todo else plan(db, c, now_s()))

        while True:
            ch, shows = await asyncio.to_thread(_read, channel_id)
            if ch is None:
                return
            waiting = [s for s in shows if s.loaded_at and s.status in ("new", "ok", "none") and _needs_check(s, now)
                       and s.id not in _put_off]
            if not waiting:
                break
            # The ones that are on soonest first.
            soon = await asyncio.to_thread(_soonest, channel_id)
            show = min(waiting, key=lambda s: soon.get(s.id, 10 ** 12))
            if await check_show(ch, show.id) == "later":
                _put_off[show.id] = time.monotonic()
            await asyncio.sleep(PAUSE)
    except Exception as e:  # noqa: BLE001
        server_log.note(f"Channel #{channel_id} couldn't be set up: {type(e).__name__}")
    finally:
        _working.discard(channel_id)
    if channel_id in _again:
        _again.discard(channel_id)
        await work(channel_id)


_put_off: dict[int, float] = {}  # shows whose addons didn't answer, until the next round


def _soonest(channel_id: int) -> dict[int, int]:
    with SessionLocal() as db:
        return {i: t for i, t in db.execute(
            select(ChannelSlot.show_id, func.min(ChannelSlot.starts))
            .where(ChannelSlot.channel_id == channel_id, ChannelSlot.ends > now_s()).group_by(ChannelSlot.show_id))}


def pending() -> list[int]:
    """Channels with shows to load or check: new ones, and once a week those
    someone still watches."""
    now = now_s()
    out = []
    with SessionLocal() as db:
        for ch in db.scalars(select(Channel)):
            rows = db.execute(select(ChannelShow.loaded_at, ChannelShow.checked_at, ChannelShow.status)
                              .where(ChannelShow.channel_id == ch.id, ChannelShow.removed.is_(False))).all()
            shows = [ChannelShow(loaded_at=a, checked_at=b, status=c) for a, b, c in rows]
            if any(s.loaded_at == 0 or s.checked_at == 0 for s in shows):
                out.append(ch.id)
            elif any(_needs_load(s, now) or _needs_check(s, now) for s in shows):
                last = db.scalar(select(func.max(ChannelSlot.ends)).where(ChannelSlot.channel_id == ch.id)) or 0
                if last > now - 2 * DAY:
                    out.append(ch.id)
    return out


async def loop() -> None:
    """Every 10 minutes: anything left to get ready (after a restart, or when
    an addon was down)."""
    await asyncio.sleep(90)
    while True:
        try:
            _put_off.clear()
            for channel_id in await asyncio.to_thread(pending):
                await work(channel_id)
        except Exception:  # noqa: BLE001
            pass
        await asyncio.sleep(600)


# ---------------------------------------------------------------- watching

async def tune(channel_id: int, *, height: int, truehd: bool, after_id: int | None = None,
               failed_id: int | None = None) -> dict | None:
    """What to play: the programme that's on (or the one after [after_id]),
    with its streams. A programme with nothing to play is replaced."""
    _screen[channel_id] = (height, truehd)
    deadline = time.monotonic() + 60

    def find(db: Session, ch: Channel) -> int | None:
        now = now_s()
        plan(db, ch, now)
        slot = None
        if after_id is not None:
            was = db.get(ChannelSlot, after_id)
            if was is not None and was.channel_id == ch.id and was.ends > now - 90:
                slot = after(db, was)
        slot = slot or on_at(db, ch.id, now)
        return slot.id if slot else None

    slot_id = await asyncio.to_thread(_change, channel_id, find)
    if slot_id is None:
        return None
    if failed_id == slot_id:
        # It wouldn't play on the device: put something else on.
        def drop(db: Session, ch: Channel) -> None:
            slot = db.get(ChannelSlot, slot_id)
            if slot is not None:
                forget(ch, json.loads(slot.data)["video_id"])
                swap(db, ch, slot)
        await asyncio.to_thread(_change, channel_id, drop)
    out = await _playable(channel_id, slot_id, deadline)
    if out is not None and out["streams"]:
        # Have the one after it ready (and replaced if it can't play).
        t = asyncio.create_task(_ready_after(channel_id, slot_id))
        _tasks.add(t)
        t.add_done_callback(_tasks.discard)
    return out


async def _ready_after(channel_id: int, slot_id: int) -> None:
    def following() -> int | None:
        with SessionLocal() as db:
            slot = db.get(ChannelSlot, slot_id)
            nxt = after(db, slot) if slot else None
            return nxt.id if nxt else None
    try:
        nxt = await asyncio.to_thread(following)
        if nxt is not None:
            await _playable(channel_id, nxt, time.monotonic() + 90)
    except Exception:  # noqa: BLE001 - it's looked up again when its turn comes
        pass


async def _playable(channel_id: int, slot_id: int, deadline: float) -> dict | None:
    """The slot with streams for it, trying another episode, then other
    shows, until something plays or time runs out."""
    tried_next = False
    while True:
        def read() -> tuple[Channel | None, ChannelSlot | None, ChannelShow | None]:
            with SessionLocal() as db:
                slot = db.get(ChannelSlot, slot_id)
                return db.get(Channel, channel_id), slot, db.get(ChannelShow, slot.show_id) if slot else None

        ch, slot, show = await asyncio.to_thread(read)
        if ch is None or slot is None:
            return None
        data = json.loads(slot.data)
        streams, answered = await look_up(ch, data, show.anime if show else False)
        problem = None
        if not streams and not answered:
            problem = "Your addons didn't answer"
        elif not streams and time.monotonic() > deadline:
            problem = "Nothing ready to play was found"
        if streams or problem:
            if streams and show is not None and show.status == "new":
                def fine(db: Session, c: Channel, show_id: int = show.id) -> None:
                    s = db.get(ChannelShow, show_id)
                    if s is not None:
                        s.status, s.checked_at = "ok", now_s()
                await asyncio.to_thread(_change, channel_id, fine)

            def answer() -> dict | None:
                with SessionLocal() as db:
                    now_slot = db.get(ChannelSlot, slot_id)
                    if now_slot is None:
                        return None
                    nxt = after(db, now_slot)
                    return {"slot": slot_out(now_slot), "next": slot_out(nxt) if nxt else None}
            out = await asyncio.to_thread(answer)
            return None if out is None else {**out, "now": time.time(), "streams": streams, "problem": problem}

        def other(db: Session, c: Channel, had: int = slot.show_id, ep: int = slot.ep, again: bool = not tried_next) -> bool:
            s = db.get(ChannelSlot, slot_id)
            if s is None:
                return False
            if s.show_id != had or s.ep != ep:
                return True  # changed meanwhile
            if again:
                return swap(db, c, s, ep + 1)
            return swap(db, c, s)
        if not await asyncio.to_thread(_change, channel_id, other):
            deadline = 0  # nothing else to try: say so
            continue
        tried_next = not tried_next


def slot_out(s: ChannelSlot) -> dict:
    return {"id": s.id, "starts": s.starts, "ends": s.ends, **json.loads(s.data)}


# ---------------------------------------------------------------- channels

def add_shows(db: Session, ch: Channel, shows: list[dict]) -> int:
    known = {k for k, in db.execute(select(ChannelShow.key).where(ChannelShow.channel_id == ch.id))}
    pos = db.scalar(select(func.max(ChannelShow.pos)).where(ChannelShow.channel_id == ch.id))
    pos = -1 if pos is None else pos
    added = 0
    for s in shows:
        if s["key"] in known or len(known) >= MAX_SHOWS:
            continue
        known.add(s["key"])
        pos += 1
        added += 1
        db.add(ChannelShow(channel_id=ch.id, key=s["key"], name=s["name"][:512], poster=s["poster"], movie=s["movie"],
                           anime=s["anime"], sources=json.dumps(s["sources"]), pos=pos))
    db.flush()
    return added


def follow_list(db: Session, ch: Channel) -> bool:
    """A channel made from one of your lists has what's on the list."""
    if ch.list_id is None:
        return False
    lst = db.get(CustomList, ch.list_id)
    if lst is None or lst.user_id != ch.user_id:
        ch.list_id = None  # the list was deleted: the channel stays as it is
        return False
    items = [lists.item_out(r) for r in lists.rows_of(db, lst.id)]
    want = {s["key"]: s for s in shows_from_items(items)}
    gone = [s for s in db.scalars(select(ChannelShow).where(ChannelShow.channel_id == ch.id)) if s.key not in want]
    for s in gone:
        db.delete(s)
    db.flush()
    added = add_shows(db, ch, list(want.values()))
    if gone:
        replan(db, ch, now_s())
    return bool(added)


def summary(db: Session, ch: Channel, now: int) -> dict:
    """For the guide: what's on now and the rest of the day."""
    plan(db, ch, now)
    slots = list(db.scalars(select(ChannelSlot).where(ChannelSlot.channel_id == ch.id, ChannelSlot.ends > now)
                            .order_by(ChannelSlot.starts, ChannelSlot.id)))
    rows = db.execute(select(ChannelShow.status, ChannelShow.loaded_at, ChannelShow.checked_at)
                      .where(ChannelShow.channel_id == ch.id, ChannelShow.removed.is_(False))).all()
    return {
        "id": ch.id, "name": ch.name, "preset": ch.preset, "query": ch.query, "list_id": ch.list_id,
        "my_audio": ch.my_audio, "shows": sum(1 for s, _, _ in rows if s in ("new", "ok")), "of": len(rows),
        "loading": sum(1 for _, l, _ in rows if not l), "checking": sum(1 for _, _, c in rows if not c),
        "slots": [slot_out(s) for s in slots],
    }


def details(db: Session, ch: Channel, now: int) -> dict:
    out = summary(db, ch, now)
    out["lineup"] = [
        {"id": s.id, "name": s.name, "poster": s.poster, "removed": s.removed,
         "status": s.status if s.checked_at or s.status != "new" else ("checking" if s.loaded_at else "loading"),
         "episodes": len(_eps(s))}
        for s in db.scalars(select(ChannelShow).where(ChannelShow.channel_id == ch.id)
                            .order_by(ChannelShow.pos, ChannelShow.id))]
    return out


async def from_category(user_id: int, query: str) -> tuple[list[dict], str | None]:
    """(shows for a typed category, why some are missing)."""
    key = await hooks.tmdb_key(user_id) or ""
    found = await categories.find(key, query)
    if key and found.get("unknown") and not found.get("problem"):
        # "90s Zzz" isn't a channel with everything from the 90s.
        words = " ".join(found["missed"])
        return [], f'No network or category is called "{words}". Try a TV network like "Nickelodeon", or a theme like "heist shows"'
    items = []
    groups = [found.get(k) or [] for k in categories.KINDS]
    # Movies, shows and anime take turns, so the evening has some of each.
    for i in range(max(map(len, groups), default=0)):
        items += [g[i] for g in groups if i < len(g)]
    return shows_from_items(items[:MAX_SHOWS]), found.get("problem")
