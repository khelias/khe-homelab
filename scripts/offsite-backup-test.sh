#!/usr/bin/env bash
# Tests how scripts/offsite-backup.sh waits for scripts/backup.sh, with stub
# restic, docker and the rest in a temporary root: it ships a finished local
# backup, and past the limit ships what is there and fails out loud.
#
#   scripts/offsite-backup-test.sh
# The stubs' bodies are meant to expand when a stub runs.
# shellcheck disable=SC2016
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
failures=0

fail() {
  echo "FAIL: $*" >&2
  failures=$((failures + 1))
}

mkdir -p "$tmp/bin"
stub() {
  printf '#!/bin/bash\n%s\n' "$2" > "$tmp/bin/$1"
  chmod +x "$tmp/bin/$1"
}
stub flock 'exit 0'
stub stat 'echo 600'
stub crontab 'exit 0'
stub curl 'printf "%s\n" "$@" > "$T/push"'
stub restic '
echo "restic $*" >> "$T/calls"
case "$1" in backup) exit "${RESTIC_EXIT:-0}" ;; esac'
# The local backup ends while the offsite one waits.
stub sleep '
echo "sleep $*" >> "$T/calls"
[ ! -e "$T/finishes" ] || : > "$TODAY/.finished"'
# Every item of backup.sh fails; what matters is when it says it is finished.
stub docker '
[ ! -e "$BACKUP_DIR_UNDER_TEST/.finished" ] || : > "$T/finished-too-early"
exit 1'

date="$(date +%Y-%m-%d)"
setup() {
  T="$tmp/cases/$1"
  TODAY="$T/root/srv/backups/$date"
  export T TODAY
  mkdir -p "$T/root/srv/backups" "$T/home/homelab" "$T/scripts"
  : > "$T/calls"
  sed -e "s|/srv/|$T/root/srv/|g" -e "s|/tmp/offsite-backup.lock|$T/lock|" \
    "$here/offsite-backup.sh" > "$T/scripts/offsite-backup.sh"
  cp "$here/lib.sh" "$T/scripts/"
  for script in agent-ops.sh offsite-lock-check.sh; do
    printf '#!/bin/sh\necho ok\n' > "$T/scripts/$script"
    chmod +x "$T/scripts/$script"
  done
  for name in RESTIC_REPOSITORY RESTIC_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY; do
    echo "$name=test"
  done > "$T/home/homelab/.env.offsite"
  echo 'HEARTBEAT_URL_OFFSITE=http://kuma.invalid/api/push/x' > "$T/home/homelab/.env.heartbeat"
}
offsite() {
  HOME="$T/home" PATH="$tmp/bin:$PATH" OFFSITE_WAIT_SECONDS=60 \
    bash "$T/scripts/offsite-backup.sh" > "$T/out" 2>&1
}
backup_call() { grep '^restic backup ' "$T/calls" || true; }
waits() { grep -c '^sleep' "$T/calls" || true; }

setup finished
mkdir "$TODAY" && : > "$TODAY/.finished"
offsite || fail "a finished backup: $(tail -1 "$T/out")"
[ "$(waits)" -eq 0 ] || fail "a finished backup: waited"
[[ "$(backup_call)" == *"--tag cron-daily "*"$TODAY "* ]] || fail "a finished backup: $(backup_call)"
grep -qx status=up "$T/push" || fail "a finished backup: heartbeat not up"

setup finishes-later
mkdir "$TODAY" && : > "$T/finishes"
offsite || fail "a backup that ends later: $(tail -1 "$T/out")"
[ "$(waits)" -eq 1 ] || fail "a backup that ends later: $(waits) waits"
[[ "$(backup_call)" == *"--tag cron-daily "*"$TODAY "* ]] || fail "a backup that ends later: $(backup_call)"

# Its own tag: restore-verify.sh and the prune must not take it for a whole one.
setup stuck
mkdir "$TODAY"
if offsite; then fail "a stuck backup passed"; fi
[ "$(waits)" -gt 0 ] || fail "a stuck backup: did not wait"
[[ "$(backup_call)" == *"--tag cron-incomplete "*"$TODAY "*/stories/audio* ]] || fail "a stuck backup not shipped: $(backup_call)"
[[ "$(backup_call)" != *cron-daily* ]] || fail "a stuck backup shipped as a whole one"
grep -qi 'not finished' "$T/out" || fail "a stuck backup: the log does not say so"
grep -qx status=down "$T/push" || fail "a stuck backup: heartbeat not down"
grep -qi 'msg=.*not finished' "$T/push" || fail "a stuck backup: the heartbeat does not say why"

setup never-started
if offsite; then fail "a backup that never started passed"; fi
[[ "$(backup_call)" == *"--tag cron-incomplete "*/stories/audio* ]] || fail "no backup today: the stores not shipped: $(backup_call)"
[[ "$(backup_call)" != *"$TODAY"* ]] || fail "no backup today: a missing folder passed to restic"
grep -qx status=down "$T/push" || fail "no backup today: heartbeat not down"

# --- backup.sh's side -------------------------------------------------------

setup marker
export BACKUP_DIR_UNDER_TEST="$TODAY"
mkdir "$TODAY" && : > "$TODAY/.finished" # from an earlier run today
if HOME="$T/home" PATH="$tmp/bin:$PATH" BACKUP_ROOT="$T/root/srv/backups" \
  bash "$here/backup.sh" > "$T/out" 2>&1; then fail "backup.sh passed with every item failed"; fi
[ ! -e "$T/finished-too-early" ] || fail "backup.sh: says finished while it runs"
[ -e "$TODAY/.finished" ] || fail "backup.sh: does not say it finished: $(tail -1 "$T/out")"

# The rebuild rehearsal fails on a file in the backup that it does not know.
pattern="$(sed -n "s/^NOT_RESTORED='\(.*\)'\$/\1/p" "$here/rehearse-rebuild.sh")"
[[ .finished =~ $pattern ]] || fail "rehearse-rebuild.sh does not know .finished"

if [ "$failures" -ne 0 ]; then
  echo "offsite-backup-test: $failures failed" >&2
  exit 1
fi
echo "offsite-backup-test: ok"
