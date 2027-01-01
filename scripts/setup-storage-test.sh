#!/usr/bin/env bash
# Tests create-zfs-pool.sh, setup-nfs-share.sh and mount-nfs-in-vm.sh with
# stub commands in a temporary root: a pool that is already on the disks is
# never offered a `zpool create`, and no service folder in it changes owner.
#
#   scripts/setup-storage-test.sh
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
for name in apt-get exportfs systemctl mount df; do stub "$name" 'exit 0'; done
stub lsblk 'echo "sda 10.9T WDC"'
stub sudo 'exec "$@"'
stub chown 'echo "chown $*" >> "$T/calls"'
# install -d -o <user> -g <group> <dir>: made here, its owner only recorded.
stub install 'echo "install $*" >> "$T/calls"; mkdir -p "${@: -1}"'
# $T/imported: the pool is in use. $T/importable: what `zpool import` lists.
stub zpool '
echo "zpool $*" >> "$T/calls"
case "$*" in
  "list tank"|"list -H tank"|"list -H -o name tank") [ -e "$T/imported" ] ;;
  import) [ -e "$T/importable" ] && cat "$T/importable" || { echo "no pools available to import" >&2; exit 1; } ;;
  *) exit 1 ;;
esac'
stub blkid '[ -e "$T/zfs-disks" ] && cat "$T/zfs-disks" || exit 2'
stub zfs '
echo "zfs $*" >> "$T/calls"
case "$1" in
  list) [ -d "$T/root/srv/${2#tank/}" ] ;;
  create) mkdir -p "$T/root/srv/${3#tank/}" ;;
esac'

setup() {
  T="$tmp/cases/$1"
  export T
  mkdir -p "$T/root/etc" "$T/root/srv" "$T/root/dev/disk/by-id" "$T/scripts"
  : > "$T/root/dev/disk/by-id/ata-WDC_TEST"
  : > "$T/root/etc/fstab"
  : > "$T/calls"
  for script in create-zfs-pool setup-nfs-share mount-nfs-in-vm; do
    sed -e "s|/srv/|$T/root/srv/|g" -e "s|/etc/|$T/root/etc/|g" \
      -e "s|ls -la /dev/|ls -la $T/root/dev/|" "$here/$script.sh" > "$T/scripts/$script.sh"
  done
  echo 'exit 0' > "$T/scripts/setup-vm-updates.sh"
}
# run <script>: output in $T/out, its status returned.
run() { USER=khe PATH="$tmp/bin:$PATH" bash "$T/scripts/$1.sh" > "$T/out" 2>&1; }
offers_create() { grep -q 'zpool create -o' "$T/out"; }

# --- create-zfs-pool.sh ------------------------------------------------------

setup new-disks
run create-zfs-pool || fail "new disks: the script failed"
offers_create || fail "new disks: no zpool create command"

setup surviving-pool
printf '   pool: tank\n  state: ONLINE\n' > "$T/importable"
if run create-zfs-pool; then fail "a surviving pool: passed as if the pool were there"; fi
if offers_create; then fail "a surviving pool: zpool create offered over it"; fi
grep -q 'zpool import' "$T/out" || fail "a surviving pool: no import command"

setup imported-pool
: > "$T/imported"
run create-zfs-pool || fail "an imported pool: the script failed"
if offers_create; then fail "an imported pool: zpool create offered over it"; fi

# One half of the pool, or labels ZFS cannot read, lists nothing to import.
setup damaged-pool
echo /dev/sda1 > "$T/zfs-disks"
if run create-zfs-pool; then fail "ZFS labels but no pool: passed"; fi
if offers_create; then fail "ZFS labels but no pool: zpool create offered"; fi

if grep -rhE '^zpool ' "$tmp"/cases/*/calls | grep -vxE 'zpool (list.*|import)'; then
  fail "create-zfs-pool.sh ran a zpool command that is not read-only"
fi

# --- setup-nfs-share.sh ------------------------------------------------------

setup nfs-new
run setup-nfs-share || fail "new datasets: the script failed: $(tail -1 "$T/out")"
top_only() { [ "$(grep '^chown' "$T/calls")" = "chown 1000:1000 $T/root/srv/data $T/root/srv/backups" ]; }
top_only || fail "new datasets not given to the VM user"

setup nfs-existing
mkdir -p "$T/root/srv/data/loki" "$T/root/srv/backups/2026-01-02"
run setup-nfs-share || fail "existing datasets: the script failed"
top_only || fail "not only the two top folders: $(grep '^chown' "$T/calls")"
grep -q "^$T/root/srv/data " "$T/root/etc/exports" || fail "existing datasets: not exported"

# --- mount-nfs-in-vm.sh ------------------------------------------------------

setup vm-new
mkdir -p "$T/root/srv/data" "$T/root/srv/backups"
run mount-nfs-in-vm || fail "VM, new data: the script failed: $(tail -1 "$T/out")"
for name in immich immich/upload; do
  grep -qx "install -d -o khe -g khe $T/root/srv/data/$name" "$T/calls" || fail "VM: new folder $name not khe's"
done

setup vm-existing
mkdir -p "$T/root/srv/data/loki" "$T/root/srv/data/immich/upload" "$T/root/srv/backups"
run mount-nfs-in-vm || fail "VM, existing data: the script failed"
if grep -qE '^(chown|install)' "$T/calls"; then fail "VM: existing folders changed owner: $(cat "$T/calls")"; fi

if [ "$failures" -ne 0 ]; then
  echo "setup-storage-test: $failures failed" >&2
  exit 1
fi
echo "setup-storage-test: ok"
