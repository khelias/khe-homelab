#!/usr/bin/env bash
# Host settings for the Matter server (services/home/matter-server): ufw rules
# and conntrack timeouts. Idempotent; harden-docker-vm.sh calls it, and it runs
# again after the first deploy, once home-internal exists. Why each one:
# docs/operational-notes.md#matter-server.
set -euo pipefail

# Unicast mDNS replies; ufw's own rules already take multicast mDNS.
sudo ufw allow in on eth0 proto udp from fd00::/8 to any port 5353 comment 'matter mdns ula'
sudo ufw allow in on eth0 proto udp from fe80::/10 to any port 5353 comment 'matter mdns link-local'

subnet='' gateway=''
read -r subnet gateway < <(docker network inspect home-internal \
  --format '{{range .IPAM.Config}}{{.Subnet}} {{.Gateway}}{{println}}{{end}}' 2>/dev/null \
  | grep -v ':') || true
if [ -n "$subnet" ] && [ -n "$gateway" ]; then
  sudo ufw allow proto tcp from "$subnet" to "$gateway" port 5580 comment 'matter websocket'
else
  echo "home-internal missing: run this again after the first deploy for the WebSocket rule." >&2
fi

# Matter traffic gets in as replies to the controller's own flows, so those
# flows must outlive the devices' report intervals: upstream asks for 3700 s.
# nf_conntrack loads after systemd-sysctl unless it is loaded at boot.
echo nf_conntrack | sudo tee /etc/modules-load.d/matter.conf > /dev/null
sudo tee /etc/sysctl.d/99-matter.conf > /dev/null <<'SYSCTL'
net.netfilter.nf_conntrack_udp_timeout = 3700
net.netfilter.nf_conntrack_udp_timeout_stream = 3700
SYSCTL
sudo modprobe nf_conntrack
sudo sysctl -p /etc/sysctl.d/99-matter.conf > /dev/null
