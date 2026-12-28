import asyncio
import base64
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import secrets
import time
from contextlib import asynccontextmanager
from datetime import datetime, timedelta, timezone
from typing import Annotated, Literal

from fastapi import Depends, FastAPI, Header, HTTPException, Query, Request, Response, Security
from fastapi.middleware.gzip import GZipMiddleware
from fastapi.responses import HTMLResponse, RedirectResponse, StreamingResponse
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from pydantic import BaseModel, Field, StringConstraints
from sqlalchemy import delete, func, inspect, select, text
from sqlalchemy.orm import Session

from . import brain, browse, categories, channels, channels_api, debrid, filler, franchise, lists, party, ratings, seasons, server_log
from .db import Base, SessionLocal, engine, get_db
from .models import (OWNER_ID, Channel, ChannelShow, ChannelSlot, CustomList, CustomListItem, HistoryItem, LibraryItem, ProblemReport, Progress, SkipSegment, SyncedSettings,
                     User, utcnow)

API_TOKEN = os.environ.get("API_TOKEN", "")
# Fraction of the runtime after which a play counts as finished (credits etc.)
WATCHED_THRESHOLD = float(os.environ.get("WATCHED_THRESHOLD", "0.90"))
# Below this many seconds, a play isn't worth showing in Continue Watching
MIN_RESUME_SECONDS = float(os.environ.get("MIN_RESUME_SECONDS", "60"))

if len(API_TOKEN) < 16 or API_TOKEN.startswith("change"):
    raise RuntimeError("Set API_TOKEN to a long random value (e.g. `openssl rand -hex 32`).")


# ---------- startup: create tables, owner, and move pre-profiles data ----------

# Tables from before profiles existed, and the columns copied into the new ones.
_LEGACY = {
    "progress": ("user_progress", "video_id, meta_id, type, season, episode, position, duration, title, poster, updated_at"),
    "library": ("user_library", "meta_id, type, title, poster, added_at"),
    "history": ("user_history", "video_id, meta_id, type, season, episode, title, poster, watched_at"),
    "settings": ("user_settings", "name, data, updated_at"),
}


# Columns added to existing tables in later versions: (table, column, SQL type and default).
_NEW_COLUMNS = [
    ("users", "pin_hash", "VARCHAR(160)"),
    ("users", "kids", "BOOLEAN NOT NULL DEFAULT FALSE"),
    ("users", "kids_level", "VARCHAR(16) NOT NULL DEFAULT 'young'"),
    ("users", "invite_hash", "VARCHAR(64)"),
    ("users", "friend", "BOOLEAN NOT NULL DEFAULT FALSE"),
    ("users", "uncached", "BOOLEAN NOT NULL DEFAULT FALSE"),
    ("users", "key_version", "INTEGER NOT NULL DEFAULT 0"),
    ("users", "invite_expires", "TIMESTAMP WITH TIME ZONE"),
    ("user_history", "duration", "FLOAT"),
    ("user_library", "status", "VARCHAR(16) NOT NULL DEFAULT 'watching'"),
    ("user_library", "completed_at", "TIMESTAMP WITH TIME ZONE"),
    ("user_library", "returned_at", "TIMESTAMP WITH TIME ZONE"),
    ("user_library", "note", "VARCHAR(256)"),
    ("skips", "episode", "INTEGER"),
    ("ratings", "anilist", "INTEGER"),
    ("ratings", "source", "VARCHAR(16)"),
]


def _add_missing_columns() -> None:
    insp = inspect(engine)
    tables = set(insp.get_table_names())
    with engine.begin() as conn:
        for table, col, ddl in _NEW_COLUMNS:
            if table in tables and col not in {c["name"] for c in insp.get_columns(table)}:
                conn.execute(text(f"ALTER TABLE {table} ADD COLUMN {col} {ddl}"))


def setup_database() -> None:
    Base.metadata.create_all(engine)
    _add_missing_columns()
    with SessionLocal() as db:
        if db.get(User, OWNER_ID) is None:
            db.add(User(id=OWNER_ID, name="Owner", is_admin=True))
            db.commit()
            if engine.dialect.name == "postgresql":
                db.execute(text("SELECT setval(pg_get_serial_sequence('users', 'id'), (SELECT MAX(id) FROM users))"))
                db.commit()
    # Everything recorded before profiles belongs to the owner. Old tables are
    # renamed afterwards (kept as a backup) so this only ever runs once.
    tables = set(inspect(engine).get_table_names())
    with engine.begin() as conn:
        for old, (new, cols) in _LEGACY.items():
            if old not in tables:
                continue
            conn.execute(text(f"INSERT INTO {new} (user_id, {cols}) SELECT {OWNER_ID}, {cols} FROM {old}"))
            conn.execute(text(f"ALTER TABLE {old} RENAME TO legacy_{old}"))
    _fix_show_id_seasons()


def _all_addon_lists() -> list[list[str]]:
    with SessionLocal() as db:
        rows = db.scalars(select(SyncedSettings).where(SyncedSettings.name == "app")).all()
        out = []
        for r in rows:
            try:
                lst = brain.profile_setup(with_shared(db, r.user_id, json.loads(r.data)), None, 1080)[0]
            except Exception:  # noqa: BLE001
                continue
            if lst not in out:
                out.append(lst)
        return out


def _all_user_ids() -> list[int]:
    with SessionLocal() as db:
        return list(db.scalars(select(User.id)))


async def _seasons_loop() -> None:
    """Every 6 hours: new seasons for completed shows, for every profile."""
    await asyncio.sleep(120)
    while True:
        try:
            for uid in await asyncio.to_thread(_all_user_ids):
                try:
                    await recheck_library(uid)
                except Exception:  # noqa: BLE001
                    pass
        except Exception:  # noqa: BLE001
            pass
        await asyncio.sleep(6 * 3600)


async def _lists_loop() -> None:
    """Every hour: new matches for lists that fill themselves (each list is
    checked once a day)."""
    await asyncio.sleep(180)
    while True:
        try:
            for list_id, uid in await asyncio.to_thread(lists.due):
                try:
                    await lists.check(await _tmdb_key_of(uid), list_id)
                except Exception as e:  # noqa: BLE001
                    server_log.note(f"List #{list_id} couldn't be checked: {type(e).__name__}")
                await asyncio.sleep(5)  # easy on AniList's and TMDB's limits
        except Exception:  # noqa: BLE001
            pass
        await asyncio.sleep(3600)


async def _warm_loop() -> None:
    """Keep every profile's home rows fresh so Home opens instantly."""
    await asyncio.sleep(5)
    while True:
        try:
            await brain.warm(await asyncio.to_thread(_all_addon_lists))
        except Exception:  # noqa: BLE001
            pass
        await asyncio.sleep(15 * 60)


@asynccontextmanager
async def lifespan(_: FastAPI):
    setup_database()
    background = os.environ.get("BRAIN_WARM", "1") != "0"
    tasks = [asyncio.create_task(loop()) for loop in (_warm_loop, _seasons_loop, _lists_loop, channels.loop)] if background else []
    yield
    for t in tasks:
        t.cancel()


server_log.install()
app = FastAPI(title="Media Tracker", version="2.1.0", lifespan=lifespan)


# App downloads (zip / apk) go out as they are.
_UNCOMPRESSED = ("/updates/download", "/app.apk", "/apk", "/StreamPlayer-", "/windows", "/app.zip")


class _Compress:
    """Compressed answers (catalogs, lists, settings are mostly text and
    shrink 5-10x): a big help over slow links such as Tailscale Funnel.
    App downloads are sent as they are."""

    def __init__(self, app_):
        self.app = app_
        self.gzip = GZipMiddleware(app_, minimum_size=1024, compresslevel=5)

    async def __call__(self, scope, receive, send):
        path = scope.get("path", "") if scope["type"] == "http" else ""
        if path and not any(path.startswith(p) for p in _UNCOMPRESSED):
            await self.gzip(scope, receive, send)
        else:
            await self.app(scope, receive, send)


app.add_middleware(_Compress)


@app.middleware("http")
async def _log_problems(request: Request, call_next):
    """Note failed and slow requests in the server's recent log (for problem
    reports). Never logs headers or keys, only the path."""
    started = time.monotonic()
    try:
        response = await call_next(request)
    except Exception:
        server_log.logging.getLogger("app").exception("Error in %s %s", request.method, request.url.path)
        raise
    took = time.monotonic() - started
    if response.status_code >= 500 or took > 8:
        server_log.note(f"{request.method} {request.url.path} -> {response.status_code} in {took:.1f}s")
    return response
bearer = HTTPBearer(auto_error=False)


