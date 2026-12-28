"""The /channels part of the server's API (see channels.py)."""

import asyncio
import time
from typing import Annotated, Any

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel, Field, StringConstraints
from sqlalchemy import delete, func, select

from . import channels
from .db import SessionLocal
from .models import Channel, ChannelShow, ChannelSlot, CustomList

Name = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=80)]
# Minutes from UTC where the viewer is, so the line-up starts at 4 PM there.
Tz = Annotated[int | None, Query(ge=-14 * 60, le=14 * 60)]


class ChannelIn(BaseModel):
    """One of: preset "toonami", one of your lists, or a typed category."""
    name: Name
    preset: str = Field("", pattern="^(toonami)?$")
    list_id: int | None = None
    query: str = Field("", max_length=100)
    tz: int = Field(0, ge=-14 * 60, le=14 * 60)


class ChannelPatch(BaseModel):
    name: Name | None = None
    my_audio: bool | None = None


class LengthIn(BaseModel):
    seconds: float = Field(gt=0, le=24 * 3600)


def router(current_user: Any) -> APIRouter:
    api = APIRouter(prefix="/channels")

    def viewer(user: Any = Depends(current_user)) -> Any:
        # Channels aren't filtered for children.
        if user.kids:
            raise HTTPException(403, "TV channels aren't available on a kids profile")
        return user

    def mine(channel_id: int, user: Any = Depends(viewer)) -> int:
        with SessionLocal() as db:
            ch = db.get(Channel, channel_id)
            if ch is None or ch.user_id != user.id:
                raise HTTPException(404, "That channel was deleted")
        return channel_id

    def look(channel_id: int, tz: int | None, what: Any) -> tuple[Any, bool]:
        """A look at a channel, brought up to date first; and whether it has
        new shows to get ready."""
        def go(db: Any, ch: Channel) -> tuple[Any, bool]:
            if tz is not None:
                ch.tz = tz
            fresh = channels.follow_list(db, ch)
            return what(db, ch, channels.now_s()), fresh
        out = channels._change(channel_id, go)
        if out is None:
            raise HTTPException(404, "That channel was deleted")
        return out

    @api.get("")
    async def all_channels(user: Any = Depends(viewer), tz: Tz = None):
        """Your channels, each with its schedule for the next 24 hours."""
        def read() -> list[int]:
            with SessionLocal() as db:
                return list(db.scalars(select(Channel.id).where(Channel.user_id == user.id).order_by(Channel.id)))
        out = []
        for i in await asyncio.to_thread(read):
            ch, fresh = await asyncio.to_thread(look, i, tz, channels.summary)
            if fresh:
                channels.start_work(i)
            out.append(ch)
        return {"channels": out, "now": time.time()}

    @api.post("")
    async def make_channel(body: ChannelIn, user: Any = Depends(viewer)):
        problem = None
        if body.preset:
            shows = channels.toonami_shows()
        elif body.list_id is not None:
            shows = []
        elif len(body.query.strip()) >= 2:
            try:
                shows, problem = await channels.from_category(user.id, body.query)
            except PermissionError as e:
                raise HTTPException(409, str(e)) from e
            except Exception as e:  # noqa: BLE001
                raise HTTPException(502, f"Couldn't look that up ({type(e).__name__})") from e
            if not shows:
                raise HTTPException(409, problem or "Nothing matches that. Try fewer or simpler words")
        else:
            raise HTTPException(422, "Pick a list, or type a category")

        def make() -> int:
            with channels._lock, SessionLocal() as db:
                if (db.scalar(select(func.count()).select_from(Channel).where(Channel.user_id == user.id)) or 0) >= channels.MAX_CHANNELS:
                    raise HTTPException(409, f"You already have {channels.MAX_CHANNELS} channels. Delete one first")
                if body.list_id is not None:
                    lst = db.get(CustomList, body.list_id)
                    if lst is None or lst.user_id != user.id:
                        raise HTTPException(404, "That list was deleted")
                ch = Channel(user_id=user.id, name=body.name, preset=body.preset, query=" ".join(body.query.split()),
                             list_id=body.list_id, tz=body.tz)
                db.add(ch)
                db.flush()
                channels.add_shows(db, ch, shows)
                channels.follow_list(db, ch)
                db.commit()
                return ch.id
        channel_id = await asyncio.to_thread(make)
        channels.start_work(channel_id)
        out, _ = await asyncio.to_thread(look, channel_id, None, channels.summary)
        return {**out, "problem": problem}

    @api.get("/{channel_id}")
    async def one_channel(channel_id: int = Depends(mine), tz: Tz = None):
        """One channel: its schedule for the next 24 hours, and its shows."""
        out, fresh = await asyncio.to_thread(look, channel_id, tz, channels.details)
        if fresh:
            channels.start_work(channel_id)
        return {**out, "now": time.time()}

    @api.patch("/{channel_id}")
    async def change_channel(body: ChannelPatch, channel_id: int = Depends(mine)):
        def go(db: Any, ch: Channel, now: int) -> dict:
            if body.name is not None:
                ch.name = body.name
            if body.my_audio is not None and body.my_audio != ch.my_audio:
                ch.my_audio = body.my_audio
                # What counts as playable changed: look at every show again.
                for s in db.scalars(select(ChannelShow).where(ChannelShow.channel_id == ch.id, ChannelShow.loaded_at > 0,
                                                              ChannelShow.status != "missing")):
                    s.checked_at, s.status = 0, "new"
                db.flush()
                channels.replan(db, ch, now)
            return channels.summary(db, ch, now)
        out, _ = await asyncio.to_thread(look, channel_id, None, go)
        channels.start_work(channel_id)
        return out

    @api.delete("/{channel_id}")
    def delete_channel(channel_id: int = Depends(mine)):
        with channels._lock, SessionLocal() as db:
            db.execute(delete(ChannelSlot).where(ChannelSlot.channel_id == channel_id))
            db.execute(delete(ChannelShow).where(ChannelShow.channel_id == channel_id))
            db.execute(delete(Channel).where(Channel.id == channel_id))
            db.commit()
        return {"status": "deleted"}

    def set_removed(channel_id: int, show_id: int, removed: bool) -> dict:
        def go(db: Any, ch: Channel, now: int) -> dict:
            show = db.get(ChannelShow, show_id)
            if show is None or show.channel_id != ch.id:
                raise HTTPException(404, "That show isn't on this channel")
            if show.removed != removed:
                show.removed = removed
                db.flush()
                channels.replan(db, ch, now)
            return channels.details(db, ch, now)
        return look(channel_id, None, go)[0]

    @api.delete("/{channel_id}/shows/{show_id}")
    def take_off(show_id: int, channel_id: int = Depends(mine)):
        """Take a show off the channel. What's on now plays to its end."""
        return set_removed(channel_id, show_id, True)

    @api.post("/{channel_id}/shows/{show_id}")
    async def put_back(show_id: int, channel_id: int = Depends(mine)):
        out = await asyncio.to_thread(set_removed, channel_id, show_id, False)
        channels.start_work(channel_id)  # it may never have been looked up
        return out

    @api.get("/{channel_id}/tune")
    async def tune(
        channel_id: int = Depends(mine),
        max_height: Annotated[int, Query(ge=240, le=4320)] = 1080,
        truehd: bool = False,
        after: int | None = None,
        failed: int | None = None,
    ):
        """What to play on this channel: {"slot", "next", "now", "streams":
        [{"addon", "stream"}], "problem"}. after=<slot id>: the programme
        following that one. failed=<slot id>: it wouldn't play, so put
        something else in its place."""
        out = await channels.tune(channel_id, height=max_height, truehd=truehd, after_id=after, failed_id=failed)
        if out is None:
            raise HTTPException(409, "Nothing is on this channel yet")
        return out

    @api.post("/{channel_id}/slots/{slot_id}/length")
    def real_length(slot_id: int, body: LengthIn, channel_id: int = Depends(mine)):
        """How long the video really is, so what follows starts on time."""
        def go(db: Any, ch: Channel) -> dict | None:
            slot = db.get(ChannelSlot, slot_id)
            if slot is None or slot.channel_id != ch.id:
                return None
            channels.set_length(db, slot, body.seconds, channels.now_s())
            return channels.slot_out(slot)
        out = channels._change(channel_id, go)
        if out is None:
            raise HTTPException(404, "That programme isn't on the schedule any more")
        return out

    return api
