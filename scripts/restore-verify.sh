#!/usr/bin/env bash
# Weekly proof that the offsite backup chain restores; run by
# .github/workflows/restore-verify.yml on the homelab runner.
#
# Pulls the latest restic snapshot from R2, isolates the newest Immich
# PostgreSQL dump, restores it into a throwaway Postgres container, and
# checks that the schema is queryable. Then restores the newest backup's
# Vaultwarden DB copy and data tar and checks the DB in a throwaway alpine
# container: integrity ok, at least one user and one item, and rsa_key.pem
# in the tar. Then verify-trek-backup.sh and verify-paperless-backup.sh check the
# same day's TREK copy and Paperless export, and Umami's dump is restored as
# Immich's is and must hold its sites. verify-homeassistant-backup.sh checks the
# recorder's copy and the config tar. It
# prints pass or fail only, never counts, since this repo's Actions logs are
# public; why TREK's or Paperless's failed is in the nightly backup.log. The heartbeat pings Uptime Kuma at the
# end so a missed verification fires the existing Telegram alert.
#
# Immich's dump needs the vchord extension, so the throwaway container
# runs the image that wrote it. The table threshold is intentionally low:
# we're proving the chain, not auditing data.
#
# Fails when the newest dated backup dir in the snapshot is older than 36 h.
# Not covered: the other volume tarballs. See audit finding 10 in khe-meta.
set -euo pipefail

DUMP_NAME="immich-postgres.dump"
DB_NAME="immich"
SOURCE_CONTAINER="immich-postgres"
MIN_TABLES=20
MAX_AGE_HOURS=36

ENV_FILE="$HOME/homelab/.env.offsite"
[ -f "$ENV_FILE" ] || { echo "missing $ENV_FILE"; exit 2; }
set -a
# shellcheck source=/dev/null
. "$ENV_FILE"
set +a

# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
heartbeat_init HEARTBEAT_URL_RESTORE_VERIFY
on_exit() {
  local code=$?
  docker rm -f pg-restore-verify umami-restore-verify >/dev/null 2>&1 || true
  rm -rf "$WORKDIR"
  if [ "$code" -eq 0 ]; then
    heartbeat up "tables=$TABLES vw=ok trek=ok paperless=ok umami=ok ha=ok"
  else
    heartbeat down "exit=$code stage=$STAGE"
  fi
}
STAGE="init"
TABLES=0
# Not /tmp, which may be memory: the uncompressed dump is several GB.
WORKDIR="$(mktemp -d -p /var/tmp)"
trap on_exit EXIT

STAGE="pg-image"
# The image that wrote the dump, already local. A copy here would
# drift from the compose pin.
PG_IMAGE="$(docker inspect -f '{{.Config.Image}}' "$SOURCE_CONTAINER")"
case "$PG_IMAGE" in
  ghcr.io/immich-app/postgres*) echo "Postgres image: $PG_IMAGE" ;;
  *) echo "FAIL: $SOURCE_CONTAINER runs '$PG_IMAGE', expected ghcr.io/immich-app/postgres"; exit 2 ;;
esac

STAGE="restic-restore"
# Restic snapshot path: /srv/backups/<date>/<dump-name>. An older
# snapshot may hold several dated copies, so take the newest.
# The listing stays in $WORKDIR for the lookup below.
SNAPSHOT_LS="$WORKDIR/snapshot.ls"
restic ls latest --tag cron-daily > "$SNAPSHOT_LS"
SNAPSHOT_PATH="$(grep -E "^/srv/backups/[0-9]{4}-[0-9]{2}-[0-9]{2}/${DUMP_NAME}\$" "$SNAPSHOT_LS" \
  | sort | tail -1 || true)"
