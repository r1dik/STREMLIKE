from datetime import datetime, timezone

from sqlalchemy import BigInteger, false, DateTime, Float, ForeignKey, Index, Integer, String, Text, UniqueConstraint, true
from sqlalchemy.orm import Mapped, mapped_column

from .db import Base


def utcnow() -> datetime:
    return datetime.now(timezone.utc)


OWNER_ID = 1  # the server owner: the API_TOKEN in .env logs in as this user


class User(Base):
    """A person with their own login, history, library and settings.

    User 1 is the owner (logs in with API_TOKEN from .env). Other profiles are
    used with that same login, or with a friend key (token_hash: its SHA-256)
    that only ever opens that one profile.
    """

    __tablename__ = "users"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    name: Mapped[str] = mapped_column(String(64))
    token_hash: Mapped[str | None] = mapped_column(String(64), unique=True, nullable=True)
    is_admin: Mapped[bool] = mapped_column(default=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    last_seen: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    # Optional 4-8 digit PIN ("salt$hash"); devices unlock once and keep a key.
    pin_hash: Mapped[str | None] = mapped_column(String(160), nullable=True)
    # Kids profile: only family-friendly titles. "young" or "older".
    kids: Mapped[bool] = mapped_column(default=False, server_default=false())
    kids_level: Mapped[str] = mapped_column(String(16), default="young", server_default="young")
    # A friend's profile (made or invited for someone outside the home): kept
    # out of the owner's "Who's watching?" and listed under Friends instead.
    friend: Mapped[bool] = mapped_column(default=False, server_default=false())
    # A friend's profile the owner lets see uncached streams too (they
    # download on the owner's debrid first). Off: cached streams only.
    uncached: Mapped[bool] = mapped_column(default=False, server_default=false())
    # Bumped by Remove access: every device's friend key for this profile
    # stops working, and the next invite makes a new one.
    key_version: Mapped[int] = mapped_column(Integer, default=0, server_default="0")
    # A friend's invite: SHA-256 of the one-time code, and when it runs out.
    invite_hash: Mapped[str | None] = mapped_column(String(64), nullable=True)
    invite_expires: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)


class Progress(Base):
    """In-progress playback, one row per person per video.

    video_id uses Stremio's format: "tt1234567" for a movie,
    "tt1234567:1:2" for season 1 episode 2 of a series.
    """

    __tablename__ = "user_progress"
    __table_args__ = (UniqueConstraint("user_id", "video_id", name="uq_user_progress_video"),)

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    user_id: Mapped[int] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    video_id: Mapped[str] = mapped_column(String(128))
    meta_id: Mapped[str] = mapped_column(String(64), index=True)
    type: Mapped[str] = mapped_column(String(16))
    season: Mapped[int | None] = mapped_column(Integer, nullable=True)
    episode: Mapped[int | None] = mapped_column(Integer, nullable=True)
    position: Mapped[float] = mapped_column(Float)  # seconds
    duration: Mapped[float] = mapped_column(Float)  # seconds
    title: Mapped[str | None] = mapped_column(String(512), nullable=True)
    poster: Mapped[str | None] = mapped_column(String(1024), nullable=True)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow, index=True)


class LibraryItem(Base):
    """Titles a person saved to their library (movies or whole series)."""

    __tablename__ = "user_library"
    __table_args__ = (UniqueConstraint("user_id", "meta_id", name="uq_user_library_meta"),)

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    user_id: Mapped[int] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    meta_id: Mapped[str] = mapped_column(String(64))
    type: Mapped[str] = mapped_column(String(16))
    title: Mapped[str | None] = mapped_column(String(512), nullable=True)
    poster: Mapped[str | None] = mapped_column(String(1024), nullable=True)
    added_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    # "watching" or "completed" (kept, but out of the main list until a new
    # season brings it back).
    status: Mapped[str] = mapped_column(String(16), default="watching", server_default="watching")
    completed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    returned_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    note: Mapped[str | None] = mapped_column(String(256), nullable=True)


