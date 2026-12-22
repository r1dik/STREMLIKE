"""Your own lists: titles you picked, or a category that fills itself.

Each profile has its own. A list made from a category ("time travel anime")
can stay as it is, or take in new matches by itself once a day; titles taken
off it stay off.
"""

from __future__ import annotations

import json
from datetime import timedelta

from sqlalchemy import func, select
from sqlalchemy.orm import Session

from . import categories
from .db import SessionLocal
from .models import CustomList, CustomListItem, User, utcnow

MAX_LISTS = 100
MAX_ITEMS = 500
CHECK_EVERY = timedelta(hours=24)


def ids_of(item: dict) -> set[str]:
    """Every id a title goes by, so the same anime isn't added twice."""
    return {i for i in [item.get("id"), *(item.get("aliases") or [])] if i}


def _data(row: CustomListItem) -> dict:
    try:
        d = json.loads(row.data)
    except ValueError:
        d = {}
    return d if isinstance(d, dict) else {}


def item_out(row: CustomListItem) -> dict:
    return {**_data(row), "id": row.meta_id, "type": row.type, "kids_ok": row.kids_ok or None, "added_at": row.added_at}


def rows_of(db: Session, list_id: int, removed: bool = False) -> list[CustomListItem]:
    q = select(CustomListItem).where(CustomListItem.list_id == list_id)
    if not removed:
        q = q.where(CustomListItem.removed.is_(False))
    return list(db.scalars(q.order_by(CustomListItem.pos, CustomListItem.id)))


def list_out(lst: CustomList, rows: list[CustomListItem]) -> dict:
    return {
        "id": lst.id, "name": lst.name, "query": lst.query, "kind": lst.kind, "auto": lst.auto, "pinned": lst.pinned,
        "count": len(rows), "posters": [p for p in (_data(r).get("poster") for r in rows[:4]) if p],
        "created_at": lst.created_at, "updated_at": lst.updated_at, "checked_at": lst.checked_at,
    }


def put_items(db: Session, lst: CustomList, items: list[dict], *, front: bool, kids_ok: str = "",
              removed: bool = False, revive: bool = False) -> int:
    """Adds titles that aren't on the list yet; returns how many. A title
    that was taken off comes back only with [revive] (you added it yourself)."""
    rows = rows_of(db, lst.id, removed=True)
    known: dict[str, CustomListItem] = {}
    for row in rows:
        for i in {row.meta_id, *(_data(row).get("aliases") or [])}:
            known[i] = row
    count = sum(1 for r in rows if not r.removed)
    first = min((r.pos for r in rows), default=0)
    last = max((r.pos for r in rows), default=-1)
    fresh = []
    added = 0
    for item in items:
        row = next((known[i] for i in ids_of(item) if i in known), None)
        if row is not None:
            if row.removed and revive and not removed and count + added < MAX_ITEMS:
                row.removed, row.pos, row.added_at, row.kids_ok = False, first - 1, utcnow(), kids_ok
                first -= 1
                added += 1
            continue
        if not removed and count + added >= MAX_ITEMS:
            break
        data = {k: v for k, v in item.items() if k not in ("id", "type", "description", "background", "added_at", "kids_ok")}
        row = CustomListItem(list_id=lst.id, meta_id=item["id"], type=item["type"], data=json.dumps(data),
                             kids_ok=kids_ok, removed=removed, added_at=utcnow())
        fresh.append(row)
        for i in ids_of(item):
            known[i] = row
        if not removed:
            added += 1
    for n, row in enumerate(fresh):
        row.pos = first - len(fresh) + n if front else last + 1 + n
        db.add(row)
    if added:
        lst.updated_at = utcnow()
    db.flush()
    return added


def flat(found: dict, kind: str) -> list[dict]:
    return [i for k in categories.KINDS if kind in ("all", k) for i in found.get(k) or []]


async def check(tmdb_key: str, list_id: int) -> int:
    """New matches for one category list; returns how many were added."""
    with SessionLocal() as db:
        lst = db.get(CustomList, list_id)
        if lst is None or not lst.query:
            return 0
        query, kind = lst.query, lst.kind
    found = await categories.find(tmdb_key, query, kind)
    items = flat(found, kind)
    with SessionLocal() as db:
        lst = db.get(CustomList, list_id)
        if lst is None:  # deleted meanwhile
            return 0
        added = put_items(db, lst, items, front=True)
        # Something didn't answer: try again next time instead of tomorrow.
        if not found.get("failed"):
            lst.checked_at = utcnow()
        db.commit()
        return added


def due() -> list[tuple[int, int]]:
    """(list id, profile id) of the lists that fill themselves and weren't
    checked today."""
    before = utcnow() - CHECK_EVERY
    with SessionLocal() as db:
        return [(i, u) for i, u in db.execute(
            select(CustomList.id, CustomList.user_id).join(User, User.id == CustomList.user_id)
            .where(CustomList.auto.is_(True), CustomList.query != "",
                   (CustomList.checked_at.is_(None)) | (CustomList.checked_at < before))
            .order_by(CustomList.id)
        )]


def how_many(db: Session, user_id: int) -> int:
    return db.scalar(select(func.count()).select_from(CustomList).where(CustomList.user_id == user_id)) or 0
