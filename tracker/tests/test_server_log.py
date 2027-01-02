"""Problem reports must not carry addon or debrid links (they hold keys)."""

import logging

from app import server_log
from app.server_log import hide_links

AIO = "https://aio.example.net/stremio/9f1c2a/eyJTRUNSRVQiOnRydWV9/manifest.json"
META = "http://100.101.102.103:3232/stremio/abc123SECRET/manifest.json"


def test_links_keep_only_the_site():
    assert hide_links(f"fetching {AIO} took 9s") == "fetching https://aio.example.net/... took 9s"
    assert hide_links(f"error at {META}") == "error at http://100.101.102.103:3232/..."
    assert hide_links("stremio://aio.example.net/SECRET/manifest.json") == "stremio://aio.example.net/..."
    assert hide_links("https://user:pw@api.torbox.example/v1/SECRET") == "https://api.torbox.example/..."
    assert hide_links("no links here: /brain/streams 200") == "no links here: /brain/streams 200"
    assert hide_links("") == ""


def test_encoded_links_and_keys_in_request_lines():
    line = (
        '127.0.0.1:5000 - "GET /brain/addon?url=https%3A%2F%2Faio.example.net%2Fstremio%2FSECRET%2Fmanifest.json'
        '&x=1 HTTP/1.1" 200'
    )
    out = hide_links(line)
    assert "SECRET" not in out and "aio.example.net" in out and "&x=1 HTTP/1.1" in out
    assert "SECRET" not in hide_links("GET /x?url=https%253A%252F%252Fhost.example%252FSECRET HTTP/1.1")
    assert hide_links("GET /watch?token=abc123SECRET&ep=2 HTTP/1.1") == "GET /watch?token=...&ep=2 HTTP/1.1"
    assert "SECRET" not in hide_links("GET /x?apikey=SECRET HTTP/1.1")


def test_server_log_hides_links_as_lines_come_in():
    server_log.install()
    logging.getLogger("uvicorn.access").info('1.2.3.4 - "GET /brain/addon?url=%s HTTP/1.1" 200', AIO)
    try:
        raise RuntimeError(f"couldn't reach {META}")
    except RuntimeError:
        logging.getLogger("app").exception("addon failed")
    text = server_log.text()
    assert "eyJTRUNSRVQiOnRydWV9" not in text and "abc123SECRET" not in text
    assert "https://aio.example.net/..." in text and "http://100.101.102.103:3232/..." in text
