import json
import os
import secrets
from contextlib import asynccontextmanager
from typing import Annotated, Literal

from fastapi import Depends, FastAPI, HTTPException, Query, Security
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from pydantic import BaseModel, Field, StringConstraints
from sqlalchemy import delete, func, select
from sqlalchemy.orm import Session

from .db import Base, engine, get_db
from .models import HistoryItem, LibraryItem, Progress, SkipSegment, SyncedSettings, utcnow

API_TOKEN = os.environ.get("API_TOKEN", "")
# Fraction of the runtime after which a play counts as finished (credits etc.)
WATCHED_THRESHOLD = float(os.environ.get("WATCHED_THRESHOLD", "0.90"))
# Below this many seconds, a play isn't worth showing in Continue Watching
MIN_RESUME_SECONDS = float(os.environ.get("MIN_RESUME_SECONDS", "60"))

if len(API_TOKEN) < 16 or API_TOKEN.startswith("change"):
    raise RuntimeError("Set API_TOKEN to a long random value (e.g. `openssl rand -hex 32`).")


@asynccontextmanager
async def lifespan(_: FastAPI):
    Base.metadata.create_all(engine)
    yield


app = FastAPI(title="Media Tracker", version="1.0.0", lifespan=lifespan)
bearer = HTTPBearer(auto_error=False)


def require_token(creds: HTTPAuthorizationCredentials | None = Security(bearer)) -> None:
    if creds is None or not secrets.compare_digest(creds.credentials, API_TOKEN):
        raise HTTPException(status_code=401, detail="Invalid or missing token")


Auth = Depends(require_token)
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
        return ":".join(parts[:-2]), int(parts[-2]), int(parts[-1])
    return video_id, None, None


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


def record_watched(db: Session, ref: VideoRef) -> HistoryItem:
    meta_id, season, episode = ref.resolved()
    item = HistoryItem(
        video_id=ref.video_id, meta_id=meta_id, type=ref.type,
        season=season, episode=episode, title=ref.title, poster=ref.poster,
    )
    db.add(item)
    db.execute(delete(Progress).where(Progress.video_id == ref.video_id))
    return item


# ---------- routes ----------

@app.get("/health")
def health():
    return {"ok": True}


@app.put("/progress", dependencies=[Auth])
def save_progress(body: ProgressIn, db: Session = Depends(get_db)):
    """Call every ~15s while playing and on pause/stop.

    Past WATCHED_THRESHOLD the play is moved to history automatically.
    """
    if body.position / body.duration >= WATCHED_THRESHOLD:
        item = record_watched(db, body)
        db.commit()
        return {"status": "watched", "history": history_out(item)}

    meta_id, season, episode = body.resolved()
    p = db.get(Progress, body.video_id) or Progress(video_id=body.video_id)
    p.meta_id, p.type, p.season, p.episode = meta_id, body.type, season, episode
    p.position, p.duration, p.updated_at = body.position, body.duration, utcnow()
    p.title = body.title or p.title
    p.poster = body.poster or p.poster
    db.merge(p)
    db.commit()
    return {"status": "saved", "progress": progress_out(p)}


@app.get("/progress", dependencies=[Auth])
def list_progress(meta_id: str, db: Session = Depends(get_db)):
    """Every in-progress video for one title (for episode progress bars)."""
    rows = db.scalars(select(Progress).where(Progress.meta_id == meta_id)).all()
    return [progress_out(p) for p in rows]


@app.get("/progress/{video_id}", dependencies=[Auth])
def get_progress(video_id: str, db: Session = Depends(get_db)):
    """Resume position for one video (404 if none)."""
    p = db.get(Progress, video_id)
    if not p:
        raise HTTPException(404, "No progress for this video")
    return progress_out(p)


@app.delete("/progress/{video_id}", dependencies=[Auth])
def clear_progress(video_id: str, db: Session = Depends(get_db)):
    """Remove an item from Continue Watching without marking it watched."""
    db.execute(delete(Progress).where(Progress.video_id == video_id))
    db.commit()
    return {"status": "deleted"}


