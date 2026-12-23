import os
import tempfile

TOKEN = "test-token-0123456789abcdef"
os.environ["API_TOKEN"] = TOKEN
# A throwaway SQLite file, or an empty Postgres to run the same tests on what
# the real server uses.
os.environ["DATABASE_URL"] = os.environ.get("TEST_DATABASE_URL") or f"sqlite:///{tempfile.mkdtemp()}/test.db"
os.environ.setdefault("BRAIN_WARM", "0")  # no background addon refresh in tests
