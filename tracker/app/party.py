"""Watch together: the leader (host) opens a lobby and shares a code; others
join and wait there. Whatever the leader opens, everyone loads, and it starts
when the leader presses Play. Only the leader's play / pause / seek count.
When someone's video is loading later on, everyone waits for them. Guests get
a pass that only works for this session: no addons, no profile, nothing saved
for them.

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
HOLD_AFTER = 1.0  # seconds someone has been loading before everyone waits
HOLD_MAX = 25.0  # stop waiting for someone stuck loading this long
# Someone who just joined (or the leader just changed episode) and hasn't
# loaded the video yet: everyone waits for them, for up to this long.
LOAD_MAX = 45.0
RESUME_DELAY_MS = 1200  # after waiting for someone, everyone starts again together
SPOT_SLACK = 2.0  # "loaded" means loaded where everyone starts, give or take this many seconds
HOST_DRIFT = 0.5  # the leader's real position re-anchors the shared one past this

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
    # What their player says: loaded and ready to play, and loading right now.
    ready: bool = False
    buffering_since: float | None = None
    video_id: str = ""
    # When they joined or the leader last changed what's playing, and the
    # video they've had loaded and ready since then.
    load_since: float = field(default_factory=lambda: time.monotonic())
    loaded_for: str = ""
    # Where their player is (None: an older app that doesn't say).
    position: float | None = None
    # The leader started without waiting for them: until they've loaded it,
    # nobody waits.
    left_out: bool = False

    def waiting_on(self, t: float, video_id: str) -> bool:
        """Everyone should wait for this person: they haven't loaded what's
        playing yet (just joined, or the episode changed), or it's loading."""
        if t - self.seen >= MEMBER_IDLE or not video_id or self.left_out:
            return False
        if not self.host and self.loaded_for != video_id and t - self.load_since < LOAD_MAX:
            return True
        if self.buffering_since is None or self.video_id != video_id:
            return False
        stuck = t - self.buffering_since
        return HOLD_AFTER <= stuck < HOLD_MAX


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
    # The leader has pressed Play since this title was opened.
    started: bool = False
    position: float = 0.0
    at: int = field(default_factory=now_ms)  # when position was true (server ms)
    created: float = field(default_factory=time.monotonic)
    members: dict[str, Member] = field(default_factory=dict)
    tokens: dict[str, str] = field(default_factory=dict)  # token -> member id
    ended: bool = False
    # Paused for everyone while someone's video loads (names of who).
    held: bool = False
    waiting_for: list[str] = field(default_factory=list)

    def expected_position(self) -> float:
        if not self.playing or self.held:
            return self.position
        # A start scheduled a moment ahead (at in the future) hasn't moved yet.
        return self.position + max(0, now_ms() - self.at) / 1000

    def loaded(self, m: Member) -> bool:
        """Their check mark: this video is loaded, where everyone will start."""
        if not m.ready or m.video_id != self.video_id:
            return False
        if self.playing and not self.held:
            return True
        return m.position is None or abs(m.position - self.position) <= SPOT_SLACK

    def apply(self, action: str, position: float | None, delay_ms: int = 0, without_waiting: bool = False) -> None:
        """The leader's play / pause / seek. delay_ms starts playback a moment
        from now so every player can begin at the same instant. without_waiting:
        don't hold everyone for whoever hasn't loaded it yet."""
        pos = self.expected_position() if position is None else max(0.0, position)
        if action == "play":
            if without_waiting:
                for m in self.members.values():
                    m.left_out = not m.host and not self.loaded(m)
            self.playing = self.started = True
        elif action == "pause":
            self.playing = False
        elif action != "seek":
            return
        self.position = pos
        self.at = now_ms() + (max(0, min(delay_ms, 5000)) if action == "play" else 0)
        self.version += 1

    def anchor(self, position: float) -> None:
        """The leader's player reports where it really is; small drift (their
        player vs the clock) follows it quietly."""
        if self.playing and not self.held and self.at <= now_ms() and abs(position - self.expected_position()) > HOST_DRIFT:
            self.position, self.at = max(0.0, position), now_ms()

    def update_hold(self) -> None:
        """Pause everyone while someone is loading; carry on once they're back."""
        t = time.monotonic()
        waiting = [m.name for m in self.members.values() if m.waiting_on(t, self.video_id)]
        hold = bool(waiting) and self.playing and bool(self.video_id)
        if hold and not self.held:
            self.position, self.at, self.held = self.expected_position(), now_ms(), True
            self.version += 1
        elif not hold and self.held:
            # Everyone's players start again at the same moment, a beat from now.
            self.at, self.held = now_ms() + (RESUME_DELAY_MS if self.playing else 0), False
            self.version += 1
        self.waiting_for = waiting if self.held else []

    def report(self, member_id: str, ready: bool | None, buffering: bool | None, video_id: str | None,
               position: float | None) -> None:
        m = self.members.get(member_id)
        if m is None:
            return
        if video_id is not None:
            m.video_id = video_id
        if position is not None or ready is not None:
            m.position = position
        if ready is not None:
            m.ready = ready
            if self.video_id and self.loaded(m):
                m.loaded_for, m.left_out = m.video_id, False
        if buffering is not None:
            if buffering and m.buffering_since is None:
                m.buffering_since = time.monotonic()
            elif not buffering:
                m.buffering_since = None
        if m.host and position is not None and video_id == self.video_id:
            self.anchor(position)
        self.update_hold()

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
            "members": [{"name": m.name, "host": m.host, "ready": self.loaded(m),
                         "loading": m.buffering_since is not None} for m in alive],
            "host": bool(me and me.host),
            "leader": next((m.name for m in self.members.values() if m.host), ""),
            "lobby": not self.video_id,
            # Opened, but the leader hasn't pressed Play yet.
            "waiting_start": bool(self.video_id) and not self.started,
            "held": self.held,
            "waiting_for": self.waiting_for,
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


def create(owner_profile: int, host_name: str, type_: str = "", meta_id: str = "", video_id: str = "",
           title: str = "", stream: dict | None = None, guest_stream: dict | None = None) -> tuple[Party, str]:
    """A session; with no title yet it's a lobby people wait in."""
    cleanup()
    p = Party(
        id=secrets.token_hex(8),
        code=_new_code(),
        owner_profile=owner_profile,
        type=type_,
        meta_id=meta_id,
        video_id=video_id,
        title=title,
        stream=stream or {},
        guest_stream=guest_stream or stream or {},
    )
    token = add_member(p, host_name, host=True)
    p.members[p.tokens[token]].loaded_for = video_id  # the leader already has it open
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


def new_video(p: Party) -> None:
    """The leader changed what's playing: everyone has to load it again."""
    t = time.monotonic()
    for m in p.members.values():
        m.ready, m.buffering_since, m.load_since, m.loaded_for = False, None, t, ""
        m.position, m.left_out = None, False
    p.started = False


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
