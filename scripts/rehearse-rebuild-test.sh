#!/usr/bin/env bash
# Tests scripts/rehearse-rebuild.sh with stub systemctl, docker, ping and the
# rest in a temporary root, under bash 3.2 and 5: it brings nothing up with a
# network, and Docker is left off however a run ends.
#
#   scripts/rehearse-rebuild-test.sh
# The stubs' bodies are meant to expand when a stub runs.
# shellcheck disable=SC2016
set -euo pipefail

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
here="$(cd "$(dirname "$0")" && pwd)"
failures=0

fail() {
  echo "FAIL: $*" >&2
  failures=$((failures + 1))
}

# --- stubs ------------------------------------------------------------------

mkdir -p "$tmp/bin"
stub() {
  printf '#!/bin/bash\n%s\n' "$2" > "$tmp/bin/$1"
  chmod +x "$tmp/bin/$1"
}
stub hostname 'cat "$T/hostname"'
stub id 'echo 0'
stub sleep 'exec /bin/sleep 0.05'
stub ip '
echo "ip $*" >> "$T/calls"
case "$*" in
  "link set dev ens18 down") echo 0x1002 > "$T/root/sys/class/net/ens18/flags" ;;
  "link set dev ens18 up") echo 0x1003 > "$T/root/sys/class/net/ens18/flags" ;;
esac'
stub networkctl ':'
stub pgrep '[ -e "$T/shims" ]'
stub timeout 'exit 1'
stub ping '[ "$(cat "$T/root/sys/class/net/ens18/carrier")" = 1 ]'
stub systemctl '
echo "systemctl $*" >> "$T/calls"
case "$1" in
  disable) rm -f "$T/enabled" ;;
  start) : > "$T/active" ;;
  stop) [ -e "$T/unstoppable" ] || rm -f "$T/active" ;;
  is-active)
    case "$3" in docker*) [ -e "$T/active" ] ;; *) [ -e "$T/running" ] ;; esac ;;
esac'
stub systemd-run '
echo "systemd-run $*" >> "$T/calls"
while [ "$1" != /bin/bash ]; do shift; done
exec "$BASH_UNDER_TEST" "${@:2}"'
# A deploy: fails for one stack, or switches the network card on.
stub runuser '
echo "runuser $*" >> "$T/calls"
stack="${*: -1}"
if [ -e "$T/replug-at" ] && [ "$stack" = "$(cat "$T/replug-at")" ]; then
  echo 0x1003 > "$T/root/sys/class/net/ens18/flags"
  /bin/sleep 1
fi
[ ! -e "$T/fail-at" ] || [ "$stack" != "$(cat "$T/fail-at")" ]'
stub docker '
echo "docker $*" >> "$T/calls"
if [ -e "$T/replug-down" ]; then
  case "$*" in
    "compose "*"$(cat "$T/replug-down")"*" down"*)
      echo 0x1003 > "$T/root/sys/class/net/ens18/flags"; /bin/sleep 1 ;;
  esac
fi
case "$*" in
  "compose "*" ps -aq") basename "$(dirname "$3")" ;;
  "inspect -f {{.Name}}"*) for id in "${@:4}"; do echo "/$id running none 0"; done ;;
  "inspect -f"*) echo image ;;
  *"psql"*) echo 30 ;;
esac'
# restic: the snapshot opens or not; what restore is asked for is recorded.
stub restic '
echo "restic $*" >> "$T/calls"
[ ! -e "$T/restic-fails" ] || { echo "Fatal: $(cat "$T/restic-fails")" >&2; exit 1; }
case "$1" in
  snapshots) echo "[{\"time\":\"2026-01-02\",\"short_id\":\"abc\"}]" ;;
  ls) echo /srv/backups/2026-01-02 ;;
  restore) exit 1 ;;
esac'
for name in swapon mkswap fallocate apt-get chown; do
  stub "$name" "echo \"$name \$*\" >> \"\$T/calls\""
done

# --- a fresh root per case ---------------------------------------------------