def hash_token(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


def _hash_pin(pin: str, salt: str | None = None) -> str:
    salt = salt or secrets.token_hex(8)
    digest = hashlib.pbkdf2_hmac("sha256", pin.encode(), salt.encode(), 100_000).hex()
    return f"{salt}${digest}"


def _pin_ok(user: User, pin: str) -> bool:
    if not user.pin_hash or "$" not in user.pin_hash:
        return False
    salt = user.pin_hash.split("$", 1)[0]
    return secrets.compare_digest(_hash_pin(pin, salt), user.pin_hash)


def profile_key(user: User) -> str:
    """What a device sends (X-Profile-Key) after unlocking a PIN profile.
    Changes when the PIN changes, so old devices have to unlock again."""
    return hmac.new(API_TOKEN.encode(), f"{user.id}:{user.pin_hash}".encode(), hashlib.sha256).hexdigest()[:40]


_wrong_pins: dict[int, list[float]] = {}


FRIEND_PREFIX = "spf_"


def _sha(text_: str) -> str:
    return hashlib.sha256(text_.encode()).hexdigest()


def _login(creds: HTTPAuthorizationCredentials | None, db: Session) -> int | None:
    """Checks the login. None: the server's own key (any profile). A profile
    id: a friend key, which only ever opens that one profile."""
    token = creds.credentials if creds else ""
    if token and secrets.compare_digest(token, API_TOKEN):
        return None
    if token.startswith(FRIEND_PREFIX) and len(token) < 200:
        uid = db.scalars(select(User.id).where(User.token_hash == _sha(token))).first()
        if uid is not None and uid != OWNER_ID:
            return uid
    raise HTTPException(status_code=401, detail="Invalid or missing token")


def current_user(
    creds: HTTPAuthorizationCredentials | None = Security(bearer),
    x_profile: Annotated[int | None, Header()] = None,
    x_profile_key: Annotated[str | None, Header()] = None,
    db: Session = Depends(get_db),
) -> User:
    """Which profile is calling. The server's key can use any profile (the
    X-Profile header picks it; the main profile if left out). A friend key
    always gets its own profile."""
    friend = _login(creds, db)
    user = db.get(User, friend if friend is not None else (x_profile or OWNER_ID))
    if user is None:
        raise HTTPException(status_code=404, detail="That profile was removed")
    if user.pin_hash and not (x_profile_key and secrets.compare_digest(x_profile_key, profile_key(user))):
        raise HTTPException(status_code=423, detail="This profile is locked with a PIN")
    user.is_friend = friend is not None  # not stored: who logged in, for this request
    now = utcnow()
    last = user.last_seen
    if last is not None and last.tzinfo is None:
        last = last.replace(tzinfo=now.tzinfo)
    if last is None or now - last > timedelta(minutes=5):
        user.last_seen = now
    # End the transaction now so the database connection goes back to the
    # pool; otherwise slow requests (addons, downloads) hold it the whole time.
    db.commit()
    return user


def login_only(
    creds: HTTPAuthorizationCredentials | None = Security(bearer),
    db: Session = Depends(get_db),
) -> int | None:
    """Just the login, no profile (for picking a profile / unlocking).
    Returns the friend's profile id for a friend key, else None."""
    friend = _login(creds, db)
    db.commit()
    return friend


def owner_login(friend: Annotated[int | None, Depends(login_only)]) -> None:
    """Server-wide things (updating the server, problem reports, other
    profiles) need the server's own key, not a friend key."""
    if friend is not None:
        raise HTTPException(status_code=403, detail="Only the server's owner can do that")


LoginOnly = Annotated[int | None, Depends(login_only)]
OwnerLogin = Annotated[None, Depends(owner_login)]


def _friend(user: User) -> bool:
    """A friend's profile, or anyone signed in with a friend's invite."""
    return bool(getattr(user, "is_friend", False) or user.friend)


def _cached_only(user: User) -> bool:
    """Only streams that play instantly: friends' profiles, unless the owner
    turned on "Can see uncached streams" for that profile."""
    return _friend(user) and not (user.friend and user.uncached)


def not_friend(user: User) -> None:
    if getattr(user, "is_friend", False):
        raise HTTPException(status_code=403, detail="Only the server's owner can do that")


CurrentUser = Annotated[User, Depends(current_user)]
# "movie", "series", or whatever type an addon uses (e.g. "anime")
MediaType = Annotated[str, StringConstraints(min_length=1, max_length=16, pattern=r"^[a-z0-9_-]+$")]


# ---------- helpers ----------

def parse_video_id(video_id: str, type_: str) -> tuple[str, int | None, int | None]:
    """Split a Stremio video id into (meta_id, season, episode).

    "tt1234567"       -> ("tt1234567", None, None)
    "tt1234567:1:2"   -> ("tt1234567", 1, 2)
    Other id schemes can send meta_id/season/episode explicitly instead.
    """
    parts = video_id.split(":")
    if type_ != "movie" and len(parts) >= 3 and parts[-1].isdigit() and parts[-2].isdigit():
        # "kitsu:47481:1" is show 47481, episode 1: no season in it.
        if len(parts) == 3 and not parts[0].startswith("tt"):
            return ":".join(parts[:2]), None, int(parts[2])
        return ":".join(parts[:-2]), int(parts[-2]), int(parts[-1])
    return video_id, None, None


def _season_is_show_id(video_id: str, season: int | None) -> bool:
    """A "kitsu:47481:1" episode saved as season 47481 by older servers."""
    parts = video_id.split(":")
    return (season is not None and len(parts) == 3 and not parts[0].startswith("tt")
            and parts[1] == str(season))


def _fix_show_id_seasons() -> None:
    """Older servers read "kitsu:47481:1" as season 47481; clear those seasons."""
    with SessionLocal() as db:
        for model in (Progress, HistoryItem):
            rows = db.scalars(select(model).where(model.season.is_not(None), ~model.video_id.startswith("tt"))).all()
            for r in rows:
                if _season_is_show_id(r.video_id, r.season):
                    r.season = None
        db.commit()


class VideoRef(BaseModel):
    video_id: str = Field(..., max_length=128, examples=["tt0903747:1:2"])
    type: MediaType
    meta_id: str | None = Field(None, max_length=64, description="Overrides parsing of video_id")
    season: int | None = None
    episode: int | None = None
    title: str | None = Field(None, max_length=512)
    poster: str | None = Field(None, max_length=1024)

    def resolved(self) -> tuple[str, int | None, int | None]:
        meta_id, season, episode = parse_video_id(self.video_id, self.type)
        return (
            self.meta_id or meta_id,
            self.season if self.season is not None else season,
            self.episode if self.episode is not None else episode,
        )


class ProgressIn(VideoRef):
    position: float = Field(..., ge=0, description="Seconds into the video")
    duration: float = Field(..., gt=0, description="Total length in seconds")


class LibraryIn(BaseModel):
    type: MediaType
    title: str | None = Field(None, max_length=512)
    poster: str | None = Field(None, max_length=1024)


def progress_out(p: Progress) -> dict:
    return {
        "video_id": p.video_id,
        "meta_id": p.meta_id,
        "type": p.type,
        "season": p.season,
        "episode": p.episode,
        "position": p.position,
        "duration": p.duration,
        "percent": round(min(p.position / p.duration, 1.0) * 100, 1),
        "title": p.title,
        "poster": p.poster,
        "updated_at": p.updated_at,
    }


def history_out(h: HistoryItem) -> dict:
    return {
        "id": h.id,
        "video_id": h.video_id,
        "meta_id": h.meta_id,
        "type": h.type,
        "season": h.season,
        "episode": h.episode,
        "title": h.title,
        "poster": h.poster,
        "watched_at": h.watched_at,
    }


def record_watched(db: Session, uid: int, ref: VideoRef, duration: float | None = None) -> HistoryItem:
    meta_id, season, episode = ref.resolved()
    if duration is None:
        prog = find_progress(db, uid, ref.video_id)
        duration = prog.duration if prog and prog.duration and prog.duration > 0 else None
    item = HistoryItem(
        user_id=uid, video_id=ref.video_id, meta_id=meta_id, type=ref.type,
        season=season, episode=episode, title=ref.title, poster=ref.poster,
        duration=duration,
    )
    db.add(item)
    db.execute(delete(Progress).where(Progress.user_id == uid, Progress.video_id == ref.video_id))
    db.flush()
    return item


def find_progress(db: Session, uid: int, video_id: str) -> Progress | None:
    return db.scalars(
        select(Progress).where(Progress.user_id == uid, Progress.video_id == video_id)
    ).first()


# ---------- routes ----------

@app.get("/health")
def health():
    features = ["party-lobby", "profiles", "brain", "addon-proxy", "remote", "alerts", "backups", "wake", "party", "stats", "pins", "search", "completed", "ratings", "update-now", "browse", "server-search", "filler", "debrid", "reports", "because", "airing", "settings-merge", "invites", "public-url", "debrid-progress", "friend-uncached", "ready-next", "lists", "watch-order", "channels"]
    if SHARE_ADDONS:
        features += ["shared-addons", "shared-keys"]
    if GITHUB_TOKEN:
        features.append("updates")
    return {"ok": True, "features": features}


@app.put("/progress")
def save_progress(body: ProgressIn, user: CurrentUser, db: Session = Depends(get_db)):
    """Call every ~15s while playing and on pause/stop.

    Past WATCHED_THRESHOLD the play is moved to history automatically.
    """
    if body.position / body.duration >= WATCHED_THRESHOLD:
        item = record_watched(db, user.id, body, body.duration)
        db.commit()
        return {"status": "watched", "history": history_out(item)}

    meta_id, season, episode = body.resolved()
    p = find_progress(db, user.id, body.video_id) or Progress(user_id=user.id, video_id=body.video_id)
    p.meta_id, p.type, p.season, p.episode = meta_id, body.type, season, episode
    p.position, p.duration, p.updated_at = body.position, body.duration, utcnow()
    p.title = body.title or p.title
    p.poster = body.poster or p.poster
    db.add(p)
    db.commit()
    return {"status": "saved", "progress": progress_out(p)}


@app.get("/progress")
def list_progress(meta_id: str, user: CurrentUser, db: Session = Depends(get_db)):
    """Every in-progress video for one title (for episode progress bars)."""
    rows = db.scalars(select(Progress).where(Progress.user_id == user.id, Progress.meta_id == meta_id)).all()
    return [progress_out(p) for p in rows]


@app.get("/progress/{video_id}")
def get_progress(video_id: str, user: CurrentUser, db: Session = Depends(get_db)):
    """Resume position for one video (404 if none)."""
    p = find_progress(db, user.id, video_id)
    if not p:
        raise HTTPException(404, "No progress for this video")
    return progress_out(p)


@app.delete("/progress/{video_id}")
def clear_progress(video_id: str, user: CurrentUser, db: Session = Depends(get_db)):
    """Remove an item from Continue Watching without marking it watched."""
    db.execute(delete(Progress).where(Progress.user_id == user.id, Progress.video_id == video_id))
    db.commit()
    return {"status": "deleted"}


@app.get("/continue-watching")
def continue_watching(user: CurrentUser, limit: int = Query(20, ge=1, le=100), db: Session = Depends(get_db)):
    """In-progress items, newest first, one entry per movie/series."""
    rows = db.scalars(
        select(Progress)
        .where(Progress.user_id == user.id, Progress.position >= MIN_RESUME_SECONDS)
        .order_by(Progress.updated_at.desc())
    ).all()
    seen, out = set(), []
    for p in rows:
        if p.meta_id in seen:
            continue
        seen.add(p.meta_id)
        out.append(progress_out(p))
        if len(out) >= limit:
            break
    return out


@app.post("/history")
def mark_watched(body: VideoRef, user: CurrentUser, db: Session = Depends(get_db)):
    """Manually mark a movie or episode as watched."""
    item = record_watched(db, user.id, body)
    db.commit()
    return history_out(item)


@app.get("/history")
def get_history(
    user: CurrentUser,
    meta_id: str | None = None,
    limit: int = Query(50, ge=1, le=500),
    latest: bool = False,
    db: Session = Depends(get_db),
):
    """What was watched, newest first. latest: only the newest entry of each
    title, for all of them (badges and "last watched" in the library)."""
    q = select(HistoryItem).where(HistoryItem.user_id == user.id).order_by(HistoryItem.watched_at.desc())
    if latest:
        newest = select(func.max(HistoryItem.id)).where(HistoryItem.user_id == user.id).group_by(HistoryItem.meta_id)
        q = q.where(HistoryItem.id.in_(newest)).limit(10000)
    else:
        q = q.limit(limit)
    if meta_id:
        q = q.where(HistoryItem.meta_id == meta_id)
    return [history_out(h) for h in db.scalars(q)]


@app.delete("/history/{history_id}")
def delete_history(history_id: int, user: CurrentUser, db: Session = Depends(get_db)):
    db.execute(delete(HistoryItem).where(HistoryItem.user_id == user.id, HistoryItem.id == history_id))
    db.commit()
    return {"status": "deleted"}


@app.delete("/watched/{video_id}")
def mark_unwatched(video_id: str, user: CurrentUser, db: Session = Depends(get_db)):
    """Remove every history entry for a video (the 'mark unwatched' button)."""
    db.execute(delete(HistoryItem).where(HistoryItem.user_id == user.id, HistoryItem.video_id == video_id))
    db.commit()
    return {"status": "deleted"}


@app.get("/watched/{meta_id}")
def watched_videos(meta_id: str, user: CurrentUser, db: Session = Depends(get_db)):
    """Video ids watched for a title — use for episode checkmarks."""
    ids = db.scalars(
        select(HistoryItem.video_id)
        .where(HistoryItem.user_id == user.id, HistoryItem.meta_id == meta_id)
        .distinct()
    ).all()
    return {"meta_id": meta_id, "watched": sorted(ids)}


@app.get("/next-up")
def next_up(user: CurrentUser, limit: int = Query(20, ge=1, le=100), db: Session = Depends(get_db)):
    """Series you're working through, newest activity first.

    Returns the furthest episode finished for each series. The app looks up
    the episode after it in the series' meta (from AIOMetadata), since only
    the metadata addon knows season lengths and special-episode numbering.
    """
    last_activity = (
        select(HistoryItem.meta_id, func.max(HistoryItem.watched_at).label("last_at"))
        .where(HistoryItem.user_id == user.id, HistoryItem.type != "movie")
        .group_by(HistoryItem.meta_id)
        .order_by(func.max(HistoryItem.watched_at).desc())
        .limit(limit)
    ).subquery()

    out = []
    rows = db.execute(
        select(last_activity.c.meta_id, last_activity.c.last_at).order_by(last_activity.c.last_at.desc())
    )
    for meta_id, last_at in rows:
        furthest = db.scalars(
            select(HistoryItem)
            # "kitsu:47481:3" has no season in it (casting saves it that way):
            # each season is its own title there, so it counts as season 1.
            .where(HistoryItem.user_id == user.id, HistoryItem.meta_id == meta_id,
                   HistoryItem.episode.is_not(None))
            .order_by(func.coalesce(HistoryItem.season, 1).desc(), HistoryItem.episode.desc())
            .limit(1)
        ).first()
        if not furthest:
            continue
        out.append({
            "meta_id": meta_id,
            "type": furthest.type,
            "title": furthest.title,
            "poster": furthest.poster,
            "last_season": furthest.season if furthest.season is not None else 1,
            "last_episode": furthest.episode,
            "last_watched_at": last_at,
        })
    return out


class SkipIn(BaseModel):
    kind: Literal["intro", "outro"]
    season: int | None = None
    episode: int | None = None
    start: float = Field(..., ge=0)
    end: float | None = Field(None, ge=0)


def skip_out(s: SkipSegment) -> dict:
    return {
        "id": s.id,
        "meta_id": s.meta_id,
        "season": s.season,
        "episode": s.episode,
        "scope": "episode" if s.episode is not None else ("season" if s.season is not None else "show"),
        "kind": s.kind,
        "start": s.start,
        "end": s.end,
    }


async def _tmdb_key_of(user_id: int) -> str:
    key = _setting_str(await asyncio.to_thread(_profile_settings, user_id), "tmdbKey")
    if not key and user_id != OWNER_ID:
        key = _setting_str(await asyncio.to_thread(_profile_settings, OWNER_ID), "tmdbKey")
    return key


async def _tmdb_key(user) -> str:
    return await _tmdb_key_of(user.id)


class ReportIn(BaseModel):
    device: str = Field("", max_length=200)
    app_version: str = Field("", max_length=60)
    note: str = Field("", max_length=4000)
    log: str = Field("", max_length=400_000)


def _report_files(report_id: int) -> list[Path]:
    folder = Path(os.environ.get("REPORTS_DIR", "/reports"))
    return list(folder.glob(f"report-{report_id}-*.txt")) if folder.is_dir() else []


def _remove_report_files(report_id: int) -> None:
    for f in _report_files(report_id):
        try:
            f.unlink()
        except OSError as e:
            server_log.note(f"Couldn't delete {f.name}: {e}")


def _save_report_file(r: ProblemReport) -> None:
    """Also keep the report as a text file in the server's reports folder. The
    database copy is the one that counts, so a problem here is only logged."""
    folder = Path(os.environ.get("REPORTS_DIR", "/reports"))
    if not folder.is_dir():
        return
    try:
        (folder / f"report-{r.id}-{r.created_at:%Y-%m-%d_%H%M%S}-utc.txt").write_text(_report_text(r), encoding="utf-8")
    except OSError as e:
        server_log.note(f"Couldn't save report #{r.id} to the reports folder: {e}")


@app.post("/reports")
def send_report(body: ReportIn, user: CurrentUser, db: Session = Depends(get_db)):
    """A problem report from the app: its log, plus the server's recent log."""
    r = ProblemReport(
        profile_id=user.id, device=body.device, app_version=body.app_version, note=body.note,
        app_log=body.log, server_log=server_log.text(),
    )
    db.add(r)
    db.commit()
    _save_report_file(r)
    # Keep the newest 30.
    old = db.scalars(select(ProblemReport.id).order_by(ProblemReport.id.desc()).offset(30)).all()
    if old:
        db.execute(delete(ProblemReport).where(ProblemReport.id.in_(old)))
        db.commit()
        for old_id in old:
            _remove_report_files(old_id)
    return {"id": r.id}


@app.get("/reports")
def list_reports(_: OwnerLogin, db: Session = Depends(get_db)):
    rows = db.scalars(select(ProblemReport).order_by(ProblemReport.id.desc())).all()
    return [
        {"id": r.id, "created_at": r.created_at.isoformat(), "device": r.device,
         "app_version": r.app_version, "note": r.note[:200]}
        for r in rows
    ]


def _report_text(r: ProblemReport) -> str:
    return (
        f"Stream Player problem report #{r.id}\n"
        f"When:   {r.created_at.isoformat()}\n"
        f"Device: {r.device}\n"
        f"App:    {r.app_version}\n"
        f"Server: {_version() or 'unknown'}\n\n"
        f"What happened:\n{r.note or '(no note)'}\n\n"
        f"===== App log =====\n{r.app_log}\n\n"
        # Reports saved before links were hidden are cleaned when read.
        f"===== Server log =====\n{server_log.hide_links(r.server_log)}\n"
    )


@app.get("/reports/{report_id}")
def get_report(report_id: int, _: OwnerLogin, db: Session = Depends(get_db)):
    r = db.get(ProblemReport, report_id)
    if r is None:
        raise HTTPException(404, "No such report")
    return Response(
        _report_text(r), media_type="text/plain; charset=utf-8",
        headers={"Content-Disposition": f'attachment; filename="stream-player-report-{r.id}.txt"'},
    )


@app.delete("/reports/{report_id}")
def delete_report(report_id: int, _: OwnerLogin, db: Session = Depends(get_db)):
    db.execute(delete(ProblemReport).where(ProblemReport.id == report_id))
    db.commit()
    _remove_report_files(report_id)
    return {"ok": True}


async def _debrid_keys(user_id: int, settings: dict | None = None) -> dict[str, str]:
    settings = settings if settings is not None else await asyncio.to_thread(_profile_settings, user_id)
    keys = {"torbox": _setting_str(settings, "torboxKey"), "realdebrid": _setting_str(settings, "realdebridKey")}
    if not any(keys.values()) and user_id != OWNER_ID:
        owner = await asyncio.to_thread(_profile_settings, OWNER_ID)
        keys = {"torbox": _setting_str(owner, "torboxKey"), "realdebrid": _setting_str(owner, "realdebridKey")}
    return keys


_SERVICE_CODE = {"TorBox": "tb", "Real-Debrid": "rd"}


async def _expired_services(user_id: int, settings: dict) -> set[str]:
    """Debrid services whose account has run out (from the keys in Settings):
    their streams are hidden. Never slows stream finding down much: the
    account check is cached and has a short time limit here."""
    keys = await _debrid_keys(user_id, settings)
    if not any(keys.values()):
        return set()
    try:
        accounts = await asyncio.wait_for(debrid.status(keys), timeout=4)
    except Exception:  # noqa: BLE001
        return set()
    return {_SERVICE_CODE[a["service"]] for a in accounts
            if a.get("ok") and a.get("expired") and a.get("service") in _SERVICE_CODE}


@app.get("/debrid")
async def debrid_status(user: CurrentUser):
    """Your debrid accounts (keys from this profile's settings, or the main
    profile's): plan, expiry date, days left, and "warn" a week before."""
    return {"accounts": await debrid.status(await _debrid_keys(user.id))}


@app.get("/debrid/progress")
async def debrid_progress(
    user: CurrentUser,
    hash: Annotated[str, Query(max_length=64)] = "",
    file: Annotated[str, Query(max_length=400)] = "",
    name: Annotated[str, Query(max_length=400)] = "",
):
    """How far TorBox is with downloading an uncached stream you picked:
    progress 0-1, speed (bytes/s), eta (s), state. Matched by info hash, then
    file name; "guessed" when it's only the newest unfinished download.
    Not for friends' profiles that only get cached streams. A friend allowed
    uncached streams gets exact matches only (no guessing at the newest
    download) and no torrent name, since this reads the main profile's
    TorBox list."""
    if _cached_only(user):
        raise HTTPException(403, "Not available on this profile")
    keys = await _debrid_keys(user.id)
    out = await debrid.torbox_progress(keys.get("torbox", ""), hash, file, name)
    if _friend(user) and out.get("found"):
        if out.get("guessed"):
            return {"found": False, "reason": "not_listed"}
        out = {k: v for k, v in out.items() if k != "name"}
    return out


class ReadyNextIn(BaseModel):
    url: str = Field(min_length=8, max_length=4096)
    headers: dict[str, str] = Field(default_factory=dict, max_length=20)


@app.post("/debrid/ready-next")
async def debrid_ready_next(body: ReadyNextIn, user: CurrentUser):
    """Get the next episode ready on TorBox while this one plays: the app
    sends the uncached stream it would play next, and the server asks its
    link once, which makes the addon start TorBox's download. Only links on
    the same site as one of this profile's addons; each link at most every
    few hours. Not for friends' profiles that only get cached streams (that
    would download on the main profile's TorBox account)."""
    if _cached_only(user):
        raise HTTPException(403, "Not available on this profile")
    settings = await asyncio.to_thread(_profile_settings, user.id)
    addons = brain.profile_setup(settings, None, 1080)[0]
    if not debrid.same_host(body.url, addons):
        raise HTTPException(403, "That link isn't from one of this profile's addons")
    out = await debrid.get_ready(body.url, body.headers)
    if not out.get("already"):
        server_log.note(f"Next episode for profile {user.id}: {out['status']}"
                        + (f" ({out['reason']})" if out.get("reason") else ""))
    return out


@app.get("/filler")
async def filler_episodes(
    _: CurrentUser,
    name: Annotated[list[str], Query(max_length=200)] = [],
    names: Annotated[str, Query(max_length=600)] = "",
):
    """Filler and mixed episodes for an anime (Anime Filler List), by title
    (name=... repeated, or names=a|b). Episode numbers count from the start
    of the whole show."""
    return await filler.lookup([*name, *[n for n in names.split("|") if n]][:4])


def _seen_and_saved(user_id: int, ids: list[str]) -> tuple[list[tuple], set[str]]:
    with SessionLocal() as db:
        rows = db.execute(
            select(HistoryItem.meta_id, HistoryItem.video_id, HistoryItem.season, HistoryItem.episode)
            .where(HistoryItem.user_id == user_id, HistoryItem.meta_id.in_(ids)).distinct()
        ).all()
        saved = db.scalars(select(LibraryItem.meta_id).where(
            LibraryItem.user_id == user_id, LibraryItem.meta_id.in_(ids))).all()
    return [tuple(r) for r in rows], set(saved)


@app.get("/watch-order/check")
async def watch_order_check(_: CurrentUser, id: str = Query(max_length=64), imdb: str | None = Query(None, max_length=20),
                            type: str = "series"):
    """Whether a title is an anime with other seasons, movies or OVAs."""
    try:
        return {"available": await franchise.available(id, imdb, type)}
    except Exception as e:  # noqa: BLE001
        raise HTTPException(502, f"Couldn't check: {franchise.why(e)}") from e


@app.get("/watch-order")
async def watch_order_page(user: CurrentUser, id: str = Query(max_length=64), imdb: str | None = Query(None, max_length=20),
                           type: str = "series"):
    """Every season, movie and OVA of an anime's series in order, with what
    this profile has watched. {"found": false} for anything else."""
    try:
        got = await franchise.order_for(id, imdb, type)
        ids = await franchise.ids_for(got[1]) if got else {}
    except Exception as e:  # noqa: BLE001
        raise HTTPException(502, f"Couldn't load the watch order: {franchise.why(e)}") from e
    if got is None:
        return {"found": False}
    every = {x for i in ids.values() for x in [*i.own, *([i.imdb] if i.imdb else [])]}
    rows, saved = await asyncio.to_thread(_seen_and_saved, user.id, sorted(every))
    settings = await asyncio.to_thread(_profile_settings, user.id)
    videos = await franchise.episode_lists(got[1], ids, brain.profile_setup(settings, None, 1080)[0])
    return {"found": True, **franchise.page(*got, ids, id, rows, saved, videos)}


@app.get("/search")
async def search(user: CurrentUser, q: str = Query("", max_length=200)):
    """Search movies and shows (TMDB, with this profile's key) and anime
    (AniList), without needing a search addon."""
    try:
        return await browse.search(await _tmdb_key(user), q)
    except PermissionError as e:
        raise HTTPException(409, str(e)) from e


def _because_seeds(user_id: int) -> tuple[list[tuple[str, str]], set[str]]:
    with SessionLocal() as db:
        rows = db.execute(
            select(HistoryItem.meta_id, HistoryItem.title)
            .where(HistoryItem.user_id == user_id).order_by(HistoryItem.watched_at.desc()).limit(500)
        ).all()
        lib = db.scalars(select(LibraryItem.meta_id).where(LibraryItem.user_id == user_id)).all()
    seeds: dict[str, str] = {}
    for meta_id, title in rows:
        seeds.setdefault(meta_id, title or "")
    return list(seeds.items()), set(lib) | set(seeds)


@app.get("/because")
async def because_you_watched(user: CurrentUser, rows: int = Query(3, ge=1, le=6)):
    """"Because you watched" rows: recommendations for your latest titles."""
    seeds, seen = await asyncio.to_thread(_because_seeds, user.id)
    return {"rows": await browse.because(await _tmdb_key(user), seeds, seen, rows)}


@app.get("/browse")
async def browse_tabs(user: CurrentUser):
    """The Browse page: an Anime tab and one per streaming service."""
    return {"tabs": browse.tabs(bool(await _tmdb_key(user))), "region": browse.REGION}


@app.get("/browse/{tab}/{row}")
async def browse_row(tab: str, row: str, user: CurrentUser, page: int = 1):
    """One row of the Browse page: {"items": [...], "more": bool}."""
    try:
        return await browse.row(await _tmdb_key(user), tab, row, page)
    except KeyError as e:
        raise HTTPException(404, "No such row") from e
    except PermissionError as e:
        raise HTTPException(409, str(e)) from e
    except Exception as e:  # noqa: BLE001
        raise HTTPException(502, f"Couldn't load this row: {browse.why(e)}") from e


@app.get("/ratings")
async def get_ratings(user: CurrentUser, ids: str = Query("", max_length=8000)):
    """Poster scores: {meta_id: {"imdb": "7.8", "rt": 91, "anilist": 82}}.

    Uses the MDBList / OMDb key saved in this profile's settings (or the main
    profile's). AniList scores for anime need no key.
    """
    settings = await asyncio.to_thread(_profile_settings, user.id)
    keys = {"mdblist": _setting_str(settings, "mdblistKey"), "omdb": _setting_str(settings, "omdbKey")}
    if not any(keys.values()) and user.id != OWNER_ID:
        owner = await asyncio.to_thread(_profile_settings, OWNER_ID)
        keys = {"mdblist": _setting_str(owner, "mdblistKey"), "omdb": _setting_str(owner, "omdbKey")}
    data, pending = await ratings.lookup(keys, [i.strip() for i in ids.split(",")])
    return {"ratings": data, "pending": pending, "problem": ratings.status(keys)}


def _setting_str(settings: dict, name: str) -> str:
    v = settings.get(name)
    if isinstance(v, str):
        v = v.strip()
        if v.startswith('"') and v.endswith('"'):
            v = v[1:-1]
        return v.strip()
    return ""


@app.get("/skips/{meta_id}")
def get_skips(
    meta_id: str, user: CurrentUser, season: int | None = None, episode: int | None = None,
    db: Session = Depends(get_db),
):
    """Your saved intro/outro times for a title.

    The most specific mark wins: this episode, then this season, then the
    whole title. Each comes back with "scope" so the app knows how sure it is.
    """
    rows = db.scalars(select(SkipSegment).where(SkipSegment.meta_id == meta_id)).all()

    def rank(s: SkipSegment) -> int | None:
        if s.episode is not None:
            return 3 if (s.season == season and s.episode == episode and episode is not None) else None
        if s.season is not None:
            return 2 if s.season == season else None
        return 1

    best: dict[str, tuple[int, SkipSegment]] = {}
    for s in rows:
        r = rank(s)
        if r is None:
            continue
        cur = best.get(s.kind)
        if cur is None or r > cur[0]:
            best[s.kind] = (r, s)
    return {k: skip_out(v) for k, (_, v) in best.items()}


@app.put("/skips/{meta_id}")
def save_skip(meta_id: str, body: SkipIn, user: CurrentUser, db: Session = Depends(get_db)):
    """Save (or replace) an intro/outro for a title, a season or one episode."""
    if body.end is not None and body.end <= body.start:
        raise HTTPException(422, "end must be after start")
    if body.episode is not None and body.season is None:
        raise HTTPException(422, "an episode needs a season")

    def same(col, v):
        return col.is_(None) if v is None else col == v

    existing = db.scalars(
        select(SkipSegment).where(
            SkipSegment.meta_id == meta_id,
            SkipSegment.kind == body.kind,
            same(SkipSegment.season, body.season),
            same(SkipSegment.episode, body.episode),
        )
    ).first()
    s = existing or SkipSegment(meta_id=meta_id, kind=body.kind, season=body.season, episode=body.episode)
    s.start, s.end, s.updated_at = body.start, body.end, utcnow()
    db.add(s)
    db.commit()
    return skip_out(s)


@app.delete("/skips/{skip_id}")
def delete_skip(skip_id: int, user: CurrentUser, db: Session = Depends(get_db)):
    db.execute(delete(SkipSegment).where(SkipSegment.id == skip_id))
    db.commit()
    return {"status": "deleted"}


class SettingsIn(BaseModel):
    data: dict
    # Newer apps also send the updated_at their settings were last synced
    # from ("base") and, for each setting changed on the device since then,
    # what it was before ("was"). When the server has a newer copy than
    # "base", only those changes are applied to it, so a device that missed
    # an update (an old addon list) can't put its stale values back.
    base: str | None = None
    was: dict | None = None


def _parse_at(v: str | None) -> datetime | None:
    try:
        return _aware(datetime.fromisoformat(v.replace("Z", "+00:00"))) if v else None
    except ValueError:
        return None


def _merge_list(stored: list, mine: list, before: list) -> list:
    """A list changed on a device (before -> mine) applied to the newer
    stored list: what the device added or removed, the rest as stored."""
    removed = [x for x in before if x not in mine]
    added = [x for x in mine if x not in before]
    if not removed and not added:
        # Only the order changed on the device: use its order.
        out = [x for x in mine if x in stored]
        return out + [x for x in stored if x not in out]
    out = [x for x in stored if x not in removed]
    return out + [x for x in added if x not in out]


def _as_list(v) -> list | None:
    """A list setting, also when the app keeps it as JSON text (addonUrls)."""
    if isinstance(v, list):
        return v
    if isinstance(v, str) and v.startswith("["):
        try:
            got = json.loads(v)
        except ValueError:
            return None
        return got if isinstance(got, list) else None
    return None


def merge_stale(stored: dict, incoming: dict, was: dict) -> dict:
    """Settings from a device that hadn't seen the stored (newer) copy:
    keep the stored values except the ones the device changed itself.
    For a list (like the addon list) only what the device added or removed
    is applied, so the other device's additions stay too."""
    out = dict(stored)
    for k, before in was.items():
        if k not in incoming:
            out.pop(k, None)  # removed on the device
            continue
        mine = incoming[k]
        lists = [_as_list(v) for v in (stored.get(k), mine, before)]
        if all(x is not None for x in lists):
            merged = _merge_list(*lists)
            # Stored the way the app wrote it (Dart's jsonEncode for text).
            out[k] = merged if isinstance(mine, list) else json.dumps(
                merged, separators=(",", ":"), ensure_ascii=False)
        else:
            out[k] = mine
    return out


def find_settings(db: Session, uid: int, name: str) -> SyncedSettings | None:
    return db.scalars(
        select(SyncedSettings).where(SyncedSettings.user_id == uid, SyncedSettings.name == name)
    ).first()


# Every profile uses the main profile's addon list and service keys (TMDB,
# OMDb, MDBList, skip list); SHARE_ADDONS=0 in .env gives each profile its
# own again. Other per-profile things (AniList, debrid, languages, history)
# stay separate.
SHARE_ADDONS = os.environ.get("SHARE_ADDONS", "1") != "0"
SHARED_KEYS = ("addonUrls", "tmdbKey", "omdbKey", "mdblistKey", "skipdbKey")
# A settings row on the main profile that remembers its addon list and when
# it last changed, so other profiles' devices can tell they need it.
_SHARED_MARK = "shared-addons"
_shared_cache: dict = {}


def _aware(dt: datetime | None) -> datetime | None:
    """SQLite gives times back without a time zone; they're all UTC."""
    if dt is not None and dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt


def shared_addons(db: Session) -> tuple[dict, datetime | None]:
    """The main profile's shared settings ({"addonUrls": ...}, stored the way
    the app keeps them) and when they last changed. ({}, None) if none yet."""
    if not SHARE_ADDONS:
        return {}, None
    owner_at = db.scalars(select(SyncedSettings.updated_at).where(
        SyncedSettings.user_id == OWNER_ID, SyncedSettings.name == "app")).first()
    if owner_at is None:
        return {}, None
    if _shared_cache.get("owner_at") == owner_at:
        return _shared_cache["values"], _shared_cache["at"]
    row = find_settings(db, OWNER_ID, "app")
    try:
        data = json.loads(row.data) if row else {}
    except ValueError:
        data = {}
    values = {k: data[k] for k in SHARED_KEYS if isinstance(data, dict) and data.get(k) is not None}
    raw = json.dumps(values, sort_keys=True)
    mark = find_settings(db, OWNER_ID, _SHARED_MARK)
    if mark is None or mark.data != raw:
        mark = mark or SyncedSettings(user_id=OWNER_ID, name=_SHARED_MARK)
        mark.data, mark.updated_at = raw, utcnow()
        db.add(mark)
        try:
            db.commit()
        except Exception:  # noqa: BLE001 - another request saved it at the same moment
            db.rollback()
            mark = find_settings(db, OWNER_ID, _SHARED_MARK)
    at = _aware(mark.updated_at) if mark else None
    _shared_cache.update(owner_at=owner_at, values=values, at=at)
    return values, at


def with_shared(db: Session, user_id: int, data: dict) -> dict:
    """A profile's settings with the main profile's addon list in place."""
    if user_id == OWNER_ID or not SHARE_ADDONS:
        return data
    values, _ = shared_addons(db)
    return {**data, **values} if values else data


def _profile_settings(user_id: int) -> dict:
    """This profile's synced app settings (short DB visit, off the event loop),
    with the main profile's addons when they're shared."""
    with SessionLocal() as db:
        row = find_settings(db, user_id, "app")
        try:
            data = json.loads(row.data) if row else {}
        except ValueError:
            data = {}
        data = data if isinstance(data, dict) else {}
        return with_shared(db, user_id, data)


@app.get("/brain/streams")
async def brain_streams(
    user: CurrentUser,
    type: MediaType,
    id: Annotated[str, Query(min_length=1, max_length=256)],
    meta_id: Annotated[str | None, Query(max_length=128)] = None,
    max_height: Annotated[int, Query(ge=240, le=4320)] = 1080,
    prefer_binge: Annotated[str | None, Query(max_length=256)] = None,
    prefer_group: Annotated[str | None, Query(max_length=64)] = None,
    prefer_height: Annotated[int | None, Query()] = None,
    # The device's player can decode Dolby TrueHD (Windows app 83+).
    truehd: bool = False,
):
    """Ask this profile's addons for streams and rank them with its
    languages, quality rules and the release it used last time. The device
    only says how tall its screen is."""
    settings = await asyncio.to_thread(_profile_settings, user.id)
    prefer = None
    if prefer_binge or prefer_group:
        prefer = {"b": prefer_binge, "g": prefer_group, "h": prefer_height}
    return await brain.find_streams(settings, type, id, meta_id, max_height, prefer, truehd_ok=truehd,
                                    auto_hidden=await _hidden_services(user, settings),
                                    cached_only=_cached_only(user))


async def _hidden_services(user: User, settings: dict) -> set[str]:
    """Debrid services whose streams this profile never gets: run-out
    accounts, and the services the main profile hid (the shared addons use
    its accounts, so what it hides is hidden for every profile)."""
    hidden = await _expired_services(user.id, settings)
    if user.id != OWNER_ID:
        own = await asyncio.to_thread(_profile_settings, OWNER_ID)
        hidden |= {str(x) for x in brain._decode(own.get("hiddenDebrid"), []) or []}
    return hidden


@app.get("/brain/addon")
async def brain_addon(
    user: CurrentUser,
    url: Annotated[str, Query(min_length=8, max_length=4096)],
):
    """Fetch an addon URL (manifest, catalog, meta, subtitles) for the app,
    cached on the server. Only addons in this profile's list are allowed."""
    settings = await asyncio.to_thread(_profile_settings, user.id)
    addons = brain.profile_setup(settings, None, 1080)[0]
    if not brain.allowed(url, addons):
        raise HTTPException(status_code=403, detail="That addon isn't in this profile's list")
    try:
        return await brain.fetch_json(url)
    except Exception as e:  # noqa: BLE001
        raise HTTPException(status_code=502, detail=f"Addon error: {e}") from e


# ---------- Play on TV: phones send commands, TVs/PCs pick them up ----------
#
# Kept in memory: which devices have the app open right now and what each
# is playing. Devices check in every few seconds; nothing here needs saving.

class RemoteHello(BaseModel):
    device_id: str = Field(min_length=4, max_length=64)
    name: str = Field(min_length=1, max_length=64)
    kind: Literal["tv", "phone", "pc"] = "pc"
    receives: bool = True  # shows up as somewhere to play
    state: dict | None = None  # what it's playing: title, playing, position, duration


class RemoteCommand(BaseModel):
    action: Literal["play", "pause", "resume", "toggle", "seek", "stop", "next", "skip", "search"]
    type: str | None = Field(default=None, max_length=16)
    meta_id: str | None = Field(default=None, max_length=128)
    video_id: str | None = Field(default=None, max_length=256)
    seconds: float | None = None  # seek: jump by this many seconds
    title: str | None = Field(default=None, max_length=256)
    query: str | None = Field(default=None, max_length=200)  # search: what to look for


_devices: dict[str, dict] = {}
_queues: dict[str, list[dict]] = {}
DEVICE_TTL = 20  # seconds without checking in = gone


@app.post("/remote/hello")
def remote_hello(body: RemoteHello, user: CurrentUser):
    """A device checking in. Returns the commands waiting for it."""
    now = utcnow()
    _devices[body.device_id] = {
        "device_id": body.device_id,
        "name": body.name,
        "kind": body.kind,
        "receives": body.receives,
        "profile_id": user.id,
        "profile": user.name,
        "state": body.state or {},
        "seen": now,
    }
    out: dict = {"commands": _queues.pop(body.device_id, [])}
    with SessionLocal() as db:
        _, at = shared_addons(db)
    if at:
        # Devices pull settings again when this changes (new addon list).
        out["addons_at"] = at.isoformat()
    return out


@app.get("/remote/devices")
def remote_devices(_: CurrentUser, exclude: str | None = None):
    """Devices with the app open that can play things."""
    now = utcnow()
    for k in [k for k, d in _devices.items() if (now - d["seen"]).total_seconds() > DEVICE_TTL]:
        _devices.pop(k, None)
        _queues.pop(k, None)
    return [
        {k: v for k, v in d.items() if k != "seen"}
        for d in sorted(_devices.values(), key=lambda d: d["name"].lower())
        if d["receives"] and d["device_id"] != exclude
    ]


@app.post("/remote/devices/{device_id}/command")
def remote_command(device_id: str, body: RemoteCommand, user: CurrentUser):
    if device_id not in _devices:
        raise HTTPException(status_code=404, detail="That device isn't online")
    cmd = body.model_dump(exclude_none=True)
    cmd["profile_id"] = user.id  # play it as whoever sent it
    q = _queues.setdefault(device_id, [])
    q.append(cmd)
    del q[:-20]
    return {"queued": len(q)}


# ---------- App updates through the server ----------
#
# With GITHUB_TOKEN in .env, devices get new app builds from here, so a
# private repo's token lives only on the server (not on every TV/phone).

GITHUB_TOKEN = os.environ.get("GITHUB_TOKEN", "").strip()
GITHUB_REPO = os.environ.get("GITHUB_REPO", "r1dik/STREMLIKE").strip()


def _gh_headers(accept: str = "application/vnd.github+json") -> dict:
    return {"Authorization": f"Bearer {GITHUB_TOKEN}", "Accept": accept, "User-Agent": "MediaTracker"}


async def _gh_latest() -> dict:
    if not GITHUB_TOKEN:
        raise HTTPException(status_code=404, detail="Updates through the server aren't set up (add GITHUB_TOKEN to .env)")
    r = await brain.client().get(
        f"https://api.github.com/repos/{GITHUB_REPO}/releases/tags/latest", headers=_gh_headers()
    )
    if r.status_code == 404:
        raise HTTPException(status_code=502, detail="No app release on GitHub right now (a new build may still be publishing)")
    if r.status_code in (401, 403):
        raise HTTPException(status_code=502, detail=f"GitHub refused the token ({r.status_code}): check GITHUB_TOKEN in .env")
    if r.status_code != 200:
        raise HTTPException(status_code=502, detail=f"GitHub returned {r.status_code}")
    return r.json()


@app.get("/updates/latest")
async def updates_latest(_: LoginOnly, platform: Literal["windows", "android"]):
    """The newest app build for this kind of device."""
    rel = await _gh_latest()
    m = re.search(r"build (\d+)", rel.get("name") or "")
    ext = ".apk" if platform == "android" else ".zip"
    asset = next(
        (a for a in rel.get("assets", []) if a["name"].startswith("StreamPlayer") and a["name"].endswith(ext)), None
    )
    return {
        "build": int(m.group(1)) if m else 0,
        "asset": asset["name"] if asset else None,
        "size": asset["size"] if asset else 0,
    }


async def _send_asset(asset_name: str) -> StreamingResponse:
    rel = await _gh_latest()
    asset = next((a for a in rel.get("assets", []) if a["name"] == asset_name), None)
    if asset is None or not asset_name.startswith("StreamPlayer"):
        raise HTTPException(status_code=404, detail="No such download")
    first = await brain.client().get(
        asset["url"], headers=_gh_headers("application/octet-stream"), follow_redirects=False
    )
    url = first.headers.get("location")
    if first.status_code not in (301, 302, 303, 307) or not url:
        raise HTTPException(status_code=502, detail=f"GitHub returned {first.status_code}")

    async def body():
        # The signed link needs no token (and mustn't get one).
        async with brain.client().stream("GET", url) as r:
            async for chunk in r.aiter_bytes(1 << 16):
                yield chunk

    media = "application/vnd.android.package-archive" if asset_name.endswith(".apk") else "application/zip"
    return StreamingResponse(
        body(),
        media_type=media,
        headers={"Content-Length": str(asset["size"]), "Content-Disposition": f'attachment; filename="{asset_name}"'},
    )


@app.get("/updates/download/{asset_name}")
async def updates_download(asset_name: str, _: LoginOnly):
    """Streams an app build from GitHub to the device."""
    return await _send_asset(asset_name)


async def _asset_head(asset_name: str) -> Response:
    """Answer the quick "what is this?" check Downloader / browsers make first."""
    rel = await _gh_latest()
    asset = next((a for a in rel.get("assets", []) if a["name"] == asset_name), None)
    if asset is None:
        raise HTTPException(status_code=404, detail="No such download")
    media = "application/vnd.android.package-archive" if asset_name.endswith(".apk") else "application/zip"
    return Response(
        media_type=media,
        headers={"Content-Length": str(asset["size"]), "Content-Disposition": f'attachment; filename="{asset_name}"'},
    )


async def _first_install(asset_name: str, request: Request) -> Response:
    if not GITHUB_TOKEN:
        # Public repo: straight to the newest build on GitHub.
        return RedirectResponse(f"https://github.com/{GITHUB_REPO}/releases/download/latest/{asset_name}")
    if request.method == "HEAD":
        return await _asset_head(asset_name)
    return await _send_asset(asset_name)


# First install on a phone or Fire TV: type http://<server>:<port>/app.apk in
# Downloader or the browser (/apk works too). Only reachable on your network /
# Tailscale; the app holds no secrets, the API key comes later from pairing.
@app.api_route("/app.apk", methods=["GET", "HEAD"], include_in_schema=False)
@app.api_route("/apk", methods=["GET", "HEAD"], include_in_schema=False)
@app.api_route("/StreamPlayer-Android.apk", methods=["GET", "HEAD"], include_in_schema=False)
async def get_apk(request: Request):
    return await _first_install("StreamPlayer-Android.apk", request)


@app.api_route("/windows", methods=["GET", "HEAD"], include_in_schema=False)
@app.api_route("/app.zip", methods=["GET", "HEAD"], include_in_schema=False)
async def get_windows(request: Request):
    """First install on a PC: http://<server>:<port>/windows"""
    return await _first_install("StreamPlayer-Windows.zip", request)


def _followed_shows(user_id: int) -> tuple[dict[str, str], dict[str, set[str]]]:
    """Shows this profile follows (library, in progress, watched lately) and
    which of their episodes it has seen."""
    since = utcnow() - timedelta(days=60)
    with SessionLocal() as db:
        shows: dict[str, str] = {}
        for meta_id, type_ in db.execute(
            select(LibraryItem.meta_id, LibraryItem.type).where(LibraryItem.user_id == user_id)
        ):
            if type_ != "movie":
                shows[meta_id] = type_
        for meta_id, type_ in db.execute(
            select(Progress.meta_id, Progress.type).where(Progress.user_id == user_id)
        ):
            if type_ != "movie":
                shows[meta_id] = type_
        for meta_id, type_ in db.execute(
            select(HistoryItem.meta_id, HistoryItem.type)
            .where(HistoryItem.user_id == user_id, HistoryItem.watched_at >= since)
            .distinct()
        ):
            if type_ != "movie":
                shows[meta_id] = type_
        seen: dict[str, set[str]] = {}
        if shows:
            for meta_id, video_id in db.execute(
                select(HistoryItem.meta_id, HistoryItem.video_id).where(
                    HistoryItem.user_id == user_id, HistoryItem.meta_id.in_(list(shows))
                )
            ):
                seen.setdefault(meta_id, set()).add(video_id)
    return shows, seen


async def _episodes_between(user_id: int, since: datetime, until: datetime, unseen_only: bool) -> list[dict]:
    """Episodes of shows this profile follows released between two times
    (show details come from the server's addon cache)."""
    settings, (shows, seen) = await asyncio.gather(
        asyncio.to_thread(_profile_settings, user_id), asyncio.to_thread(_followed_shows, user_id)
    )
    addons = brain.profile_setup(settings, None, 1080)[0]
    sem = asyncio.Semaphore(6)

    async def one(meta_id: str, type_: str) -> list[dict]:
        async with sem:
            meta = await brain.meta_for(addons, type_, meta_id)
        if not meta:
            return []
        out = []
        for v in meta.get("videos") or []:
            if not isinstance(v, dict) or not v.get("id") or (v.get("season") or 1) <= 0:
                continue
            try:
                released = datetime.fromisoformat(str(v.get("released") or "").replace("Z", "+00:00"))
            except ValueError:
                continue
            if released.tzinfo is None:
                released = released.replace(tzinfo=timezone.utc)
            if not since <= released < until:
                continue
            if unseen_only and v["id"] in seen.get(meta_id, set()):
                continue
            out.append({
                "meta_id": meta_id,
                "type": type_,
                "name": meta.get("name") or "",
                "poster": meta.get("poster"),
                "video_id": v["id"],
                "season": v.get("season"),
                "episode": v.get("episode") or v.get("number"),
                "title": v.get("title") or v.get("name") or "",
                "released": released.isoformat(),
            })
        return out

    found = await asyncio.gather(*(one(m, t) for m, t in shows.items()))
    return [e for lst in found for e in lst]


@app.get("/alerts/new-episodes")
async def new_episodes(user: CurrentUser, days: Annotated[int, Query(ge=1, le=60)] = 3):
    """Episodes of shows this profile follows that came out in the last few
    days and it hasn't watched. Phones check this in the background."""
    now = utcnow()
    eps = await _episodes_between(user.id, now - timedelta(days=days), now + timedelta(seconds=1), True)
    return sorted(eps, key=lambda e: e["released"], reverse=True)


@app.get("/episodes/airing")
async def episodes_airing(user: CurrentUser, start: datetime, end: datetime):
    """Episodes of followed shows released between start and end (the
    Calendar's week), oldest first."""
    if start.tzinfo is None:
        start = start.replace(tzinfo=timezone.utc)
    if end.tzinfo is None:
        end = end.replace(tzinfo=timezone.utc)
    if end <= start or end - start > timedelta(days=62):
        raise HTTPException(status_code=400, detail="Pick a range of up to two months")
    eps = await _episodes_between(user.id, start, end, False)
    return sorted(eps, key=lambda e: e["released"])


def _utc_offsets(text: str) -> list[tuple[float, int]]:
    """The app's time zone as "since:minutes,..." (unix seconds, minutes from
    UTC; one entry per clock change), oldest first. Nonsense is ignored."""
    out = []
    for part in text.split(","):
        since, _, minutes = part.partition(":")
        try:
            at, mins = float(since), int(minutes)
        except ValueError:
            continue
        if abs(mins) <= 15 * 60:
            out.append((at, mins))
    return sorted(out)


def _stats(user_id: int, year: int | None, offsets: list[tuple[float, int]] | None = None) -> dict:
    with SessionLocal() as db:
        q = select(HistoryItem).where(HistoryItem.user_id == user_id)
        rows = list(db.scalars(q.order_by(HistoryItem.watched_at)))
        # Typical lengths for the same show, to estimate rows recorded before
        # lengths were saved.
        known: dict[str, list[float]] = {}
        for r in rows:
            if r.duration:
                known.setdefault(r.meta_id, []).append(r.duration)
    avg = {k: sum(v) / len(v) for k, v in known.items()}

    def length(r: HistoryItem) -> tuple[float, bool]:
        if r.duration:
            return r.duration, False
        if r.meta_id in avg:
            return avg[r.meta_id], True
        return (110 * 60 if r.type == "movie" else 30 * 60), True

    def when(r: HistoryItem) -> datetime:
        """When it was watched, on your clock (UTC for apps that don't say)."""
        w = r.watched_at
        w = w if w.tzinfo else w.replace(tzinfo=timezone.utc)
        if not offsets:
            return w.astimezone(timezone.utc)
        t = w.timestamp()
        mins = next((m for since, m in reversed(offsets) if t >= since), offsets[0][1])
        return w.astimezone(timezone(timedelta(minutes=mins)))

    years = sorted({when(r).year for r in rows}, reverse=True)
    if year is not None:
        rows = [r for r in rows if when(r).year == year]

    total = 0.0
    estimated = False
    shows: dict[str, dict] = {}
    months = [0.0] * 12
    weekdays = [0.0] * 7
    days: dict[str, float] = {}
    movies = episodes = 0
    for r in rows:
        secs, est = length(r)
        estimated |= est
        total += secs
        w = when(r)
        months[w.month - 1] += secs
        weekdays[w.weekday()] += secs
        day = w.date().isoformat()
        days[day] = days.get(day, 0) + secs
        if r.type == "movie":
            movies += 1
        else:
            episodes += 1
        s = shows.setdefault(r.meta_id, {"meta_id": r.meta_id, "type": r.type, "title": None, "poster": r.poster,
                                          "count": 0, "seconds": 0.0})
        s["count"] += 1
        s["seconds"] += secs
        if r.poster:
            s["poster"] = r.poster
        if r.title and r.type == "movie":
            s["title"] = r.title

    # Longest run of days in a row with something watched.
    best = run = 0
    prev = None
    for d in sorted(days):
        cur = datetime.fromisoformat(d).date()
        run = run + 1 if prev and (cur - prev).days == 1 else 1
        best = max(best, run)
        prev = cur
    biggest_day = max(days.items(), key=lambda kv: kv[1]) if days else None
    top = sorted(shows.values(), key=lambda s: s["seconds"], reverse=True)[:10]
    for t in top:
        t["hours"] = round(t.pop("seconds") / 3600, 1)
    return {
        "year": year,
        "years": years,
        "hours": round(total / 3600, 1),
        "estimated": estimated,
        "movies": movies,
        "episodes": episodes,
        "titles": len(shows),
        "longest_streak_days": best,
        "biggest_day": {"date": biggest_day[0], "hours": round(biggest_day[1] / 3600, 1)} if biggest_day else None,
        "by_month_hours": [round(m / 3600, 1) for m in months],
        "by_weekday_hours": [round(d / 3600, 1) for d in weekdays],  # Monday first
        "top": top,
    }


@app.get("/stats")
async def stats(user: CurrentUser, year: int | None = None, tz: Annotated[str, Query(max_length=4000)] = ""):
    """Watching stats for this profile: all time, or one year (year in review).
    tz: the device's time zone, so an evening counts for the right day."""
    return await asyncio.to_thread(_stats, user.id, year, _utc_offsets(tz))


# ---------- Watch together ----------

class PartyStart(BaseModel):
    # Leave the title out to open a lobby: people join and wait, and the
    # host's next pick plays for everyone.
    type: MediaType | None = None
    meta_id: str = Field(default="", max_length=128)
    video_id: str = Field(default="", max_length=256)
    title: str = Field(default="", max_length=256)
    stream: dict | None = None  # the host's stream (Stremio stream object)
    max_height: int = Field(default=1080, ge=240, le=4320)


class PartyJoin(BaseModel):
    code: str = Field(min_length=6, max_length=6, pattern=r"^\d{6}$")
    name: str = Field(default="Guest", max_length=40)


class PartySync(BaseModel):
    action: Literal["play", "pause", "seek"] | None = None  # the leader's only
    position: float | None = None
    delay_ms: int = Field(default=0, ge=0, le=5000)  # start together a moment from now
    without_waiting: bool = False  # play: even though someone hasn't loaded it
    # Everyone: what their player is doing.
    ready: bool | None = None
    buffering: bool | None = None
    video_id: str | None = Field(default=None, max_length=256)


class PartyLoad(BaseModel):
    type: MediaType
    meta_id: str = Field(max_length=128)
    video_id: str = Field(max_length=256)
    title: str = Field(default="", max_length=256)
    stream: dict


async def _guest_copy(user_id: int, body: PartyStart | PartyLoad, max_height: int = 1080) -> dict | None:
    """A copy of the stream guests can use: the host's own unless it's Real-
    Debrid (one place at a time), then the best non-Real-Debrid alternative."""
    if not body.stream or not party.looks_real_debrid(body.stream):
        return None
    try:
        settings = await asyncio.to_thread(_profile_settings, user_id)
        hints = body.stream.get("behaviorHints") or {}
        prefer = {"b": hints.get("bingeGroup"), "g": brain.release_group(body.stream), "h": None}
        found = await brain.find_streams(settings, body.type, body.video_id, body.meta_id, max_height, prefer)
        for gi, si in found["ranked"]:
            s = found["addons"][gi]["streams"][si]
            if not party.looks_real_debrid(s):
                return s
    except Exception:  # noqa: BLE001
        pass
    return None


def _party_member(party_id: str, token: str | None):
    found = party.by_token(party_id, token)
    if found is None:
        raise HTTPException(404, "That watch-together session has ended")
    return found


@app.post("/party")
async def party_start(body: PartyStart, user: CurrentUser):
    """Start watching together; returns the 6-digit code to share."""
    guest = await _guest_copy(user.id, body, body.max_height)
    p, token = party.create(user.id, user.name or "Host", body.type or "", body.meta_id, body.video_id,
                            body.title, body.stream, guest)
    out = p.view(p.tokens[token])
    out["token"] = token
    out["guest_note"] = (
        "Guests get a different copy (your stream is Real-Debrid)" if guest
        else ("Your stream is Real-Debrid and no other copy was found: guests may be blocked"
              if party.looks_real_debrid(body.stream) else None)
    )
    return out


@app.post("/party/join")
def party_join(body: PartyJoin, request: Request):
    """Join with a code. No login: the reply's token only works for this session."""
    client = request.client.host if request.client else "?"
    try:
        found = party.join(body.code, body.name, client)
    except PermissionError as e:
        raise HTTPException(429, str(e)) from e
    if found is None:
        raise HTTPException(404, "No watch-together session with that code")
    p, token = found
    out = p.view(p.tokens[token])
    out["token"] = token
    return out


@app.post("/party/{party_id}/sync")
def party_sync(party_id: str, body: PartySync, x_party_token: Annotated[str | None, Header()] = None):
    """Check in (every second or two): send play/pause/seek, get the shared state."""
    p, mid = _party_member(party_id, x_party_token)
    host = p.members[mid].host
    # Only the leader controls playback (and only for what's playing now: a
    # late pause from the previous episode's player doesn't count).
    if body.action and host and (body.video_id is None or body.video_id == p.video_id):
        p.apply(body.action, body.position, body.delay_ms, body.without_waiting)
    p.report(mid, body.ready, body.buffering, body.video_id, body.position if not body.action else None)
    return p.view(mid)


@app.post("/party/{party_id}/load")
async def party_load(party_id: str, body: PartyLoad, user: CurrentUser,
                     x_party_token: Annotated[str | None, Header()] = None):
    """Host moves everyone to another episode."""
    p, mid = _party_member(party_id, x_party_token)
    if not p.members[mid].host:
        raise HTTPException(403, "Only the host can change what's playing")
    guest = await _guest_copy(user.id, body)
    p.type, p.meta_id, p.video_id, p.title = body.type, body.meta_id, body.video_id, body.title
    p.stream, p.guest_stream = body.stream, guest or body.stream
    p.playing, p.position, p.at, p.held, p.waiting_for = False, 0.0, party.now_ms(), False, []
    party.new_video(p)
    p.version += 1
    return p.view(mid)


@app.post("/party/{party_id}/end")
def party_end(party_id: str, x_party_token: Annotated[str | None, Header()] = None):
    """Host ends the session (guests' passes stop working); a guest just leaves."""
    p, mid = _party_member(party_id, x_party_token)
    if p.members[mid].host:
        p.ended = True
        p.version += 1
    else:
        p.members.pop(mid, None)
        p.tokens = {t: m for t, m in p.tokens.items() if m != mid}
    return {"ok": True}


CONTROL_DIR = Path(os.environ.get("CONTROL_DIR", "/control"))
HELPER_FRESH = 60  # seconds: update-watch.ps1 checks in every 5


def _version() -> str:
    try:
        return (Path(__file__).parent / "VERSION").read_text().strip()
    except OSError:
        return ""


def _update_state() -> dict:
    status: dict = {}
    try:
        status = json.loads((CONTROL_DIR / "update-status.json").read_text(encoding="utf-8-sig"))
    except (OSError, ValueError):
        pass
    helper = False
    try:
        # Written by Windows as UTC like 2026-11-23T08:05:00.1234567Z: seconds are plenty.
        raw = (CONTROL_DIR / "watcher-alive").read_text(encoding="utf-8-sig").strip()[:19]
        beat = datetime.strptime(raw, "%Y-%m-%dT%H:%M:%S").replace(tzinfo=timezone.utc)
        helper = (utcnow() - beat).total_seconds() < HELPER_FRESH
    except (OSError, ValueError):
        pass
    if not CONTROL_DIR.is_dir():
        note = "Almost there: run the \"Media Tracker updates\" task on the server once more to turn this on."
    elif not helper:
        note = ("The update helper on the server isn't running. It starts when you sign in to the server, "
                "or run the \"Media Tracker updates\" task once.")
    else:
        note = ""
    return {
        "version": _version(),
        "status": status if isinstance(status, dict) else {},
        "helper": helper,
        "helper_note": note,
        "requested": (CONTROL_DIR / "update-requested").exists(),
    }


@app.get("/server/update")
def update_status(_: OwnerLogin):
    """Where "Update now" is up to, and whether the server can do it."""
    return _update_state()


@app.post("/server/update")
def update_now(_: OwnerLogin):
    """Ask the server to check GitHub and install a new version now."""
    st = _update_state()
    if not st["helper"]:
        raise HTTPException(503, st["helper_note"])
    try:
        (CONTROL_DIR / "update-requested").write_text(utcnow().isoformat())
    except OSError as e:
        raise HTTPException(503, f"Couldn't ask the server to update: {e}") from e
    st["requested"] = True
    return st


_SERVER_PAGE = (Path(__file__).parent / "server_page.html")


@app.get("/server", include_in_schema=False, response_class=HTMLResponse)
def server_page():
    """A small page with the server's status and an Update now button."""
    return HTMLResponse(_SERVER_PAGE.read_text(encoding="utf-8"))


@app.get("/", include_in_schema=False)
def root():
    return RedirectResponse("/server")


# ---------- the address friends use ----------
# With Tailscale Funnel the server also has a public https address. Invites
# use it, and friends' apps move to it by themselves (so they don't need
# Tailscale). Kept in the database so no .env change is needed.

_PUBLIC_URL = "public-url"


def public_url(db: Session) -> str:
    row = find_settings(db, OWNER_ID, _PUBLIC_URL)
    return (row.data or "").strip() if row else ""


class PublicUrlIn(BaseModel):
    url: str = Field(default="", max_length=200)


@app.put("/server/public-url")
def set_public_url(body: PublicUrlIn, _: OwnerLogin, db: Session = Depends(get_db)):
    """Save (or clear, with "") the address friends reach this server on."""
    url = body.url.strip().rstrip("/")
    if url and not re.fullmatch(r"https://[A-Za-z0-9.-]+(:\d+)?", url):
        raise HTTPException(400, "Use the https address Tailscale Funnel shows, like https://nucbox.tail1234.ts.net")
    row = find_settings(db, OWNER_ID, _PUBLIC_URL) or SyncedSettings(user_id=OWNER_ID, name=_PUBLIC_URL)
    row.data, row.updated_at = url, utcnow()
    db.add(row)
    db.commit()
    return {"public_url": url}


@app.get("/server-info")
def server_info(_: OwnerLogin, db: Session = Depends(get_db)):
    """Details devices keep so they can wake this computer when it's asleep."""
    return {
        "mac": os.environ.get("SERVER_MAC", "").strip(),
        "lan_ip": os.environ.get("SERVER_LAN_IP", "").strip(),
        "broadcast": os.environ.get("SERVER_BROADCAST", "").strip(),
        "public_url": public_url(db),
    }


@app.get("/backups/status")
def backups_status(_: CurrentUser):
    """The newest database backup (made by the backup container)."""
    folder = Path(os.environ.get("BACKUP_DIR", "/backups"))
    files = sorted(folder.glob("tracker-*.dump")) if folder.is_dir() else []
    last_line = ""
    try:
        last_line = (folder / "backup.log").read_text().strip().splitlines()[-1]
    except (OSError, IndexError):
        pass
    if not files:
        return {"enabled": folder.is_dir(), "count": 0, "latest": None, "log": last_line}
    f = files[-1]
    st = f.stat()
    return {
        "enabled": True,
        "count": len(files),
        "latest": datetime.fromtimestamp(st.st_mtime, timezone.utc).isoformat(),
        "size": st.st_size,
        "log": last_line,
    }


@app.get("/settings/{name}")
def get_settings(name: str, user: CurrentUser, db: Session = Depends(get_db)):
    """Settings saved by one of your devices (404 if none yet)."""
    row = find_settings(db, user.id, name)
    if not row:
        raise HTTPException(404, "No settings saved yet")
    data, at = json.loads(row.data), _aware(row.updated_at)
    if name == "app" and user.id != OWNER_ID and isinstance(data, dict):
        # Other profiles get the main profile's addons, and count as changed
        # when those change, so their devices pick the new list up.
        data = with_shared(db, user.id, data)
        _, shared_at = shared_addons(db)
        if shared_at and shared_at > at:
            at = shared_at
    return {"data": data, "updated_at": at}


@app.put("/settings/{name}")
def put_settings(name: str, body: SettingsIn, user: CurrentUser, db: Session = Depends(get_db)):
    raw = json.dumps(body.data)
    if len(raw) > 2_000_000:
        raise HTTPException(413, "Settings too large")
    data, was = body.data, body.was
    if name == "app" and SHARE_ADDONS and user.id != OWNER_ID:
        # Only the main profile changes addons: another profile's list is
        # never saved (it gets the main one back below).
        data = {k: v for k, v in data.items() if k not in SHARED_KEYS}
        if was is not None:
            was = {k: v for k, v in was.items() if k not in SHARED_KEYS}
    row = find_settings(db, user.id, name)
    base = _parse_at(body.base)
    merged = False
    if row is not None and was is not None and base is not None and _aware(row.updated_at) > base:
        # This device missed a newer save from another device.
        try:
            stored = json.loads(row.data)
        except ValueError:
            stored = None
        if isinstance(stored, dict):
            data, merged = merge_stale(stored, data, was), True
    row = row or SyncedSettings(user_id=user.id, name=name)
    row.data, row.updated_at = json.dumps(data), utcnow()
    db.add(row)
    db.commit()
    out: dict = {"status": "saved", "updated_at": row.updated_at}
    if merged:
        # What's saved now; the device takes these values.
        out["current"] = with_shared(db, user.id, data) if name == "app" else data
    if name == "app":
        values, _ = shared_addons(db)  # notes the main profile's change right away
        if user.id != OWNER_ID:
            # This device has another addon list: it takes the main profile's.
            fix = {k: v for k, v in values.items() if body.data.get(k) != v}
            if fix:
                out["shared"] = fix
    return out


@app.get("/library")
def get_library(user: CurrentUser, type: MediaType | None = None, db: Session = Depends(get_db)):
    q = select(LibraryItem).where(LibraryItem.user_id == user.id).order_by(LibraryItem.added_at.desc())
    if type:
        q = q.where(LibraryItem.type == type)
    return [library_out(i) for i in db.scalars(q)]


def library_out(i: LibraryItem) -> dict:
    return {
        "meta_id": i.meta_id, "type": i.type, "title": i.title, "poster": i.poster, "added_at": i.added_at,
        "status": i.status or "watching", "completed_at": i.completed_at, "returned_at": i.returned_at,
        "note": i.note,
    }


class LibraryStatus(BaseModel):
    status: Literal["watching", "completed"]


@app.patch("/library/{meta_id}")
def set_library_status(meta_id: str, body: LibraryStatus, user: CurrentUser, db: Session = Depends(get_db)):
    """Mark a show completed (kept, out of the main list) or back to watching."""
    item = db.scalars(
        select(LibraryItem).where(LibraryItem.user_id == user.id, LibraryItem.meta_id == meta_id)
    ).first()
    if item is None:
        raise HTTPException(404, "Not in your library")
    item.status = body.status
    item.completed_at = utcnow() if body.status == "completed" else None
    item.returned_at = None
    item.note = None
    db.commit()
    return library_out(item)


# Completed shows: bring back on new episodes / seasons (and auto-complete).
_last_recheck: dict[int, float] = {}


def _library_snapshot(user_id: int) -> tuple[list[dict], dict[str, set[str]], set[str]]:
    with SessionLocal() as db:
        items = [
            {"meta_id": i.meta_id, "type": i.type, "status": i.status or "watching",
             "completed_at": i.completed_at, "note": i.note, "title": i.title}
            for i in db.scalars(select(LibraryItem).where(LibraryItem.user_id == user_id))
        ]
        all_ids = {i["meta_id"] for i in items}
        series = [i for i in items if i["type"] != "movie"]
        seen: dict[str, set[str]] = {}
        if series:
            for meta_id, video_id in db.execute(
                select(HistoryItem.meta_id, HistoryItem.video_id).where(
                    HistoryItem.user_id == user_id, HistoryItem.meta_id.in_([i["meta_id"] for i in series])
                )
            ):
                seen.setdefault(meta_id, set()).add(video_id)
    return series, seen, all_ids


def _apply_library_changes(user_id: int, changes: list[dict]) -> None:
    now = utcnow()
    with SessionLocal() as db:
        for c in changes:
            if c.get("add"):
                exists = db.scalars(select(LibraryItem).where(
                    LibraryItem.user_id == user_id, LibraryItem.meta_id == c["meta_id"])).first()
                if exists:
                    continue
                db.add(LibraryItem(user_id=user_id, meta_id=c["meta_id"], type=c["type"], title=c.get("title"),
                                   poster=c.get("poster"), added_at=now, status="watching",
                                   returned_at=now, note=c.get("note")))
                continue
            item = db.scalars(select(LibraryItem).where(
                LibraryItem.user_id == user_id, LibraryItem.meta_id == c["meta_id"])).first()
            if item is None:
                continue
            if "status" in c:
                item.status = c["status"]
                if c["status"] == "completed":
                    item.completed_at, item.returned_at = now, None
                else:
                    item.completed_at, item.returned_at = None, now
            item.note = c.get("note", item.note)
        db.commit()


async def recheck_library(user_id: int) -> list[dict]:
    settings = await asyncio.to_thread(_profile_settings, user_id)
    addons = brain.profile_setup(settings, None, 1080)[0]
    if not addons:
        return []
    series, seen, all_ids = await asyncio.to_thread(_library_snapshot, user_id)
    now = utcnow()
    sem = asyncio.Semaphore(4)
    changes: list[dict] = []

    async def one(item: dict) -> None:
        async with sem:
            meta = await brain.meta_for(addons, item["type"], item["meta_id"])
            if meta:
                d = seasons.decide(item, meta, seen.get(item["meta_id"], set()), now)
                if d:
                    changes.append({"meta_id": item["meta_id"], **d, "title": meta.get("name") or item.get("title")})
                    return
            # Anime listed season by season: is there an aired sequel?
            if item["status"] == "completed" and seasons.is_anime_id(item["meta_id"]) and item.get("note") != "Next season added":
                for sq in await seasons.sequels(item["meta_id"]):
                    if sq["meta_id"] in all_ids:
                        continue
                    smeta = await brain.meta_for(addons, item["type"], sq["meta_id"])
                    name = (smeta or {}).get("name") or sq["name"] or "Next season"
                    changes.append({"add": True, "meta_id": sq["meta_id"], "type": item["type"], "title": name,
                                    "poster": (smeta or {}).get("poster"),
                                    "note": f"New season of {item.get('title') or 'a show you finished'}"})
                    changes.append({"meta_id": item["meta_id"], "note": "Next season added"})
                    all_ids.add(sq["meta_id"])

    await asyncio.gather(*(one(i) for i in series))
    if changes:
        await asyncio.to_thread(_apply_library_changes, user_id, changes)
    return [c for c in changes if c.get("add") or "status" in c]


@app.post("/library/recheck")
async def library_recheck(user: CurrentUser, force: bool = False):
    """Look for new seasons of completed shows now (at most every 10 minutes)."""
    last = _last_recheck.get(user.id, 0)
    if not force and time.monotonic() - last < 600:
        return {"changes": [], "skipped": True}
    _last_recheck[user.id] = time.monotonic()
    return {"changes": await recheck_library(user.id)}


@app.put("/library/{meta_id}")
def add_to_library(meta_id: str, body: LibraryIn, user: CurrentUser, db: Session = Depends(get_db)):
    item = db.scalars(
        select(LibraryItem).where(LibraryItem.user_id == user.id, LibraryItem.meta_id == meta_id)
    ).first() or LibraryItem(user_id=user.id, meta_id=meta_id, added_at=utcnow())
    item.type, item.title, item.poster = body.type, body.title, body.poster
    if not item.status:
        item.status = "watching"
    db.add(item)
    db.commit()
    return {"status": "saved", "meta_id": meta_id}


@app.delete("/library/{meta_id}")
def remove_from_library(meta_id: str, user: CurrentUser, db: Session = Depends(get_db)):
    db.execute(delete(LibraryItem).where(LibraryItem.user_id == user.id, LibraryItem.meta_id == meta_id))
    db.commit()
    return {"status": "deleted"}


# ---------- your own lists ----------

ListKind = Literal["all", "movies", "shows", "anime"]
ListName = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=80)]
Short = Annotated[str, StringConstraints(max_length=64)]


