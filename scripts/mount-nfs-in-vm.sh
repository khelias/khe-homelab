#!/usr/bin/env bash
# Mount Proxmox NFS shares inside the Docker VM
# Run INSIDE the Docker VM
set -euo pipefail

PROXMOX_IP="192.168.0.10"

echo "=== Mounting NFS shares from Proxmox ==="

# 1. Install NFS client
echo "Installing NFS client..."
sudo apt-get install -y nfs-common

# 2. Create mount points
sudo mkdir -p /srv/data /srv/backups

# 3. Add to fstab for persistent mounts
echo "Adding NFS mounts to /etc/fstab..."

# Check if already in fstab
if ! grep -q "${PROXMOX_IP}:/srv/data" /etc/fstab; then
  cat <<FSTAB | sudo tee -a /etc/fstab
# Proxmox ZFS data pool via NFS
${PROXMOX_IP}:/srv/data    /srv/data    nfs  defaults,_netdev,soft,timeo=150  0  0
${PROXMOX_IP}:/srv/backups /srv/backups nfs  defaults,_netdev,soft,timeo=150  0  0
FSTAB
fi

# 4. Mount now
sudo mount -a

# 5. Verify
echo ""
echo "=== Mount verification ==="
df -h /srv/data /srv/backups
echo ""
echo "Test write access:"
sudo touch /srv/data/.nfs-test && sudo rm /srv/data/.nfs-test && echo "  /srv/data: OK"
sudo touch /srv/backups/.nfs-test && sudo rm /srv/backups/.nfs-test && echo "  /srv/backups: OK"
echo ""
# 6. Create data subdirectories on the NFS mount. Only a new one gets an owner:
# on an imported pool each service's files already have theirs.
echo "Creating missing data directories on NFS..."
for dir in /srv/data/immich /srv/data/immich/upload; do
  [ -d "$dir" ] || sudo install -d -o "$USER" -g "$USER" "$dir"
done

echo "NFS mounts ready. Docker services can now use /srv/data/*"

# 7. Docker after the NFS mounts, unattended upgrades, OS status timer
SETUP_UPDATES="$(dirname "$0")/setup-vm-updates.sh"
[ -f "$SETUP_UPDATES" ] || { echo "Missing $SETUP_UPDATES" >&2; exit 1; }
sudo bash "$SETUP_UPDATES"
