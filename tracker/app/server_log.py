"""The server's recent log (last few hundred lines), kept in memory for
problem reports. Also records request errors and slow requests."""

from __future__ import annotations

import logging
import re
from collections import deque
from datetime import datetime

_lines: deque[str] = deque(maxlen=800)

# Addon and debrid links hold keys and private config (AIOStreams and
# AIOMetadata manifest links, TorBox links): keep only the site's name, the
# same way the app's own log does. Also links passed URL-encoded in a query
# (/brain/addon?url=https%3A%2F%2F...) and key-like query values.
_LINK = re.compile(r"""\b(https?|stremio)://(?:[^/\s@?#]*@)?([^/\s?#"'<>]+)[^\s"'<>]*""", re.IGNORECASE)
_ENCODED_LINK = re.compile(
    r"""\b(https?|stremio)%(?:25)?3A%(?:25)?2F%(?:25)?2F([^%/\s&"'<>]+)[^\s&"'<>]*""", re.IGNORECASE
)
_SECRET_PARAM = re.compile(
    r"""([?&;](?:token|key|apikey|api_key|access_token|password|pass|secret|auth|manifest)=)[^&\s"'<>]+""",
    re.IGNORECASE,
)


def hide_links(text: str) -> str:
    """Links keep only the site's name; key-like query values are hidden."""
    if not text:
        return text
    text = _LINK.sub(lambda m: f"{m[1]}://{m[2]}/...", text)
    text = _ENCODED_LINK.sub(lambda m: f"{m[1]}://{m[2]}/...", text)
    return _SECRET_PARAM.sub(lambda m: f"{m[1]}...", text)


class _Buffer(logging.Handler):
    def emit(self, record: logging.LogRecord) -> None:
        try:
            msg = record.getMessage()
            if record.exc_info:
                msg += "\n" + logging.Formatter().formatException(record.exc_info)
            msg = hide_links(msg)
            when = datetime.fromtimestamp(record.created).strftime("%m-%d %H:%M:%S")
            for line in msg.splitlines() or [""]:
                _lines.append(f"{when}  {record.levelname:<7} {record.name}: {line}")
        except Exception:  # noqa: BLE001
            pass


_installed = False


def install() -> None:
    global _installed
    if _installed:
        return
    _installed = True
    handler = _Buffer(level=logging.INFO)
    for name in ("", "uvicorn", "uvicorn.error", "uvicorn.access", "app"):
        logger = logging.getLogger(name)
        logger.addHandler(handler)
        if logger.level == logging.NOTSET or logger.level > logging.INFO:
            logger.setLevel(logging.INFO)


def note(message: str) -> None:
    logging.getLogger("app").info(message)


def text() -> str:
    return hide_links("\n".join(_lines))