# TV channels live in channels.py / channels_api.py.
channels.hooks.settings = _profile_settings
channels.hooks.hidden = _hidden_services
channels.hooks.tmdb_key = _tmdb_key_of
app.include_router(channels_api.router(current_user))


class AnimeIds(BaseModel):
    mal: int | None = None
    anilist: int | None = None
    title: str | None = Field(None, max_length=512)


class ListItemIn(BaseModel):
    """A title, as Browse and category search give it."""
    id: str = Field(..., min_length=1, max_length=64)
    type: MediaType
    name: str = Field("", max_length=512)
    poster: str | None = Field(None, max_length=1024)
    year: str = Field("", max_length=16)
    genres: list[Short] = Field(default_factory=list, max_length=30)
    aliases: list[Short] = Field(default_factory=list, max_length=12)
    anime: AnimeIds | None = None
    kind: Literal["movies", "shows", "anime"] | None = None


class ListIn(BaseModel):
    name: ListName
    query: str = Field("", max_length=100)
    kind: ListKind = "all"
    auto: bool = False
    pinned: bool = False
    items: list[ListItemIn] = Field(default_factory=list, max_length=lists.MAX_ITEMS)
    # Matches you took out before saving: they don't come back by themselves.
    skip: list[ListItemIn] = Field(default_factory=list, max_length=lists.MAX_ITEMS)


