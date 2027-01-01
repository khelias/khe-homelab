#!/usr/bin/env bash
# Create ZFS mirror pool from the two 12TB WD Ultrastar drives
# Run on the Proxmox host AFTER installation
# It only looks and prints: disks that already hold a pool get the import
# command, never the create one, which would wipe the only copy of the photos.
set -euo pipefail

if zpool list tank >/dev/null 2>&1; then
  echo "The pool tank is already imported. Nothing to create."
  exit 0
fi

importable="$(zpool import 2>/dev/null || true)"
zfs_disks="$(blkid -t TYPE=zfs_member -o device || true)"
if [ -n "$importable" ] || [ -n "$zfs_disks" ]; then
  cat >&2 <<FOUND
STOP: these disks already hold a ZFS pool. Do not run zpool create on them.

${importable:-ZFS finds no pool it can import, but these partitions carry its labels:
$zfs_disks}

If tank is listed above, bring it back with its data:
  zpool import tank
After a reinstall ZFS says the pool was last in use by another system; once the
old system is gone for good:
  zpool import -f tank
Then: infrastructure/proxmox/README.md, "The data disks survived".
If tank is not listed, or does not import, stop and find out why first.
FOUND
  exit 1
fi

echo "=== Creating ZFS Data Pool ==="

# List available disks
echo "Available disks:"
lsblk -d -o NAME,SIZE,MODEL,SERIAL | grep -v nvme | grep -v loop

echo ""
echo "Looking for WD Ultrastar drives..."

# Find the two HDD devices (excluding NVMe)
# Using disk-by-id for stable device names (best practice)
echo ""
echo "Disk IDs:"
# shellcheck disable=SC2010 # for the operator to read: ls shows each id's -> device
ls -la /dev/disk/by-id/ | grep -E "^.*(ata|scsi)-WDC" | grep -v part

echo ""
echo "=== IMPORTANT ==="
echo "Identify your two WD Ultrastar drives from the list above."
echo "Use the /dev/disk/by-id/ paths for stable naming."
echo ""
echo "Example command (replace with your actual disk IDs):"
echo ""
echo "  zpool create -o ashift=12 \\"
echo "    -O compression=lz4 \\"
echo "    -O atime=off \\"
echo "    -O xattr=sa \\"
echo "    -O acltype=posixacl \\"
echo "    -O recordsize=128k \\"
echo "    tank mirror \\"
echo "    /dev/disk/by-id/ata-WDC_XXXXX_SERIAL1 \\"
echo "    /dev/disk/by-id/ata-WDC_XXXXX_SERIAL2"
echo ""
echo "If zpool create asks for -f, the disks are not empty: stop and look."
echo ""
echo "After pool creation, create datasets:"
echo "  zfs create tank/data"
echo "  zfs create tank/backups"
echo "  zfs set copies=2 tank/backups"
echo ""
echo "Set mountpoint so Docker services find data at /srv:"
echo "  zfs set mountpoint=/srv tank"
echo ""
echo "Then add to Proxmox storage:"
echo "  pvesm add zfspool tank-data -pool tank/data -content images,rootdir"
