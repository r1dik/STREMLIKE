#!/bin/sh
# Media Tracker database backups (runs in the "backup" container).
# One backup when the server starts, then every 24 hours. Keeps
# BACKUP_KEEP_DAYS days (default 14) in ./backups, and copies each backup to
# BACKUP_COPY_DIR too when that's set in .env (another drive, a cloud folder).

KEEP_DAYS="${BACKUP_KEEP_DAYS:-14}"
LOG=/backups/backup.log

backup() {
  ts=$(date +%Y-%m-%d_%H%M)
  f="/backups/tracker-$ts.dump"
  if pg_dump -h db -U tracker -d tracker -Fc -f "$f.part"; then
    mv "$f.part" "$f"
    echo "$(date '+%Y-%m-%d %H:%M') ok $(basename "$f") $(wc -c < "$f") bytes" >> "$LOG"
    if [ -n "${BACKUP_COPY:-}" ] && [ -d /copy ]; then
      if cp "$f" /copy/; then
        find /copy -name 'tracker-*.dump' -mtime +"$KEEP_DAYS" -delete
      else
        echo "$(date '+%Y-%m-%d %H:%M') copy to BACKUP_COPY_DIR failed" >> "$LOG"
      fi
    fi
  else
    rm -f "$f.part"
    echo "$(date '+%Y-%m-%d %H:%M') FAILED" >> "$LOG"
  fi
  find /backups -name 'tracker-*.dump' -mtime +"$KEEP_DAYS" -delete
  tail -n 200 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
}

# Wait for the database, then back up now and once a day.
until pg_isready -h db -U tracker -d tracker >/dev/null 2>&1; do sleep 3; done
sleep 20
while true; do
  backup
  sleep 86400
done