class ListPatch(BaseModel):
    name: ListName | None = None
    auto: bool | None = None
    pinned: bool | None = None


class ListItemsIn(BaseModel):
    items: list[ListItemIn] = Field(..., min_length=1, max_length=lists.MAX_ITEMS)


def _my_list(db: Session, user: User, list_id: int) -> CustomList:
    lst = db.get(CustomList, list_id)
    if lst is None or lst.user_id != user.id:
        raise HTTPException(404, "That list was deleted")
    return lst


def _kids_ok(user: User) -> str:
    return (user.kids_level or "young") if user.kids else ""


@app.get("/categories")
async def find_category(user: CurrentUser, q: str = Query("", max_length=200), kind: ListKind = "all"):
    """Titles for a typed category ("time travel anime"): {"movies", "shows",
    "anime", "matched": words used, "missed": words nobody knew, "problem"}."""
    try:
        return await categories.find(await _tmdb_key(user), q, kind)
    except PermissionError as e:
        raise HTTPException(409, str(e)) from e
    except Exception as e:  # noqa: BLE001
        raise HTTPException(502, f"Couldn't look that up ({type(e).__name__})") from e


@app.get("/lists")
def get_lists(user: CurrentUser, has: str = Query("", max_length=64), db: Session = Depends(get_db)):
    """This profile's lists, newest change first. has=<title id> also says
    which of them that title is on ("has": true)."""
    out = []
    for lst in db.scalars(select(CustomList).where(CustomList.user_id == user.id)
                          .order_by(CustomList.updated_at.desc(), CustomList.id.desc())):
        rows = lists.rows_of(db, lst.id)
        d = lists.list_out(lst, rows)
        if has:
            d["has"] = any(has in lists.ids_of(lists.item_out(r)) for r in rows)
        out.append(d)
    return out