[ -n "$SNAPSHOT_PATH" ] || { echo "no $DUMP_NAME in latest snapshot"; exit 3; }
# The newest dated backup dir in the snapshot must hold all of these: an older
# dir's copy would pass on stale data. TREK's pictures are only looked for:
# hundreds of MB, which the nightly restic check reads back anyway. Paperless
# is restored whole: for some of its papers this is the only copy off the VM.
NEWEST_DIR="$(grep -oE '^/srv/backups/[0-9]{4}-[0-9]{2}-[0-9]{2}' "$SNAPSHOT_LS" | sort -u | tail -1 || true)"
STAGE="snapshot-age"
[ -n "$NEWEST_DIR" ] || { echo "FAIL: no dated backup dir in latest snapshot"; exit 3; }
BACKUP_DATE="${NEWEST_DIR##*/}"
BACKUP_EPOCH="$(date -d "$BACKUP_DATE" +%s 2>/dev/null)" \
  || { echo "FAIL: unreadable backup date $BACKUP_DATE"; exit 3; }
NOW_EPOCH="$(date +%s)"
AGE_SECONDS=$(( NOW_EPOCH - BACKUP_EPOCH ))
AGE_HOURS=$(( AGE_SECONDS / 3600 ))
if [ "$AGE_SECONDS" -gt $(( MAX_AGE_HOURS * 3600 )) ]; then
  echo "FAIL: newest backup $BACKUP_DATE is ${AGE_HOURS}h old (limit ${MAX_AGE_HOURS}h)"
  exit 3
fi
echo "Backup date: $BACKUP_DATE (${AGE_HOURS}h old, limit ${MAX_AGE_HOURS}h)"
STAGE="restic-restore"
RESTORE_FILES=(
  vaultwarden-db.sqlite3.gz vaultwarden-data.tar.gz
  trek-db.sqlite3.gz trek-data.tar.gz
  paperless-export.tar
  umami-postgres.dump
  homeassistant-recorder.db homeassistant-config.tar.gz
)
for file in "${RESTORE_FILES[@]}" trek-uploads.tar; do
  if ! grep -qxF "$NEWEST_DIR/$file" "$SNAPSHOT_LS"; then
    echo "FAIL: newest backup ${NEWEST_DIR##*/} has no $file"
    exit 3
  fi
done
restic restore latest \
  --target "$WORKDIR" \
  --include "$SNAPSHOT_PATH" \
  "${RESTORE_FILES[@]/#/--include=$NEWEST_DIR/}" \
  --tag cron-daily

DUMP_PATH="${WORKDIR}${SNAPSHOT_PATH}"
[ -s "$DUMP_PATH" ] || { echo "no dump restored"; exit 3; }
echo "Restored dump: $SNAPSHOT_PATH ($(du -h "$DUMP_PATH" | awk '{print $1}'))"

STAGE="docker-up"
docker run -d --rm \
  --name pg-restore-verify \
  --shm-size 512m \
  -e POSTGRES_PASSWORD=verify \
  "$PG_IMAGE"

# Wait for postgres ready — pg_isready returns 0 when accepting
# connections. 30s ceiling = generous; it starts in <5s.
STAGE="docker-wait"
for _ in $(seq 30); do
  if docker exec pg-restore-verify pg_isready -U postgres >/dev/null 2>&1; then
    break
  fi
  sleep 1
done
docker exec pg-restore-verify pg_isready -U postgres

# The restore runs as the container's own postgres superuser, with
# --no-owner --no-acl, so no application role is needed.
STAGE="role-create"
docker exec pg-restore-verify psql -v ON_ERROR_STOP=1 -U postgres \
  -c "CREATE DATABASE ${DB_NAME};"

STAGE="pg-restore"
RESTORE_ERR="$WORKDIR/pg_restore.err"
if ! docker exec -i pg-restore-verify \
  pg_restore -U postgres -d "$DB_NAME" --no-owner --no-acl \
  < "$DUMP_PATH" 2> "$RESTORE_ERR"; then
  echo "FAIL: pg_restore exited non-zero. Last 20 lines of stderr:"
  tail -n 20 "$RESTORE_ERR"
  grep -i 'errors ignored on restore' "$RESTORE_ERR" || echo "(no 'errors ignored on restore' line)"
  exit 5
fi

