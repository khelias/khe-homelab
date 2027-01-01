#!/usr/bin/env bash
# Offsite backup: restic → Cloudflare R2.
# Runs after scripts/backup.sh (cron 03:00) and waits for it to finish, up to
# a limit; past it, ships what is there and fails.
# Reads creds from ~/homelab/.env.offsite (mode 0600, .env.* gitignored).
# One-time setup: see infrastructure/offsite-backup.md.
set -uo pipefail

# Optional heartbeat ping — silently disabled if no URL configured.
# Setup: docs/operational-notes.md#backup-heartbeats. Source format:
#   HEARTBEAT_URL_OFFSITE=http://localhost:3001/api/push/<token>
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
heartbeat_init HEARTBEAT_URL_OFFSITE
INCOMPLETE=""
on_exit() {
  local code=$?
  if [ "$code" -eq 0 ]; then
    heartbeat up "OK"
  else
    heartbeat down "exit=$code${INCOMPLETE:+ $INCOMPLETE}"
  fi
}
trap on_exit EXIT

# Serialize: cron run at 03:00 + a manual run would contend on the restic
# repo lock. flock makes the late-comer exit cleanly instead of aborting
# deep inside restic with a confusing stale-lock trace.
LOCK_FILE="/tmp/offsite-backup.lock"
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  echo "Another offsite-backup run holds $LOCK_FILE — exiting." >&2
  exit 3
fi

ENV_FILE="${HOME}/homelab/.env.offsite"
if [ ! -f "$ENV_FILE" ]; then
  echo "FATAL: missing $ENV_FILE — see infrastructure/offsite-backup.md" >&2
  exit 2
fi
if [ "$(stat -c %a "$ENV_FILE")" != "600" ]; then
  echo "FATAL: $ENV_FILE must be mode 0600" >&2
  exit 2
fi
set -a
# shellcheck source=/dev/null
source "$ENV_FILE"
set +a

: "${RESTIC_REPOSITORY:?not set in $ENV_FILE}"
: "${RESTIC_PASSWORD:?not set in $ENV_FILE}"
: "${AWS_ACCESS_KEY_ID:?not set in $ENV_FILE}"
: "${AWS_SECRET_ACCESS_KEY:?not set in $ENV_FILE}"

TODAY_DIR="/srv/backups/$(date +%Y-%m-%d)"
# The local backup starts an hour earlier and takes minutes, so this waits only
# on a night it is stuck. 30 min ends before restore-verify.yml at 04:00 UTC.
WAIT_LIMIT="${OFFSITE_WAIT_SECONDS:-1800}"
WAITED=0
while [ ! -e "$TODAY_DIR/.finished" ] && [ "$WAITED" -lt "$WAIT_LIMIT" ]; do
  [ "$WAITED" -gt 0 ] || echo "Waiting up to ${WAIT_LIMIT}s for scripts/backup.sh to finish $TODAY_DIR"
  sleep 30
  WAITED=$(( WAITED + 30 ))
done

# An incomplete night has its own tag, so restore-verify.sh, the rehearsal and
# the prune's keep rules go on counting whole ones.
TAG=cron-daily
LOCAL_BACKUP=("$TODAY_DIR")
if [ ! -e "$TODAY_DIR/.finished" ]; then
  TAG=cron-incomplete
  INCOMPLETE="local backup not finished"
  if [ ! -d "$TODAY_DIR" ]; then
    INCOMPLETE="local backup not finished: no folder for today"
    LOCAL_BACKUP=()
  fi
  echo "FAIL: $INCOMPLETE after ${WAITED}s; shipping what is there ($TODAY_DIR)" >&2
fi

echo "=== Offsite backup $(date -Iseconds) ==="
START_TS=$(date +%s)

# Repo must already exist. `restic init` is an intentional one-time step so
# we don't silently create a new repo on broken creds (which would look like
# everything worked right up until restore time).
if ! restic cat config >/dev/null 2>&1; then
  echo "FATAL: repo unreachable or not initialised." >&2
  echo "       Run once: restic init   (after loading $ENV_FILE)" >&2
  exit 2