setup() {
  T="$tmp/cases/$1"
  export T
  mkdir -p "$T/root/sys/class/net/ens18/device" "$T/root/etc" "$T/root/root/rehearsal" \
    "$T/root/srv/data/vaultwarden" "$T/repo/scripts" "$T/repo/services"
  echo rebuild-vm > "$T/hostname"
  echo 0 > "$T/root/sys/class/net/ens18/carrier"
  echo 0x1003 > "$T/root/sys/class/net/ens18/flags"
  : > "$T/calls"
  : > "$T/enabled"
  : > "$T/root/etc/fstab"
  cp "$here/deploy-order.sh" "$here/deploy-stacks.sh" "$here/lib.sh" "$T/repo/scripts/"
  for script in verify-trek-backup.sh verify-paperless-backup.sh; do
    printf '#!/bin/bash\n' > "$T/repo/scripts/$script"
    chmod +x "$T/repo/scripts/$script"
  done
  cp -R "$here/../services/." "$T/repo/services/"
  script="$T/repo/scripts/rehearse-rebuild.sh"
  sed -e "s|^prefix=\$|prefix=$T/root|" -e "s|^console=.*|console=$T/console|" \
    -e 's|^network_wait_tries=.*|network_wait_tries=6|' \
    -e 's|^health_wait_tries=.*|health_wait_tries=2|' \
    -e 's|^replug_wait_tries=.*|replug_wait_tries=2|' \
    "$here/rehearse-rebuild.sh" > "$script"
  [ "$(grep -cE "^(prefix=$T/root|console=$T/console|network_wait_tries=6|health_wait_tries=2|replug_wait_tries=2)\$" "$script")" -eq 5 ] ||
    { echo "the copy's constants were not rewritten" >&2; exit 1; }
  : > "$T/console"
  : > "$T/root/root/rehearsal/fetched"
  echo 2026-01-02 > "$T/root/root/rehearsal/backup.date"
  python3 - "$T/root/srv/data/vaultwarden/db.sqlite3" <<'PY'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
open(sys.argv[1].replace("db.sqlite3", "rsa_key.pem"), "w").write("x")
for table in ("users", "ciphers"):
    db.execute("CREATE TABLE %s (x)" % table)
    db.execute("INSERT INTO %s VALUES (1)" % table)
db.commit()
PY
  log="$T/root/var/log/rehearse-rebuild.log"
}

# run <command>: sets code.
run() {
  code=0
  PATH="$tmp/bin:$PATH" "$BASH_UNDER_TEST" "$script" "$1" > "$T/out" 2>&1 || code=$?
}

assert_docker_off() {
  [ ! -e "$T/active" ] || fail "$1: Docker is still running"
  [ ! -e "$T/enabled" ] || fail "$1: Docker is still enabled"
}
logged() { grep -qF -- "$2" "$log" || fail "$1: the log lacks '$2'"; }
not_called() { ! grep -qE -- "$2" "$T/calls" || fail "$1: '$2' was called"; }

# --- cases -------------------------------------------------------------------