class CustomList(Base):
    """A person's own list of titles, by hand or from a typed category."""

    __tablename__ = "custom_lists"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    user_id: Mapped[int] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    name: Mapped[str] = mapped_column(String(80))
    # The category it came from ("heist shows"); "" for a list made by hand.
    query: Mapped[str] = mapped_column(String(100), default="", server_default="")
    kind: Mapped[str] = mapped_column(String(16), default="all", server_default="all")  # all / movies / shows / anime
    # Takes in new matches by itself, once a day.
    auto: Mapped[bool] = mapped_column(default=False, server_default=false())
    pinned: Mapped[bool] = mapped_column(default=False, server_default=false())  # a row on Home
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    checked_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)


class CustomListItem(Base):
    """One title on a list. Taken-off titles stay as "removed", so a list
    that fills itself doesn't bring them back."""

    __tablename__ = "custom_list_items"
    __table_args__ = (UniqueConstraint("list_id", "meta_id", name="uq_custom_list_items_meta"),)

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    list_id: Mapped[int] = mapped_column(ForeignKey("custom_lists.id", ondelete="CASCADE"), index=True)
    meta_id: Mapped[str] = mapped_column(String(64))
    type: Mapped[str] = mapped_column(String(16))
    data: Mapped[str] = mapped_column(Text, default="{}")  # name, poster, year, genres, other ids (JSON)
    pos: Mapped[int] = mapped_column(Integer, default=0)
    # Added from a kids profile of this level ("young" / "older"), which only
    # sees titles that are fine for it.
    kids_ok: Mapped[str] = mapped_column(String(16), default="", server_default="")
    removed: Mapped[bool] = mapped_column(default=False, server_default=false())
    added_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class Channel(Base):
    """A TV channel of your own: a set of shows and a schedule that runs on
    its own clock, one episode of each in turn (see channels.py)."""

    __tablename__ = "channels"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    user_id: Mapped[int] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    name: Mapped[str] = mapped_column(String(80))
    preset: Mapped[str] = mapped_column(String(32), default="")  # "toonami", or "" for your own
    query: Mapped[str] = mapped_column(String(100), default="")  # the category it was typed from
    list_id: Mapped[int | None] = mapped_column(Integer, nullable=True)  # follows this list of yours
    # Anime only airs when a stream says it has your audio language.
    my_audio: Mapped[bool] = mapped_column(default=True, server_default=true())
    tz: Mapped[int] = mapped_column(Integer, default=0)  # minutes from UTC where you watch
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class ChannelShow(Base):
    """One show (or movie) on a channel, and where it's up to there."""

    __tablename__ = "channel_shows"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    channel_id: Mapped[int] = mapped_column(ForeignKey("channels.id", ondelete="CASCADE"), index=True)
    key: Mapped[str] = mapped_column(String(64))  # the id it was added with
    name: Mapped[str] = mapped_column(String(512), default="")
    poster: Mapped[str | None] = mapped_column(String(1024), nullable=True)
    movie: Mapped[bool] = mapped_column(default=False)
    anime: Mapped[bool] = mapped_column(default=False)
    sources: Mapped[str] = mapped_column(Text, default="[]")  # ids to try, in order (JSON)
    source: Mapped[int] = mapped_column(Integer, default=0)  # the one in use
    episodes: Mapped[str] = mapped_column(Text, default="[]")  # its episodes, in order (JSON)
    loaded_at: Mapped[int] = mapped_column(BigInteger, default=0)
    pos: Mapped[int] = mapped_column(Integer, default=0)
    next_ep: Mapped[int] = mapped_column(Integer, default=0)  # index into episodes
    removed: Mapped[bool] = mapped_column(default=False)
    # "new" (not looked up yet), "ok", "missing" (your addons don't know it)
    # or "none" (no stream that's ready to play)
    status: Mapped[str] = mapped_column(String(16), default="new")
    checked_at: Mapped[int] = mapped_column(BigInteger, default=0)


