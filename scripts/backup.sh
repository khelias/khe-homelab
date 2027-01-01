#!/usr/bin/env bash
# Daily local backup: PostgreSQL dumps + named volumes + small host bind mounts.
# Continues on per-item failures so one broken target can't mask the rest;
# exits non-zero if anything failed so cron mail / monitoring surfaces it.
#
# Encryption is NOT applied here — offsite tier (restic) handles that.
# Large user data (Immich uploads) is deliberately excluded: it is already
# mirrored to iCloud + Google Photos.
#
# The two large databases (Immich, the Home Assistant recorder) are written
# uncompressed: gzip changes every byte after the first new row, so restic would
# upload the whole file every night. restic compresses what it stores.
#
# Known risk: volumes containing live SQLite (uptime-kuma, npm) are tarred
# while the writing process is running. SQLite journal replay handles most
# crashes on restore, but a snapshot captured mid-transaction is not
# guaranteed consistent. Acceptable for this homelab
# — fixing it properly requires per-service quiesce or SQLite .backup API.
# The Home Assistant recorder, Vaultwarden and TREK DBs are copied through
# their backup APIs below, each in its own section.
set -uo pipefail

# Optional heartbeat ping — silently disabled if no URL configured.
# Setup: docs/operational-notes.md#backup-heartbeats. Source format:
#   HEARTBEAT_URL_BACKUP=http://localhost:3001/api/push/<token>
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
heartbeat_init HEARTBEAT_URL_BACKUP
on_exit() {
  local code=$?
  if [ "$code" -eq 0 ]; then
    heartbeat up "OK"
  else
    heartbeat down "exit=$code failures=${#FAILURES[@]}"
  fi
}
FAILURES=()
trap on_exit EXIT

BACKUP_ROOT="${BACKUP_ROOT:-/srv/backups}"
RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-7}"
BACKUP_DIR="${BACKUP_ROOT}/$(date +%Y-%m-%d)"

# Unmounted, /srv/backups is a plain directory on the VM disk: the backup would
# land beside the data it protects and still end as OK. The heartbeat reports it.
if [ "$BACKUP_ROOT" = /srv/backups ] && ! mountpoint -q "$BACKUP_ROOT"; then
  echo "FATAL: $BACKUP_ROOT is not mounted" >&2
  exit 2
fi

if ! mkdir -p "$BACKUP_DIR"; then
  echo "FATAL: cannot create $BACKUP_DIR" >&2
  exit 2
fi
# Passwords, keys and tax papers are inside, and /srv/backups is a share every
# user of the VM can read.
if ! chmod 700 "$BACKUP_DIR"; then
  echo "FATAL: cannot close $BACKUP_DIR to other users" >&2
  exit 2
fi
if [ ! -w "$BACKUP_DIR" ]; then
  echo "FATAL: $BACKUP_DIR not writable" >&2
  exit 2
fi
# Written again after the last item: offsite-backup.sh waits for it.
FINISHED_MARK="$BACKUP_DIR/.finished"
if ! rm -f "$FINISHED_MARK"; then
  echo "FATAL: cannot remove $FINISHED_MARK from an earlier run" >&2
  exit 2
fi

echo "=== Backup $(date -Iseconds) ==="
START_TS=$(date +%s)

fail() {
  FAILURES+=("$1")
  echo "FAIL: $1" >&2
}

# Pre-prune old dated dirs BEFORE writing today's backup so a near-full disk
# doesn't fail today's run when yesterday's copy could have been freed.
find "$BACKUP_ROOT" -maxdepth 1 -type d -name '????-??-??' \
  ! -path "$BACKUP_DIR" -mtime +"$RETENTION_DAYS" -exec rm -rf {} +

container_running() {
  docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null | grep -q '^true$'
}

volume_exists() {
  docker volume inspect "$1" >/dev/null 2>&1
}

