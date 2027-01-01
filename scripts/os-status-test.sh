#!/usr/bin/env bash
# Tests the disk part of scripts/os-status.sh with a stub smartctl that acts as
# smartmontools' sources read: --scan names a SATA disk `-d scsi`, whose
# health answer never fails, and --scan-open names the type it opened with.
#
#   scripts/os-status-test.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
failures=0

fail() {
  echo "FAIL: $*" >&2
  failures=$((failures + 1))
}

mkdir -p "$tmp/bin" "$tmp/boot" "$tmp/state"
echo 'PRETTY_NAME="Test OS"' > "$tmp/os-release"
stub() {
  printf '#!/bin/bash\n%s\n' "$2" > "$tmp/bin/$1"
  chmod +x "$tmp/bin/$1"
}
stub apt 'exit 0'
stub zpool 'exit 1'
# shellcheck disable=SC2016 # expands when the stub runs
stub curl 'printf "%s\n" "$@" > "$T/push"'
# $T/disks: one line per disk, "<device> <real type> <exit status of -H>";
# the type "dead" does not open.
# shellcheck disable=SC2016
stub smartctl '
case "$1" in
  --scan)
    while read -r dev type _; do
      [ "$type" = nvme ] || type=scsi
      echo "$dev -d $type # $dev, device"
    done < "$T/disks" ;;
  --scan-open)
    while read -r dev type _; do
      if [ "$type" = dead ]; then
        echo "# $dev -d scsi # $dev, SCSI device open failed: No such device"
      else
        echo "$dev -d $type # $dev [SAT], ATA device"
      fi
    done < "$T/disks" ;;
  -H)
    while read -r dev type rc; do
      [ "$dev" = "$2" ] || continue
      [ "$type" != dead ] || exit 2
      [ "$4" = "$type" ] || exit 0
      exit "$rc"
    done < "$T/disks"
    exit 1 ;;
esac'
echo 'OS_STATUS_PUSH_URL=http://kuma.invalid/api/push/x' > "$tmp/os-status.env"

# check <name> <failing> <unreadable> <up|down> <disk lines>
check() {
  printf '%s\n' "$5" > "$tmp/disks"
  T="$tmp" PATH="$tmp/bin:$PATH" OS_STATUS_BOOT_DIR="$tmp/boot" \
    OS_STATUS_REBOOT_FLAG="$tmp/none" OS_STATUS_OS_RELEASE="$tmp/os-release" \
    OS_STATUS_STATE_DIR="$tmp/state" OS_STATUS_CONFIG="$tmp/os-status.env" \
    bash "$here/os-status.sh" "$tmp/out.json" || { fail "$1: the script failed"; return; }
  grep -q "\"smartFailingDisks\": $2," "$tmp/out.json" || fail "$1: $(grep smartFailing "$tmp/out.json")"
  grep -q "\"smartUnreadableDisks\": $3\$" "$tmp/out.json" || fail "$1: $(grep smartUnreadable "$tmp/out.json")"
  grep -qx "status=$4" "$tmp/push" || fail "$1: pushed $(grep status= "$tmp/push")"
}

check "healthy disks" 0 0 up "/dev/sda sat 0
/dev/nvme0 nvme 0"
check "a failing SATA disk" 1 0 down "/dev/sda sat 8
/dev/sdb sat 0
/dev/nvme0 nvme 0"
check "a failing NVMe disk" 1 0 down "/dev/sda sat 0
/dev/nvme0 nvme 8"
check "a disk that does not open" 0 1 up "/dev/sda sat 0
/dev/sdb dead 0"
check "a disk whose SMART command fails" 0 1 up "/dev/sda sat 4"

if [ "$failures" -ne 0 ]; then
  echo "os-status-test: $failures failed" >&2
  exit 1
fi
echo "os-status-test: ok"
