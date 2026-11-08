import os
import tempfile

TOKEN = "test-token-0123456789abcdef"
os.environ["API_TOKEN"] = TOKEN
os.environ["DATABASE_URL"] = f"sqlite:///{tempfile.mkdtemp()}/test.db"