@app.post("/lists")
def create_list(body: ListIn, user: CurrentUser, db: Session = Depends(get_db)):
    if lists.how_many(db, user.id) >= lists.MAX_LISTS:
        raise HTTPException(409, f"You already have {lists.MAX_LISTS} lists. Delete one first")
    query = " ".join(body.query.split())
    lst = CustomList(user_id=user.id, name=body.name, query=query, kind=body.kind, auto=body.auto and bool(query),
                     pinned=body.pinned, checked_at=utcnow() if query else None)
    db.add(lst)
    db.flush()
    lists.put_items(db, lst, [i.model_dump(exclude_none=True) for i in body.items], front=False, kids_ok=_kids_ok(user))
    lists.put_items(db, lst, [i.model_dump(exclude_none=True) for i in body.skip], front=False, removed=True)
    db.commit()
    return lists.list_out(lst, lists.rows_of(db, lst.id))


@app.get("/lists/{list_id}")
def get_list(list_id: int, user: CurrentUser, db: Session = Depends(get_db)):
    """One list with its titles, in order."""
    lst = _my_list(db, user, list_id)
    rows = lists.rows_of(db, lst.id)
    return {**lists.list_out(lst, rows), "items": [lists.item_out(r) for r in rows]}


@app.patch("/lists/{list_id}")
def update_list(list_id: int, body: ListPatch, user: CurrentUser, db: Session = Depends(get_db)):
    """Rename, pin to Home, or have it take in new matches by itself."""
    lst = _my_list(db, user, list_id)
    if body.name is not None:
        lst.name = body.name
    if body.pinned is not None:
        lst.pinned = body.pinned
    if body.auto is not None:
        if body.auto and not lst.query:
            raise HTTPException(409, "Only a list made from a category can add new matches")
        lst.auto = body.auto
    db.commit()
    return lists.list_out(lst, lists.rows_of(db, lst.id))


