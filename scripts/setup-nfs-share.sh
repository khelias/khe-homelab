#!/usr/bin/env bash
# Set up NFS share on Proxmox host for ZFS data pool
# Run on the PROXMOX HOST after the ZFS pool is created or imported
set -euo pipefail

DOCKER_VM_IP="192.168.0.11"

echo "=== Setting up NFS share for ZFS data ==="

# 1. Install NFS server
echo "Installing NFS server..."
apt-get install -y nfs-kernel-server

# 2. Create ZFS datasets if they don't exist
# No child datasets under tank/data: the /srv/data export has no crossmnt,
# so the VM would write into tank/data beneath a child's mountpoint anyway.
echo "Ensuring ZFS datasets exist..."
for ds in tank/data tank/backups; do
  zfs list "$ds" >/dev/null 2>&1 || zfs create -p "$ds"
done

# Set mountpoint so everything lives under /srv
zfs set mountpoint=/srv tank 2>/dev/null || true

# 3. The two top folders are the VM user's (UID 1000), who makes the service
# folders in them. Never recursive: on an imported pool everything inside keeps
# its owner, and Loki, for one, cannot start without its own.
chown 1000:1000 /srv/data /srv/backups

# 4. Configure NFS exports (only allow Docker VM)
echo "Configuring NFS exports..."
cat > /etc/exports <<EXPORTS
/srv/data    ${DOCKER_VM_IP}/32(rw,sync,no_subtree_check,no_root_squash)
/srv/backups ${DOCKER_VM_IP}/32(rw,sync,no_subtree_check,no_root_squash)
EXPORTS

# 5. Apply and start
exportfs -ra
systemctl enable --now nfs-kernel-server

echo ""
echo "=== NFS share ready ==="
echo "Exports:"
exportfs -v
echo ""
echo "Next: Mount these shares inside the Docker VM"
echo "  See scripts/mount-nfs-in-vm.sh"