@app.get("/continue-watching", dependencies=[Auth])
def continue_watching(limit: int = Query(20, ge=1, le=100), db: Session = Depends(get_db)):
    """In-progress items, newest first, one entry per movie/series."""
    rows = db.scalars(
        select(Progress)
        .where(Progress.position >= MIN_RESUME_SECONDS)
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


@app.post("/history", dependencies=[Auth])
def mark_watched(body: VideoRef, db: Session = Depends(get_db)):
    """Manually mark a movie or episode as watched."""
    item = record_watched(db, body)
    db.commit()
    return history_out(item)


@app.get("/history", dependencies=[Auth])
def get_history(
    meta_id: str | None = None,
    limit: int = Query(50, ge=1, le=500),
    db: Session = Depends(get_db),
):
    q = select(HistoryItem).order_by(HistoryItem.watched_at.desc()).limit(limit)
    if meta_id:
        q = q.where(HistoryItem.meta_id == meta_id)
    return [history_out(h) for h in db.scalars(q)]


@app.delete("/history/{history_id}", dependencies=[Auth])
def delete_history(history_id: int, db: Session = Depends(get_db)):
    db.execute(delete(HistoryItem).where(HistoryItem.id == history_id))
    db.commit()
    return {"status": "deleted"}


@app.delete("/watched/{video_id}", dependencies=[Auth])
def mark_unwatched(video_id: str, db: Session = Depends(get_db)):
    """Remove every history entry for a video (the 'mark unwatched' button)."""
    db.execute(delete(HistoryItem).where(HistoryItem.video_id == video_id))
    db.commit()
    return {"status": "deleted"}


@app.get("/watched/{meta_id}", dependencies=[Auth])
def watched_videos(meta_id: str, db: Session = Depends(get_db)):
    """Video ids watched for a title — use for episode checkmarks."""
    ids = db.scalars(
        select(HistoryItem.video_id).where(HistoryItem.meta_id == meta_id).distinct()
    ).all()
    return {"meta_id": meta_id, "watched": sorted(ids)}


@app.get("/next-up", dependencies=[Auth])
def next_up(limit: int = Query(20, ge=1, le=100), db: Session = Depends(get_db)):
    """Series you're working through, newest activity first.

    Returns the furthest episode finished for each series. The app looks up
    the episode after it in the series' meta (from AIOMetadata), since only
    the metadata addon knows season lengths and special-episode numbering.
    """
    last_activity = (
        select(HistoryItem.meta_id, func.max(HistoryItem.watched_at).label("last_at"))
        .where(HistoryItem.type != "movie")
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
            .where(HistoryItem.meta_id == meta_id, HistoryItem.season.is_not(None))
            .order_by(HistoryItem.season.desc(), HistoryItem.episode.desc())
            .limit(1)
        ).first()
        if not furthest:
            continue
        out.append({
            "meta_id": meta_id,
            "type": furthest.type,
            "title": furthest.title,
            "poster": furthest.poster,
            "last_season": furthest.season,
            "last_episode": furthest.episode,
            "last_watched_at": last_at,
        })
    return out


class SkipIn(BaseModel):
    kind: Literal["intro", "outro"]
    season: int | None = None
    start: float = Field(..., ge=0)
    end: float | None = Field(None, ge=0)


def skip_out(s: SkipSegment) -> dict:
    return {"id": s.id, "meta_id": s.meta_id, "season": s.season, "kind": s.kind, "start": s.start, "end": s.end}


@app.get("/skips/{meta_id}", dependencies=[Auth])
def get_skips(meta_id: str, season: int | None = None, db: Session = Depends(get_db)):
    """Your saved intro/outro times for a title.

    With ?season=N, a season-specific entry wins over a whole-title one.
    """
    rows = db.scalars(select(SkipSegment).where(SkipSegment.meta_id == meta_id)).all()
    best: dict[str, SkipSegment] = {}
    for s in rows:
        if s.season is not None and s.season != season:
            continue
        cur = best.get(s.kind)
        if cur is None or (cur.season is None and s.season is not None):
            best[s.kind] = s
    return {k: skip_out(v) for k, v in best.items()}


@app.put("/skips/{meta_id}", dependencies=[Auth])
def save_skip(meta_id: str, body: SkipIn, db: Session = Depends(get_db)):
    """Save (or replace) an intro/outro for a title or one season of it."""
    if body.end is not None and body.end <= body.start:
        raise HTTPException(422, "end must be after start")
    existing = db.scalars(
        select(SkipSegment).where(
            SkipSegment.meta_id == meta_id,
            SkipSegment.kind == body.kind,
            SkipSegment.season.is_(None) if body.season is None else SkipSegment.season == body.season,
        )
    ).first()
    s = existing or SkipSegment(meta_id=meta_id, kind=body.kind, season=body.season)
    s.start, s.end, s.updated_at = body.start, body.end, utcnow()
    db.add(s)
    db.commit()
    return skip_out(s)


@app.delete("/skips/{skip_id}", dependencies=[Auth])
def delete_skip(skip_id: int, db: Session = Depends(get_db)):
    db.execute(delete(SkipSegment).where(SkipSegment.id == skip_id))
    db.commit()
    return {"status": "deleted"}


class SettingsIn(BaseModel):
    data: dict


@app.get("/settings/{name}", dependencies=[Auth])
def get_settings(name: str, db: Session = Depends(get_db)):
    """Settings saved by one of your devices (404 if none yet)."""
    row = db.get(SyncedSettings, name)
    if not row:
        raise HTTPException(404, "No settings saved yet")
    return {"data": json.loads(row.data), "updated_at": row.updated_at}


@app.put("/settings/{name}", dependencies=[Auth])
def put_settings(name: str, body: SettingsIn, db: Session = Depends(get_db)):
    raw = json.dumps(body.data)
    if len(raw) > 2_000_000:
        raise HTTPException(413, "Settings too large")
    row = db.get(SyncedSettings, name) or SyncedSettings(name=name)
    row.data, row.updated_at = raw, utcnow()
    db.merge(row)
    db.commit()
    return {"status": "saved", "updated_at": row.updated_at}


@app.get("/library", dependencies=[Auth])
def get_library(type: MediaType | None = None, db: Session = Depends(get_db)):
    q = select(LibraryItem).order_by(LibraryItem.added_at.desc())
    if type:
        q = q.where(LibraryItem.type == type)
    return [
        {"meta_id": i.meta_id, "type": i.type, "title": i.title, "poster": i.poster, "added_at": i.added_at}
        for i in db.scalars(q)
    ]


@app.put("/library/{meta_id}", dependencies=[Auth])
def add_to_library(meta_id: str, body: LibraryIn, db: Session = Depends(get_db)):
    item = db.get(LibraryItem, meta_id) or LibraryItem(meta_id=meta_id, added_at=utcnow())
    item.type, item.title, item.poster = body.type, body.title, body.poster
    db.merge(item)
    db.commit()
    return {"status": "saved", "meta_id": meta_id}


@app.delete("/library/{meta_id}", dependencies=[Auth])
def remove_from_library(meta_id: str, db: Session = Depends(get_db)):
    db.execute(delete(LibraryItem).where(LibraryItem.meta_id == meta_id))
    db.commit()
    return {"status": "deleted"}