@app.delete("/lists/{list_id}")
def delete_list(list_id: int, user: CurrentUser, db: Session = Depends(get_db)):
    lst = _my_list(db, user, list_id)
    db.execute(delete(CustomListItem).where(CustomListItem.list_id == lst.id))
    db.execute(delete(CustomList).where(CustomList.id == lst.id))
    db.commit()
    return {"status": "deleted"}


@app.post("/lists/{list_id}/items")
def add_to_list(list_id: int, body: ListItemsIn, user: CurrentUser, db: Session = Depends(get_db)):
    """Add titles at the front (ones already on it are skipped)."""
    lst = _my_list(db, user, list_id)
    added = lists.put_items(db, lst, [i.model_dump(exclude_none=True) for i in body.items], front=True,
                            kids_ok=_kids_ok(user), revive=True)
    db.commit()
    return {"added": added, **lists.list_out(lst, lists.rows_of(db, lst.id))}


@app.delete("/lists/{list_id}/items/{meta_id}")
def remove_from_list(list_id: int, meta_id: str, user: CurrentUser, db: Session = Depends(get_db)):
    """Take a title off (by any of its ids). It won't be added back by itself."""
    lst = _my_list(db, user, list_id)
    for row in lists.rows_of(db, lst.id):
        if meta_id in lists.ids_of(lists.item_out(row)):
            row.removed = True
            lst.updated_at = utcnow()
    db.commit()
    return {"status": "deleted"}


