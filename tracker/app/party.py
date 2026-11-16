"""Watch together: one person starts a session, others join with a code and
everyone's play / pause / seek stays in step. Guests get a pass that only
works for this session: no addons, no profile, nothing saved for them.

Sessions live in memory; they end when the host ends them or goes quiet.
"""

from __future__ import annotations

import re
import secrets
import time
from dataclasses import dataclass, field

SESSION_IDLE = 120  # seconds without the host checking in
SESSION_MAX = 8 * 3600
MEMBER_IDLE = 30

_RD = re.compile(r"\bRD\b|real[- ]?debrid|\[RD", re.IGNORECASE)
_NOT_RD = re.compile(r"\bTB\b|torbox|\[TB|\bAD\b|alldebrid|\bPM\b|premiumize|easynews|usenet", re.IGNORECASE)


def looks_real_debrid(stream: dict | None) -> bool:
    """Real-Debrid only allows one place (IP) at a time, so guests on another
    connection shouldn't share a Real-Debrid link."""
    if not stream:
        return False
    text = " ".join(str(stream.get(k) or "") for k in ("name", "title", "description"))
    return bool(_RD.search(text)) and not _NOT_RD.search(text)


def now_ms() -> int:
    return int(time.time() * 1000)


@dataclass
class Member:
    id: str
    name: str
    host: bool
    seen: float = field(default_factory=time.monotonic)


@dataclass
class Party:
    id: str
    code: str
    owner_profile: int
    type: str
    meta_id: str
    video_id: str
    title: str
    stream: dict
    guest_stream: dict
    version: int = 1
    playing: bool = False
    position: float = 0.0
    at: int = field(default_factory=now_ms)  # when position was true (server ms)
    created: float = field(default_factory=time.monotonic)
    members: dict[str, Member] = field(default_factory=dict)
    tokens: dict[str, str] = field(default_factory=dict)  # token -> member id
    ended: bool = False

    def expected_position(self) -> float:
        if not self.playing:
            return self.position
        return self.position + (now_ms() - self.at) / 1000

    def apply(self, action: str, position: float | None) -> None:
        pos = self.expected_position() if position is None else max(0.0, position)
        if action == "play":
            self.playing = True
        elif action == "pause":
            self.playing = False
        elif action != "seek":
            return
        self.position = pos
        self.at = now_ms()
        self.version += 1

    def view(self, member_id: str | None) -> dict:
        me = self.members.get(member_id or "")
        alive = [m for m in self.members.values() if time.monotonic() - m.seen < MEMBER_IDLE]
        return {
            "id": self.id,
            "code": self.code,
            "version": self.version,
            "ended": self.ended,
            "playing": self.playing,
            "position": self.position,
            "at": self.at,
            "now": now_ms(),
            "type": self.type,
            "meta_id": self.meta_id,
            "video_id": self.video_id,
            "title": self.title,
            # Guests get the guest copy (not Real-Debrid); the host its own.
            "stream": self.stream if (me and me.host) else self.guest_stream,
            "members": [{"name": m.name, "host": m.host} for m in alive],
            "host": bool(me and me.host),
        }


_parties: dict[str, Party] = {}
_by_code: dict[str, str] = {}
_failed_joins: dict[str, list[float]] = {}


def cleanup() -> None:
    t = time.monotonic()
    for pid, p in list(_parties.items()):
        host = next((m for m in p.members.values() if m.host), None)
        quiet = host is None or t - host.seen > SESSION_IDLE
        if p.ended or quiet or t - p.created > SESSION_MAX:
            _parties.pop(pid, None)
            _by_code.pop(p.code, None)


def _new_code() -> str:
    for _ in range(50):
        code = f"{secrets.randbelow(1_000_000):06d}"
        if code not in _by_code:
            return code
    raise RuntimeError("No free code")


def create(owner_profile: int, host_name: str, type_: str, meta_id: str, video_id: str, title: str,
           stream: dict, guest_stream: dict | None) -> tuple[Party, str]:
    cleanup()
    p = Party(
        id=secrets.token_hex(8),
        code=_new_code(),
        owner_profile=owner_profile,
        type=type_,
        meta_id=meta_id,
        video_id=video_id,
        title=title,
        stream=stream,
        guest_stream=guest_stream or stream,
    )
    token = add_member(p, host_name, host=True)
    _parties[p.id] = p
    _by_code[p.code] = p.id
    return p, token


def add_member(p: Party, name: str, host: bool = False) -> str:
    mid = secrets.token_hex(6)
    p.members[mid] = Member(mid, name[:40] or "Guest", host)
    token = secrets.token_urlsafe(24)
    p.tokens[token] = mid
    return token


def join(code: str, name: str, client: str) -> tuple[Party, str] | None:
    """None when the code is wrong (callers say so); slows down guessing."""
    cleanup()
    t = time.monotonic()
    tries = [x for x in _failed_joins.get(client, []) if t - x < 60]
    _failed_joins[client] = tries
    if len(tries) >= 10:
        raise PermissionError("Too many wrong codes. Wait a minute and try again.")
    pid = _by_code.get(code.strip())
    p = _parties.get(pid or "")
    if p is None:
        tries.append(t)
        return None
    return p, add_member(p, name)


def by_token(party_id: str, token: str | None) -> tuple[Party, str] | None:
    p = _parties.get(party_id)
    if p is None or not token:
        return None
    mid = p.tokens.get(token)
    if mid is None:
        return None
    m = p.members.get(mid)
    if m:
        m.seen = time.monotonic()
    return p, mid