fi

# Targets:
# - $TODAY_DIR     Etapp 1 output of today only: older dated dirs are in
#                  earlier snapshots already, and carrying them would make
#                  every kept snapshot hold a week of distinct days.
# - ~/homelab      VM-local .env files (not in git) needed for clean rebuild;
#                  .git is redundant (history lives on GitHub);
#                  service config dirs with root-owned files (adguard live
#                  yaml, mosquitto passwd) are captured via
#                  /srv/backups tarballs — excluded here because restic runs
#                  as khe, and one unreadable file makes restic exit 3, which
#                  skips the check below. mosquitto/data is only the
#                  broker's retained-message cache, rebuilt by its clients.
#                  alertmanager/config/secrets is unreadable to khe too and
#                  in no tarball: it is written again from Uptime Kuma and
#                  healthchecks.io (docs/operational-notes.md, "First deploy").
# - /srv/data/stories/audio  the bedtime stories' audio store (estate ADR-031),
#                  kept outside git, so this is its only copy off the VM.
# - $PRINTS        the workshop's print store (estate ADR-055), the same. A file
#                  leaves git only after a run that ended well and counted it.
# A put's temp file in either store goes away while restic reads it, which would
# fail the run.
PRINTS=/srv/data/prints
# Listed before the backup, so every file counted below is in the snapshot.
PRINT_KEYS="$("$(dirname "$0")/agent-ops.sh" --store print-list)" || PRINT_KEYS=
echo "-> restic backup"
if ! restic backup \
       --compression auto \
       --tag "$TAG" \
       --exclude "/srv/data/**/.put.*" \
       --exclude "${HOME}/homelab/.git" \
       --exclude "${HOME}/homelab/services/core/adguard/config" \
       --exclude "${HOME}/homelab/services/home/mosquitto/config" \
       --exclude "${HOME}/homelab/services/home/mosquitto/data" \
       --exclude "${HOME}/homelab/services/observability/alertmanager/config/secrets" \
       ${LOCAL_BACKUP[@]+"${LOCAL_BACKUP[@]}"} \
       "${HOME}/homelab" \
       /srv/data/stories/audio \
       "$PRINTS"; then
  echo "FAIL: restic backup" >&2
  exit 1
fi

# No forget or prune here: the R2 bucket lock refuses deletes outside locks/.
# Pruning is the attended quarterly step in infrastructure/offsite-backup.md.

CHECK_EXIT=0
[ -z "$INCOMPLETE" ] || CHECK_EXIT=1
if [ -n "$PRINT_KEYS" ]; then
  echo "print store: $(wc -l <<< "$PRINT_KEYS") files in the snapshot"
else
  echo "FAIL: the print store could not be listed" >&2
  CHECK_EXIT=1
fi

# Reads one of 28 groups of packs a night, picked by days since the epoch, so
# every pack is read back every four weeks (R2 does not bill egress).
SUBSET=$(( $(date +%s) / 86400 % 28 + 1 ))
echo "-> restic check --read-data-subset=${SUBSET}/28"
if ! restic check --read-data-subset="${SUBSET}/28"; then
  echo "FAIL: restic check reported issues — inspect before next run" >&2
  CHECK_EXIT=1
fi

# A lock rule left off after a prune, or removed, fails the run here.
echo "-> bucket lock"
if ! "$(dirname "$0")/offsite-lock-check.sh" --sentinel; then
  echo "FAIL: bucket lock is off — switch the R2 lock rules back on" >&2
  CHECK_EXIT=1
fi

DURATION=$(( $(date +%s) - START_TS ))
echo
echo "=== Summary ==="
echo "Duration: ${DURATION}s"
restic snapshots --compact | tail -15

if [ "$CHECK_EXIT" -ne 0 ]; then
  exit 1
fi
echo "Offsite backup complete."
