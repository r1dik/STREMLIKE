FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
WORKDIR /srv

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app ./app

# Trailer links (yt-dlp, with Deno for YouTube's player code). Installed after
# the app so every server update also brings the newest yt-dlp: YouTube
# changes often.
RUN pip install --no-cache-dir -U "yt-dlp[default,deno]"

RUN useradd --create-home tracker
USER tracker

EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --retries=3 \
  CMD python -c "import urllib.request; urllib.request.urlopen('http://localhost:8080/health')"

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8080", "--proxy-headers"]