@app.post("/lists/{list_id}/check")
async def check_list(list_id: int, user: CurrentUser):
    """Look for new matches now: {"added": how many}."""
    def query() -> str:
        with SessionLocal() as db:
            return _my_list(db, user, list_id).query

    if not await asyncio.to_thread(query):
        raise HTTPException(409, "Only a list made from a category can add new matches")
    try:
        return {"added": await lists.check(await _tmdb_key(user), list_id)}
    except PermissionError as e:
        raise HTTPException(409, str(e)) from e
    except Exception as e:  # noqa: BLE001
        raise HTTPException(502, f"Couldn't look for new matches ({type(e).__name__})") from e


# ---------- people: profiles and logins ----------

class UserIn(BaseModel):
    name: str = Field(..., min_length=1, max_length=64)


def user_out(u: User) -> dict:
    return {
        "id": u.id,
        "name": u.name,
        "is_admin": u.is_admin,
        "is_owner": u.id == OWNER_ID,
        "created_at": u.created_at,
        "last_seen": u.last_seen,
        "has_pin": bool(u.pin_hash),
        "kids": bool(u.kids),
        "kids_level": u.kids_level or "young",
        "has_friend_key": bool(u.token_hash),
        "is_friend": bool(u.friend),
        "uncached": bool(u.friend and u.uncached),
        "invite_pending": bool(u.invite_hash and u.invite_expires and _aware(u.invite_expires) > utcnow()),
    }





