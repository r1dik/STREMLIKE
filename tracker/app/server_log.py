"""The server's recent log (last few hundred lines), kept in memory for
problem reports. Also records request errors and slow requests."""

from __future__ import annotations

import logging
from collections import deque
from datetime import datetime

_lines: deque[str] = deque(maxlen=800)


class _Buffer(logging.Handler):
    def emit(self, record: logging.LogRecord) -> None:
        try:
            msg = record.getMessage()
            if record.exc_info:
                msg += "\n" + logging.Formatter().formatException(record.exc_info)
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
    return "\n".join(_lines)