STAGE="smoke-test"
TABLES="$(docker exec pg-restore-verify \
  psql -U postgres -d "$DB_NAME" -At -c \
  "SELECT count(*) FROM information_schema.tables WHERE table_schema='public'")"
echo "Restored table count: $TABLES (threshold: $MIN_TABLES)"
if [ "$TABLES" -lt "$MIN_TABLES" ]; then
  echo "FAIL: too few tables — restore likely incomplete"
  exit 4
fi

STAGE="vw-restore"
NEWEST_WORK="${WORKDIR}${NEWEST_DIR}"
gunzip -f "$NEWEST_WORK/vaultwarden-db.sqlite3.gz"

STAGE="vw-check"
VW_QUERY="SELECT (SELECT integrity_check FROM pragma_integrity_check LIMIT 1), (SELECT count(*) FROM users), (SELECT count(*) FROM ciphers);"
if ! VW_RESULT="$(docker run --rm -v "$NEWEST_WORK":/vw:ro alpine:3 sh -c \
     "apk add --no-cache sqlite >/dev/null && sqlite3 -readonly /vw/vaultwarden-db.sqlite3 '$VW_QUERY'")"; then
  echo "FAIL: Vaultwarden DB unreadable"
  exit 4
fi
IFS='|' read -r VW_INTEGRITY VW_USERS VW_CIPHERS <<<"$VW_RESULT"
if [ "$VW_INTEGRITY" != "ok" ]; then
  echo "FAIL: Vaultwarden DB integrity check is not ok"
  exit 4
fi
if ! [[ "$VW_USERS" =~ ^[0-9]+$ && "$VW_CIPHERS" =~ ^[0-9]+$ ]] \
   || [ "$VW_USERS" -lt 1 ] || [ "$VW_CIPHERS" -lt 1 ]; then
  echo "FAIL: Vaultwarden DB has no users or no items"
  exit 4
fi
if ! tar tzf "$NEWEST_WORK/vaultwarden-data.tar.gz" ./rsa_key.pem >/dev/null 2>&1; then
  echo "FAIL: Vaultwarden data tar has no rsa_key.pem"
  exit 4
fi
echo "Vaultwarden: integrity ok, users and ciphers present, rsa_key.pem present"

STAGE="trek-check"
if ! "$(dirname "$0")/verify-trek-backup.sh" "$NEWEST_WORK" >/dev/null; then
  echo "FAIL: TREK copy did not verify"
  exit 4
fi
echo "TREK: DB copy and key verified"

STAGE="paperless-check"
if ! "$(dirname "$0")/verify-paperless-backup.sh" "$NEWEST_WORK" >/dev/null; then
  echo "FAIL: Paperless export did not verify"
  exit 4
fi
echo "Paperless: export verified"

STAGE="umami-check"
UMAMI_IMAGE="$(docker inspect -f '{{.Config.Image}}' umami-postgres)"
docker run -d --rm --network none --name umami-restore-verify -e POSTGRES_PASSWORD=verify "$UMAMI_IMAGE" >/dev/null
# Over TCP: the first start's temporary server listens on the socket only.
for _ in $(seq 30); do
  docker exec umami-restore-verify pg_isready -h 127.0.0.1 -U postgres >/dev/null 2>&1 && break
  sleep 1
done
docker exec -i umami-restore-verify pg_restore -h 127.0.0.1 -U postgres -d postgres --no-owner --no-acl \
  --exit-on-error < "$NEWEST_WORK/umami-postgres.dump" 2>/dev/null \
  || { echo "FAIL: Umami dump did not restore"; exit 4; }
[ "$(docker exec umami-restore-verify psql -U postgres -Atc 'SELECT count(*) > 0 FROM website')" = t ] \
  || { echo "FAIL: Umami dump holds no sites"; exit 4; }
echo "Umami: dump restored, its sites are there"

STAGE="ha-check"
"$(dirname "$0")/verify-homeassistant-backup.sh" "$NEWEST_WORK" || exit 4

STAGE="done"
echo "Restore verification OK."