# Run tar inside alpine so we don't depend on host permissions or host tar.
# Daemon runs as root, so the mounted source is always readable regardless
# of on-disk ownership. Writes stderr to a sidecar .err file we only keep
# if the archive fails — matches the pg_dump pattern below.
# Extra arguments after <name> go to tar verbatim (e.g. --exclude=PATTERN;
# busybox matches an unanchored pattern against every path component).
# A name ending in .tar is written uncompressed, for a tree of pictures
# (docs/operational-notes.md#trek, Backup).
tar_via_alpine() {
  local src="$1" name="$2" file="$2.tar.gz" mode=czf
  shift 2
  case "$name" in *.tar) file="$name" mode=cf ;; esac
  local out="$BACKUP_DIR/$file"
  local err="$BACKUP_DIR/${name}.err"
  if docker run --rm \
       -v "$src":/data:ro \
       -v "$BACKUP_DIR":/backup \
       alpine:3 tar "$mode" "/backup/$file" "$@" -C /data . 2>"$err"; then
    rm -f "$err"
    return 0
  fi
  rm -f "$out"    # avoid leaving a partial archive that looks valid
  return 1
}

# backup_volume <volume> <name> [tar arguments...]
backup_volume() {
  local volume="$1" name="$2"
  shift 2
  if ! volume_exists "$volume"; then
    fail "volume missing: $volume"
    return
  fi
  echo "-> volume: $volume"
  tar_via_alpine "$volume" "$name" "$@" \
    || fail "tar failed: $volume (see ${name}.err)"
}

# --- PostgreSQL: pg_dump per database (not pg_dumpall — that needs superuser
#     access to pg_authid, which breaks for non-superuser DB owners). User/DB
#     are hardcoded here rather than read from container env, so a container
#     that provisions its role through an init script still dumps correctly.
POSTGRES_JOBS=(
  "immich-postgres:postgres:immich"
  "umami-postgres:umami:umami"
)

for entry in "${POSTGRES_JOBS[@]}"; do
  container="${entry%%:*}"
  rest="${entry#*:}"
  user="${rest%%:*}"
  db="${rest##*:}"
  if ! container_running "$container"; then
    fail "postgres container not running: $container"
    continue
  fi
  echo "-> postgres: $container (user=$user db=$db)"
  dump_file="$BACKUP_DIR/${container}.dump"
  err_file="$BACKUP_DIR/${container}.err"
  if ! docker exec "$container" pg_dump -U "$user" -Fc -Z 0 "$db" \
         > "$dump_file" 2> "$err_file"; then
    rm -f "$dump_file"
    fail "pg_dump failed: $container (see $(basename "$err_file"))"
    continue
  fi
  # Post-validate: pg_restore reads the whole archive and throws the SQL away.
  # Catches a dump cut short (daemon died mid-stream, disk full, a write-back
  # error on the soft NFS mount) that still ended with exit 0; -l would read
  # only the table of contents at its head.
  if ! docker exec -i "$container" pg_restore -f /dev/null \
         < "$dump_file" 2>>"$err_file"; then
    fail "pg_dump unreadable: $container (see $(basename "$err_file"))"
    continue
  fi
  rm -f "$err_file"
done

# --- Docker named volumes (small, critical runtime state).
#     pgdata volumes are NOT listed here: pg_dump above is the source of truth
#     and a file-level tar of a live pgdata is unsafe. The Immich ML model
#     cache is excluded — redownloadable.
NAMED_VOLUMES=(
  "nginx-proxy-manager_npm_data:npm-data"
  "nginx-proxy-manager_npm_letsencrypt:npm-letsencrypt"
  "uptime-kuma_uptime_kuma_data:uptime-kuma-data"
  "matter-server_matter_data:matter-server-data"
)

for entry in "${NAMED_VOLUMES[@]}"; do
  backup_volume "${entry%%:*}" "${entry##*:}"
done

# Without the DNS query log: it is most of the volume, new every night, and a
# record of what the family looked up that a rebuild does not need.
backup_volume "adguard_adguard_work" "adguard-work" --exclude='querylog.json*'