cases() {
  setup "wrong-host"
  echo docker-vm > "$T/hostname"
  for command in start fetch __start __fetch; do
    run "$command"
    [ "$code" -ne 0 ] || fail "wrong host: $command ran"
  done
  [ ! -s "$T/calls" ] || fail "wrong host: something was called"

  setup "network-there"
  : > "$T/active"
  echo 1 > "$T/root/sys/class/net/ens18/carrier"
  run start
  logged "network there" "the network is still there, nothing was started"
  logged "network there" "start: FAIL"
  not_called "network there" "systemctl start|^runuser|compose"
  assert_docker_off "network there"

  setup "no-fetch"
  rm "$T/root/root/rehearsal/fetched"
  run start
  [ "$code" -ne 0 ] || fail "no fetch: start ran"
  not_called "no fetch" "systemd-run|systemctl start"

  setup "offline-pass"
  run start
  logged "offline" "start: PASS"
  [ "$code" -eq 0 ] || fail "offline: exit $code"
  assert_docker_off "offline"
  [ "$(grep -nm1 'ip link set dev ens18 down' "$T/calls" | cut -d: -f1)" -lt \
    "$(grep -nm1 'systemctl start docker' "$T/calls" | cut -d: -f1)" ] ||
    fail "offline: Docker started before the card was off"
  [ "$(grep -c '^runuser ' "$T/calls")" -ge 20 ] || fail "offline: not every stack was brought up"

  setup "deploy-fails"
  echo home/mosquitto > "$T/fail-at"
  run start
  logged "deploy fails" "FAIL: up home/mosquitto"
  logged "deploy fails" "pass: up observability/alloy"
  logged "deploy fails" "start: FAIL"
  assert_docker_off "deploy fails"

  setup "replug"
  echo core/adguard > "$T/replug-at"
  run start
  logged "replug" "THE NETWORK CARD WAS SWITCHED ON"
  logged "replug" "start: FAIL"
  not_called "replug" "deploy-stacks.sh stack observability/alloy"
  assert_docker_off "replug"

  setup "replug-while-stopping"
  echo observability/alloy > "$T/replug-down"
  run start
  logged "replug while stopping" "THE NETWORK CARD WAS SWITCHED ON"
  assert_docker_off "replug while stopping"

  setup "containers-left"
  : > "$T/shims"
  run __start
  logged "containers left" "Do NOT connect the card"
  not_called "containers left" "ip link set dev ens18 up"

  setup "already-running"
  : > "$T/running"
  : > "$T/active"
  run start
  [ "$code" -ne 0 ] || fail "already running: start ran"
  not_called "already running" "systemctl stop|systemd-run"

  setup "unstoppable"
  : > "$T/unstoppable"
  : > "$T/active"
  run __start
  logged "unstoppable" "Do NOT connect the card"
  ! grep -qF "SAFE: CONNECT" "$log" || fail "unstoppable: said it is safe"

  setup "bad-keys"
  echo "wrong password or no key found" > "$T/restic-fails"
  mkdir -p "$T/root/run"
  echo 'export RESTIC_PASSWORD=not-a-real-one' > "$T/root/run/rehearse-rebuild.env"
  run __fetch
  logged "bad keys" "the backup did not open"
  [ ! -e "$T/root/run/rehearse-rebuild.env" ] || fail "bad keys: the keys were kept"
  [ ! -e "$T/root/root/rehearsal/fetched" ] || fail "bad keys: marked as fetched"
  ! grep -qF not-a-real-one "$log" "$T/out" || fail "bad keys: a secret was printed"
  assert_docker_off "bad keys"

  setup "no-network-for-backup"
  echo "dial tcp: lookup failed" > "$T/restic-fails"
  mkdir -p "$T/root/run"
  : > "$T/root/run/rehearse-rebuild.env"
  run __fetch
  logged "no network for backup" "check the network"
  [ -e "$T/root/run/rehearse-rebuild.env" ] || fail "no network for backup: the keys were thrown away"

  setup "restore-list"
  mkdir -p "$T/root/run" "$T/root/var/lib/docker/containers/left"
  : > "$T/root/run/rehearse-rebuild.env"
  run __fetch
  logged "restore list" "FAIL: restore from the backup"
  logged "restore list" "fetch: FAIL"
  grep -q -- '--include /srv/backups/2026-01-02/immich-postgres.dump' "$T/calls" ||
    fail "restore list: the dump is not asked for"
  not_called "restore list" "restic restore.*(ssh|tailscale|runner|crontab)"
  [ ! -e "$T/root/var/lib/docker/containers/left" ] || fail "restore list: a container was left"
  assert_docker_off "restore list"
}

shells=(/bin/bash)
[ "$(command -v bash)" -ef /bin/bash ] || shells+=("$(command -v bash)")
for BASH_UNDER_TEST in "${shells[@]}"; do
  export BASH_UNDER_TEST
  rm -rf "$tmp/cases"
  cases
done

[ "$failures" -eq 0 ] || { echo "$failures failures" >&2; exit 1; }
echo "rehearse-rebuild: all cases pass"