class UserPatch(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=64)
    kids: bool | None = None
    kids_level: Literal["young", "older"] | None = None
    # A friend's profile (out of "Who's watching?") or one of the home's.
    friend: bool | None = None
    # A friend's profile may see uncached streams (main profile only).
    uncached: bool | None = None
    # Making a kids profile a normal one again needs the main profile's PIN
    # (when it has one), so kids can't do it themselves.
    main_pin: str | None = Field(default=None, max_length=8)


class PinIn(BaseModel):
    pin: str | None = Field(default=None, pattern=r"^\d{4,8}$")  # None removes the PIN
    current_pin: str | None = Field(default=None, max_length=8)


class UnlockIn(BaseModel):
    pin: str = Field(max_length=8)


@app.get("/me")
def me(user: CurrentUser):
    """Who this login belongs to."""
    return user_out(user)


@app.patch("/me")
def rename_me(body: UserIn, user: CurrentUser, db: Session = Depends(get_db)):
    user.name = body.name.strip()
    db.commit()
    return user_out(user)


@app.get("/users")
def list_users(friend: LoginOnly, db: Session = Depends(get_db)):
    """All profiles (a friend key sees only its own)."""
    if friend is not None:
        u = db.get(User, friend)
        return [{**user_out(u), "is_friend_login": True, "public_url": public_url(db)}] if u else []
    return [user_out(u) for u in db.scalars(select(User).order_by(User.id))]


@app.post("/users")
def create_user(body: UserIn, me: CurrentUser, db: Session = Depends(get_db)):
    """Add a profile."""
    not_friend(me)
    u = User(name=body.name.strip())
    db.add(u)
    db.commit()
    return user_out(u)


@app.patch("/users/{user_id}")
def update_user(user_id: int, body: UserPatch, me: CurrentUser, db: Session = Depends(get_db)):
    """Rename a profile, or make it a kids profile (or not)."""
    not_friend(me)
    u = db.get(User, user_id)
    if not u:
        raise HTTPException(404, "No such person")
    if body.name is not None:
        u.name = body.name.strip()
    if body.kids is False and u.kids:
        main = db.get(User, OWNER_ID)
        if main and main.pin_hash and not (body.main_pin and _pin_ok(main, body.main_pin)):
            raise HTTPException(403, "Enter the main profile's PIN to turn off the kids profile")
    if body.kids is not None:
        u.kids = body.kids
    if body.kids_level is not None:
        u.kids_level = body.kids_level
    if body.friend is not None and u.id != OWNER_ID:
        u.friend = body.friend
    if body.uncached is not None:
        if me.id != OWNER_ID:
            raise HTTPException(403, "Only the main profile can change that")
        if u.id != OWNER_ID:
            u.uncached = body.uncached
    db.commit()
    return user_out(u)


def _too_many_wrong(user_id: int) -> bool:
    now = time.monotonic()
    recent = [t for t in _wrong_pins.get(user_id, []) if now - t < 300]
    _wrong_pins[user_id] = recent
    return len(recent) >= 5


@app.put("/users/{user_id}/pin")
def set_pin(user_id: int, body: PinIn, friend: LoginOnly, db: Session = Depends(get_db)):
    """Set, change or remove a profile's PIN (changing or removing needs the
    current one)."""
    if friend is not None and friend != user_id:
        raise HTTPException(403, "Only the server's owner can do that")
    u = db.get(User, user_id)
    if not u:
        raise HTTPException(404, "No such person")
    if u.pin_hash:
        if _too_many_wrong(u.id):
            raise HTTPException(429, "Too many wrong PINs. Try again in a few minutes")
        if not (body.current_pin and _pin_ok(u, body.current_pin)):
            _wrong_pins.setdefault(u.id, []).append(time.monotonic())
            raise HTTPException(403, "Wrong current PIN")
    u.pin_hash = _hash_pin(body.pin) if body.pin else None
    db.commit()
    out = user_out(u)
    if u.pin_hash:
        out["key"] = profile_key(u)
    return out


@app.post("/users/{user_id}/unlock")
def unlock(user_id: int, body: UnlockIn, friend: LoginOnly, db: Session = Depends(get_db)):
    """Check a profile's PIN; returns the key this device sends from now on."""
    if friend is not None and friend != user_id:
        raise HTTPException(403, "Only the server's owner can do that")
    u = db.get(User, user_id)
    if not u:
        raise HTTPException(404, "No such person")
    if not u.pin_hash:
        return {"key": None}
    if _too_many_wrong(u.id):
        raise HTTPException(429, "Too many wrong PINs. Try again in a few minutes")
    if not _pin_ok(u, body.pin):
        _wrong_pins.setdefault(u.id, []).append(time.monotonic())
        raise HTTPException(403, "Wrong PIN")
    _wrong_pins.pop(u.id, None)
    return {"key": profile_key(u)}


# ---------- inviting friends ----------
# The owner makes an invite for a profile; the friend's app trades the code
# (once, within a week) for a friend key that only opens that profile.

_INVITE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"  # no 0/O, 1/I/L
INVITE_DAYS = 7
_bad_joins: list[float] = []


def friend_key(u: User) -> str:
    raw = hmac.new(API_TOKEN.encode(), f"friend:{u.id}:{u.key_version or 0}".encode(), hashlib.sha256).digest()
    return FRIEND_PREFIX + base64.urlsafe_b64encode(raw).decode().rstrip("=")


def _new_code() -> str:
    raw = "".join(secrets.choice(_INVITE_ALPHABET) for _ in range(12))
    return f"{raw[:4]}-{raw[4:8]}-{raw[8:]}"


def _code_hash(code: str) -> str:
    return _sha("invite:" + re.sub(r"[^A-Z0-9]", "", code.upper()))


@app.post("/users/{user_id}/invite")
def make_invite(user_id: int, me: CurrentUser, db: Session = Depends(get_db)):
    """A new one-time invite code for a profile (replaces an unused one).
    Friends can make them for their own profile (for their other devices)."""
    if getattr(me, "is_friend", False) and me.id != user_id:
        not_friend(me)
    u = db.get(User, user_id)
    if not u:
        raise HTTPException(404, "No such person")
    if u.id == OWNER_ID:
        raise HTTPException(400, "Invites are for other profiles")
    code = _new_code()
    u.invite_hash, u.invite_expires = _code_hash(code), utcnow() + timedelta(days=INVITE_DAYS)
    u.friend = True
    db.commit()
    return {"code": code, "expires_at": u.invite_expires, "profile": user_out(u)}


@app.delete("/users/{user_id}/access")
def remove_access(user_id: int, me: CurrentUser, db: Session = Depends(get_db)):
    """Signs out a friend's devices and cancels any unused invite. Their
    profile, history and settings stay."""
    not_friend(me)
    u = db.get(User, user_id)
    if not u:
        raise HTTPException(404, "No such person")
    u.token_hash = u.invite_hash = u.invite_expires = None
    u.key_version = (u.key_version or 0) + 1
    db.commit()
    return user_out(u)


class JoinIn(BaseModel):
    code: Annotated[str, StringConstraints(min_length=6, max_length=40)]


@app.post("/join")
def join(body: JoinIn, db: Session = Depends(get_db)):
    """Trade an invite code for a friend key (no login needed: the code is it)."""
    now = time.monotonic()
    _bad_joins[:] = [t for t in _bad_joins if now - t < 600]
    if len(_bad_joins) >= 20:
        raise HTTPException(429, "Too many wrong codes. Try again in a few minutes")
    u = db.scalars(select(User).where(User.invite_hash == _code_hash(body.code))).first()
    if u is None or u.id == OWNER_ID or not u.invite_expires or _aware(u.invite_expires) <= utcnow():
        _bad_joins.append(now)
        raise HTTPException(404, "That invite doesn't work: it was already used, ran out, or was typed wrong. "
                                 "Ask for a new one")
    # The same key for every device of theirs (each joined with its own
    # invite), so adding a device never signs out the others.
    key = friend_key(u)
    u.token_hash, u.invite_hash, u.invite_expires = _sha(key), None, None
    db.commit()
    return {"token": key, "profile": user_out(u), "public_url": public_url(db)}


_JOIN_PAGE = """<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Join Stream Player</title>
<style>body{margin:0;background:#16131C;color:#F3E9D2;font:17px/1.55 system-ui,sans-serif}
main{max-width:620px;margin:0 auto;padding:48px 24px}h1{font-size:34px;margin:0 0 8px}
p{color:#D8CEB8}ol{padding-left:22px}li{margin:10px 0}a{color:#F2B33D}
code{display:block;margin:18px 0;padding:16px;border:1.5px solid #4A4257;border-radius:12px;
background:#201B28;font-size:16px;word-break:break-all;user-select:all}</style></head><body><main>
<h1>You're invited</h1><p>Someone shared their Stream Player server with you.</p><ol>
<li>Download Stream Player for
<a href="https://github.com/r1dik/STREMLIKE/releases/download/latest/StreamPlayer-Windows.zip">Windows</a>
or <a href="https://github.com/r1dik/STREMLIKE/releases/download/latest/StreamPlayer-Android.apk">Android / Fire TV</a>.</li>
<li>Open it, go to <b>Settings &rsaquo; Server</b> and choose <b>Join with an invite</b>.</li>
<li>Paste this invite link. It works once, for 7 days.</li></ol>
<code>__LINK__</code></main></body></html>"""


@app.get("/join/{code}", include_in_schema=False, response_class=HTMLResponse)
def join_page(code: str, request: Request, db: Session = Depends(get_db)):
    """What a friend sees if they open the invite link in a browser."""
    safe = re.sub(r"[^A-Za-z0-9-]", "", code)[:40]
    link = f"{public_url(db) or str(request.base_url).rstrip('/')}/join/{safe}"
    return HTMLResponse(_JOIN_PAGE.replace("__LINK__", link))


@app.delete("/users/{user_id}")
def delete_user(user_id: int, me: CurrentUser, db: Session = Depends(get_db)):
    """Remove someone's login and all their history, library and settings."""
    not_friend(me)
    if user_id == OWNER_ID:
        raise HTTPException(400, "The main profile can't be removed")
    db.execute(delete(CustomListItem).where(
        CustomListItem.list_id.in_(select(CustomList.id).where(CustomList.user_id == user_id))))
    theirs = select(Channel.id).where(Channel.user_id == user_id)
    for part in (ChannelSlot, ChannelShow):
        db.execute(delete(part).where(part.channel_id.in_(theirs)))
    for model in (Progress, LibraryItem, HistoryItem, SyncedSettings, CustomList, Channel):
        db.execute(delete(model).where(model.user_id == user_id))
    db.execute(delete(User).where(User.id == user_id))
    db.commit()
    return {"status": "deleted"}