# --- Vaultwarden. Its SQLite DB is copied through Vaultwarden's own `backup`
#     subcommand (VACUUM INTO on a read-only connection), the one consistent
#     copy tool in the image, which has no sqlite3 or Python. The copy lands
#     next to the live DB as data/db_<ts>.sqlite3; it is read out and only
#     files this run created are removed, since the admin panel's "Backup
#     database" writes the same names. Runs before the bind-mount tar so the
#     copy is gone by then; the tar still holds the live DB as a fallback.
VW_CONTAINER="vaultwarden"
if container_running "$VW_CONTAINER"; then
  echo "-> sqlite: vaultwarden db"
  dump_file="$BACKUP_DIR/vaultwarden-db.sqlite3.gz"
  err_file="$BACKUP_DIR/vaultwarden-db.err"
  # The exec's status is docker's, not ls's: a failed listing must not read
  # as "no copies before", or the cleanup would delete the admin panel's.
  vw_list() { docker exec "$VW_CONTAINER" sh -c 'ls -1 /data/db_*.sqlite3 2>/dev/null; true'; }
  vw_listed=0
  if before="$(vw_list)"; then
    vw_listed=1
    vw_out="$(docker exec "$VW_CONTAINER" /vaultwarden backup 2>>"$err_file")" || true
  else
    vw_out="listing /data/db_*.sqlite3 failed, backup skipped"
  fi
  vw_path="$(printf '%s\n' "$vw_out" | sed -n "s/^Backup to '\(.*\)' was successful$/\1/p")"
  if [[ "$vw_path" =~ ^/?data/db_[0-9]{8}_[0-9]{6}\.sqlite3$ ]] \
     && [ "$(docker exec "$VW_CONTAINER" head -c 15 "/${vw_path#/}" 2>>"$err_file")" = "SQLite format 3" ] \
     && { docker exec "$VW_CONTAINER" cat "/${vw_path#/}" | gzip -c > "$dump_file"; } 2>>"$err_file"; then
    rm -f "$err_file"
  else
    rm -f "$dump_file"
    printf '%s\n' "$vw_out" >> "$err_file"
    fail "vaultwarden db backup failed: $VW_CONTAINER (see $(basename "$err_file"))"
  fi
  if [ "$vw_listed" -eq 1 ]; then
    after="$(vw_list)" || after=""
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      grep -qxF "$f" <<<"$before" || docker exec "$VW_CONTAINER" rm -f "$f"
    done <<<"$after"
  fi
else
  fail "container not running: $VW_CONTAINER"
fi

# --- TREK. Its SQLite DB is copied through the .backup API of the image's own
#     better-sqlite3, as the node user: the container's root has no capability
#     to read that user's files. Out of WAL mode the copy is one file that
#     opens read-only. The DB comes before the uploads, so a picture added in
#     between is an extra file, not a missing one. Left out of the tar: the live
#     DB, TREK's own copies of it and its ZIPs of the same data, the log, and
#     the key that signs sessions, which a restore does not need: TREK
#     makes a new one and everyone signs in again.
TREK_CONTAINER="trek"
if container_running "$TREK_CONTAINER"; then
  echo "-> sqlite: trek db"
  dump_file="$BACKUP_DIR/trek-db.sqlite3.gz"
  err_file="$BACKUP_DIR/trek-db.err"
  if { docker exec -u node "$TREK_CONTAINER" node -e '
const fs = require("fs"), Database = require("better-sqlite3");
const copy = "/tmp/trek-backup.db";
fs.rmSync(copy, { force: true });
new Database("/app/data/travel.db", { readonly: true }).backup(copy).then(() => {
  const db = new Database(copy);
  db.pragma("journal_mode = DELETE");
  db.close();
});' && docker exec -u node "$TREK_CONTAINER" cat /tmp/trek-backup.db | gzip -c > "$dump_file"; } 2>"$err_file"; then
    rm -f "$err_file"
  else
    rm -f "$dump_file"
    fail "trek db backup failed: $TREK_CONTAINER (see $(basename "$err_file"))"
  fi
  docker exec -u node "$TREK_CONTAINER" rm -f /tmp/trek-backup.db
else
  fail "container not running: $TREK_CONTAINER"
fi
backup_volume "trek_data" "trek-data" \
  --exclude='./travel.db*' \
  --exclude='./pre-migrate-*.db' \
  --exclude='./backups' \
  --exclude='./tmp' \
  --exclude='./logs' \
  --exclude='./.jwt_secret'
backup_volume "trek_uploads" "trek-uploads.tar"
"$(dirname "$0")/verify-trek-backup.sh" "$BACKUP_DIR" || fail "trek backup did not verify"

# --- Host bind mounts (config + small user data on /srv).
#     The repo-tracked config dirs (homepage, adguard) are also tar'd because
#     the live state may include runtime changes not yet committed.
BIND_MOUNTS=(
  "/srv/data/vaultwarden:vaultwarden-data"
  "/srv/data/pages:pages-files"
  "/home/khe/homelab/services/core/adguard/config:adguard-config"
  "/home/khe/homelab/services/core/homepage/config:homepage-config"
  "/home/khe/homelab/services/home/mosquitto/config:mosquitto-config"
  "/home/khe/homelab/services/home/pai/config:pai-config"
  "/home/khe/.ssh:ssh-khe"
  "/var/lib/tailscale:tailscale-state"
)

for entry in "${BIND_MOUNTS[@]}"; do
  path="${entry%%:*}"
  name="${entry##*:}"
  if [ ! -e "$path" ]; then
    fail "bind path missing: $path"
    continue
  fi
  echo "-> bind: $path"
  tar_via_alpine "$path" "$name" \
    || fail "tar failed: $path (see ${name}.err)"
done

# --- Home Assistant. The config dir holds .storage (users, tokens, integration
#     credentials) and hand-written YAML; the recorder DB is SQLite written
#     continuously, so it is copied through the .backup API (consistent
#     point-in-time copy of a live DB) and excluded from the tar together
#     with its -wal/-shm journals and the rotating log.
#     It runs in a throwaway container of HA's image, not docker exec: the
#     copy's page cache is charged to the cgroup it runs in, and inside HA's
#     limit that OOM-killed HA. The copy stays in the throwaway's /tmp, off
#     the soft NFS /srv/backups. The volume is mounted rw because a WAL DB
#     needs its -shm writable; mode=ro keeps the dumper off the DB itself.
HA_CONTAINER="homeassistant"
HA_CONFIG="homeassistant_ha_config"
if container_running "$HA_CONTAINER"; then
  echo "-> sqlite: $HA_CONTAINER recorder"
  dump_file="$BACKUP_DIR/homeassistant-recorder.db"
  err_file="$BACKUP_DIR/homeassistant-recorder.err"
  ha_image="$(docker inspect -f '{{.Image}}' "$HA_CONTAINER" 2>/dev/null)"
  if [ -z "$ha_image" ]; then
    fail "recorder backup failed: no image for $HA_CONTAINER from docker inspect"
  # The copy's size goes to stderr and must match the file: uncompressed it has
  # no checksum, and a write-back error on the soft NFS mount shows only then.
  elif { docker run --rm --network none --entrypoint python3 \
           -v "$HA_CONFIG":/config "$ha_image" -c "
import os, shutil, sqlite3, sys
tmp = '/tmp/recorder-backup.db'
src = sqlite3.connect('file:/config/home-assistant_v2.db?mode=ro', uri=True)
dst = sqlite3.connect(tmp)
src.backup(dst)
dst.close(); src.close()
with open(tmp, 'rb') as f:
    shutil.copyfileobj(f, sys.stdout.buffer)
print('copied', os.path.getsize(tmp), file=sys.stderr)
" > "$dump_file"; } 2>"$err_file" \
    && [ "$(stat -c %s "$dump_file")" = "$(sed -n 's/^copied //p' "$err_file")" ]; then
    rm -f "$err_file"
  else
    rm -f "$dump_file"
    fail "recorder backup failed: $HA_CONTAINER (see $(basename "$err_file"))"
  fi
else
  fail "container not running: $HA_CONTAINER"
fi

# Without the recorder DB, dumped above.
backup_volume "$HA_CONFIG" "homeassistant-config" \
  --exclude='home-assistant_v2.db*' \
  --exclude='home-assistant.log*'

# --- VM-local state that lives outside filesystem dirs or needs selective
#     capture. Placed in /srv/backups so Etapp 2 (restic) picks them up
#     without having to visit paths outside the repo.

echo "-> system: crontab khe"
if ! crontab -l > "$BACKUP_DIR/crontab.khe.txt" 2>"$BACKUP_DIR/crontab.err"; then
  fail "crontab -l failed (see crontab.err)"
else
  rm -f "$BACKUP_DIR/crontab.err"
fi

# GitHub Actions self-hosted runner identities. The full dirs contain _diag/
# logs (large, noisy) — capture only the registration + credential files.
# A glob, not a fixed list: a fixed list silently skipped every runner added
# after it was written.
for RUNNER_DIR in "$HOME"/actions-runner*/; do
  RUNNER_DIR="${RUNNER_DIR%/}"
  if [ -f "$RUNNER_DIR/.runner" ]; then
    runner_name="$(basename "$RUNNER_DIR")"
    echo "-> system: $runner_name identity"
    err="$BACKUP_DIR/$runner_name.err"
    if ! tar czf "$BACKUP_DIR/$runner_name.tar.gz" -C "$RUNNER_DIR" \
          .runner .credentials .credentials_rsaparams 2>"$err"; then
      rm -f "$BACKUP_DIR/$runner_name.tar.gz"
      fail "tar failed: $runner_name (see $(basename "$err"))"
    else
      rm -f "$err"
    fi
  fi
done

# --- The estate's work cards, issues of the private khe-meta repo, which a clone
#     does not hold (docs/operational-notes.md#work-cards).
echo "-> export: work cards"
python3 "$(dirname "$0")/export-cards.py" "$HOME/.config/khe/cards-token" \
  "$BACKUP_DIR/cards.json" "$BACKUP_ROOT/.cards-exported" \
  || fail "work cards not exported"

# --- Paperless. Its own exporter writes the database and every document into
#     the export volume, only what changed since last night, in the form its
#     importer reads. Not compressed, for the same reason as TREK's pictures.
#     Last and with a time limit: the exporter waits without end for a stuck
#     worker, which must not cost the other services their backup.
PAPERLESS_CONTAINER="paperless"
if container_running "$PAPERLESS_CONTAINER"; then
  echo "-> export: paperless"
  err_file="$BACKUP_DIR/paperless-export.err"
  if docker exec "$PAPERLESS_CONTAINER" timeout -k 30 30m document_exporter ../export \
       --delete --use-folder-prefix --no-progress-bar >"$err_file" 2>&1; then
    rm -f "$err_file"
    backup_volume "paperless_export" "paperless-export.tar"
    "$(dirname "$0")/verify-paperless-backup.sh" "$BACKUP_DIR" || fail "paperless backup did not verify"
  else
    fail "paperless export failed: $PAPERLESS_CONTAINER (see $(basename "$err_file"))"
  fi
else
  fail "container not running: $PAPERLESS_CONTAINER"
fi

# Also after failed items: nothing more is coming, and the failures are this
# script's own to report.
: > "$FINISHED_MARK" || fail "cannot write $FINISHED_MARK"

# --- Summary ---
DURATION=$(( $(date +%s) - START_TS ))
TOTAL_SIZE=$(du -sh "$BACKUP_DIR" | awk '{print $1}')

echo
echo "=== Summary ==="
echo "Target:   $BACKUP_DIR"
echo "Size:     $TOTAL_SIZE"
echo "Duration: ${DURATION}s"
ls -lh "$BACKUP_DIR"
echo

if [ "${#FAILURES[@]}" -gt 0 ]; then
  echo "FAILURES (${#FAILURES[@]}):" >&2
  printf '  - %s\n' "${FAILURES[@]}" >&2
  exit 1
fi

echo "All backup targets succeeded."
