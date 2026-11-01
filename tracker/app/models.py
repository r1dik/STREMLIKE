from datetime import datetime, timezone

from sqlalchemy import DateTime, Float, Index, Integer, String, Text
from sqlalchemy.orm import Mapped, mapped_column

from .db import Base


def utcnow() -> datetime:
    return datetime.now(timezone.utc)


class Progress(Base):
    """In-progress playback, one row per video (movie or episode).

    video_id uses Stremio's format: "tt1234567" for a movie,
    "tt1234567:1:2" for season 1 episode 2 of a series.
    """

    __tablename__ = "progress"

    video_id: Mapped[str] = mapped_column(String(128), primary_key=True)
    meta_id: Mapped[str] = mapped_column(String(64), index=True)
    type: Mapped[str] = mapped_column(String(16))  # "movie" | "series"
    season: Mapped[int | None] = mapped_column(Integer, nullable=True)
    episode: Mapped[int | None] = mapped_column(Integer, nullable=True)
    position: Mapped[float] = mapped_column(Float)  # seconds
    duration: Mapped[float] = mapped_column(Float)  # seconds
    title: Mapped[str | None] = mapped_column(String(512), nullable=True)
    poster: Mapped[str | None] = mapped_column(String(1024), nullable=True)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow, index=True)


class LibraryItem(Base):
    """Titles saved to the library (movies or whole series)."""

    __tablename__ = "library"

    meta_id: Mapped[str] = mapped_column(String(64), primary_key=True)
    type: Mapped[str] = mapped_column(String(16))
    title: Mapped[str | None] = mapped_column(String(512), nullable=True)
    poster: Mapped[str | None] = mapped_column(String(1024), nullable=True)
    added_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class SkipSegment(Base):
    """Intro/outro times you marked yourself in the player.

    season=None means "every episode of this title"; a season number applies
    to that season. Used when the online skip databases have nothing.
    """

    __tablename__ = "skips"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    meta_id: Mapped[str] = mapped_column(String(64), index=True)
    season: Mapped[int | None] = mapped_column(Integer, nullable=True)
    kind: Mapped[str] = mapped_column(String(16))  # "intro" | "outro"
    start: Mapped[float] = mapped_column(Float)  # seconds
    end: Mapped[float | None] = mapped_column(Float, nullable=True)  # None = until end of video
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class SyncedSettings(Base):
    """App settings shared between your devices (one JSON blob per name)."""

    __tablename__ = "settings"

    name: Mapped[str] = mapped_column(String(64), primary_key=True)
    data: Mapped[str] = mapped_column(Text)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class HistoryItem(Base):
    """Finished plays. A video watched twice gets two rows."""

    __tablename__ = "history"
    __table_args__ = (Index("ix_history_meta_watched", "meta_id", "watched_at"),)

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    video_id: Mapped[str] = mapped_column(String(128), index=True)
    meta_id: Mapped[str] = mapped_column(String(64))
    type: Mapped[str] = mapped_column(String(16))
    season: Mapped[int | None] = mapped_column(Integer, nullable=True)
    episode: Mapped[int | None] = mapped_column(Integer, nullable=True)
    title: Mapped[str | None] = mapped_column(String(512), nullable=True)
    poster: Mapped[str | None] = mapped_column(String(1024), nullable=True)
    watched_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