class ChannelSlot(Base):
    """One programme on a channel's schedule. Times are unix seconds."""

    __tablename__ = "channel_slots"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    channel_id: Mapped[int] = mapped_column(ForeignKey("channels.id", ondelete="CASCADE"), index=True)
    show_id: Mapped[int] = mapped_column(Integer)
    starts: Mapped[int] = mapped_column(BigInteger, index=True)
    ends: Mapped[int] = mapped_column(BigInteger)
    day: Mapped[int] = mapped_column(Integer)  # the broadcast day, and its place in it
    idx: Mapped[int] = mapped_column(Integer)
    ep: Mapped[int] = mapped_column(Integer)  # index into the show's episodes
    data: Mapped[str] = mapped_column(Text, default="{}")  # what's shown and played (JSON)
    timed: Mapped[bool] = mapped_column(default=False)  # the real length is known


class SkipSegment(Base):
    """Intro/outro times marked in the player. Shared by everyone.

    season=None means "every episode of this title"; a season number applies
    to that season. With an episode number it's for that one episode (recaps
    and cold opens make the intro move around from episode to episode).
    """

    __tablename__ = "skips"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    meta_id: Mapped[str] = mapped_column(String(64), index=True)
    season: Mapped[int | None] = mapped_column(Integer, nullable=True)
    episode: Mapped[int | None] = mapped_column(Integer, nullable=True)
    kind: Mapped[str] = mapped_column(String(16))  # "intro" | "outro"
    start: Mapped[float] = mapped_column(Float)  # seconds
    end: Mapped[float | None] = mapped_column(Float, nullable=True)  # None = until end of video
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class SyncedSettings(Base):
    """A person's app settings, shared between their devices."""

    __tablename__ = "user_settings"
    __table_args__ = (UniqueConstraint("user_id", "name", name="uq_user_settings_name"),)

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    user_id: Mapped[int] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    name: Mapped[str] = mapped_column(String(64))
    data: Mapped[str] = mapped_column(Text)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class HistoryItem(Base):
    """Finished plays. A video watched twice gets two rows."""

    __tablename__ = "user_history"
    __table_args__ = (Index("ix_user_history_user_meta_watched", "user_id", "meta_id", "watched_at"),)

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    user_id: Mapped[int] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    video_id: Mapped[str] = mapped_column(String(128), index=True)
    meta_id: Mapped[str] = mapped_column(String(64))
    type: Mapped[str] = mapped_column(String(16))
    season: Mapped[int | None] = mapped_column(Integer, nullable=True)
    episode: Mapped[int | None] = mapped_column(Integer, nullable=True)
    title: Mapped[str | None] = mapped_column(String(512), nullable=True)
    poster: Mapped[str | None] = mapped_column(String(1024), nullable=True)
    watched_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    # Length in seconds when known (for stats); older rows are estimated.
    duration: Mapped[float | None] = mapped_column(Float, nullable=True)


class RatingCache(Base):
    """IMDb / Rotten Tomatoes / AniList scores for posters, saved so the free
    daily limits go a long way. Shared by every profile."""

    __tablename__ = "ratings"

    meta_id: Mapped[str] = mapped_column(String(64), primary_key=True)
    imdb: Mapped[str | None] = mapped_column(String(8), nullable=True)  # "7.8"
    rt: Mapped[int | None] = mapped_column(Integer, nullable=True)  # 91 (percent)
    anilist: Mapped[int | None] = mapped_column(Integer, nullable=True)  # 82 (percent), anime
    source: Mapped[str | None] = mapped_column(String(16), nullable=True)  # "omdb" | "mdblist" | "none"
    fetched_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class IdMap(Base):
    """TMDB id -> IMDb id, for the Browse catalogs (they never change)."""

    __tablename__ = "id_map"

    key: Mapped[str] = mapped_column(String(32), primary_key=True)  # "movie:603" / "tv:1399"
    imdb: Mapped[str | None] = mapped_column(String(16), nullable=True)


class ProblemReport(Base):
    """"Send a problem report" from the app: its log plus the server's."""

    __tablename__ = "problem_reports"

    id: Mapped[int] = mapped_column(Integer, primary_key=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    profile_id: Mapped[int | None] = mapped_column(Integer, nullable=True)
    device: Mapped[str] = mapped_column(String(200), default="")
    app_version: Mapped[str] = mapped_column(String(60), default="")
    note: Mapped[str] = mapped_column(Text, default="")
    app_log: Mapped[str] = mapped_column(Text, default="")
    server_log: Mapped[str] = mapped_column(Text, default="")
