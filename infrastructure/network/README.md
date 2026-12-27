# Network Architecture

## Local Network
- Gateway: UniFi Cloud Gateway Ultra (192.168.0.1), managed in UniFi Network;
  Wi-Fi from a U6-LR access point
- Chain: ONT -> Cloud Gateway Ultra -> unmanaged gigabit switches -> the
  server (Proxmox .10, Docker VM .11), a PoE switch for the cameras, and the
  U6-LR on a PoE injector. Room layout and device addresses are in the private
  house docs
- Subnet: 192.168.0.0/24
- DHCP range: 192.168.0.100–254; the static block below .100 holds the
  infrastructure and the cameras
- Several house devices answer from inside the DHCP range rather than the
  static block, and Home Assistant addresses them by IP. Each has a fixed IP
  (DHCP reservation by MAC) in UniFi Network
- Proxmox host: 192.168.0.10
- Docker VM: 192.168.0.11. The VM and Proxmox resolve through the gateway
  (192.168.0.1), so the gateway must answer DNS or the tunnel drops
- Connection: CAT5e/CAT6 gigabit LAN

## DNS Strategy (Split-Horizon)
- **External**: Cloudflare DNS for khe.ee → Cloudflare Tunnel
- **Internal**: AdGuard Home as local DNS, per-host `*.khe.ee` rewrites → 192.168.0.11 (no wildcard)
  - Local traffic stays local (no hairpin NAT)
  - Router DHCP DNS: 192.168.0.11 only, never a secondary. Clients race two
    servers in parallel and Cloudflare usually wins, which silently bypasses
    filtering. Upstream DoH happens inside AdGuard.

## Cloudflare Tunnel Routing

The tunnel routes directly to Docker containers; LAN traffic goes via NPM.
The routing table lives in [`../cloudflare.md`](../cloudflare.md) and is not
duplicated here.

## LAN-Only Services (not exposed via tunnel)

| Service             | IP:Port                  |
|---------------------|--------------------------|
| AdGuard Home        | 192.168.0.11:8080        |
| Nginx Proxy Manager | 192.168.0.11:81 (admin)  |
| Proxmox             | 192.168.0.10:8006        |
| Grafana             | 192.168.0.11:3030        |
| Home Assistant      | 192.168.0.11:8123 (`home.khe.ee`) |
| swipe               | `swipe.khe.ee` via NPM (no host port; `immich-swipe` until retired) |
| Paperless           | `docs.khe.ee` via NPM (no host port) |

Homepage and Immich publish no host port either (`dash.khe.ee`,
`photos.khe.ee` via NPM). Mosquitto and PAI have none and sit on the
`home-internal` Docker network with Home Assistant, off `proxy`. The Matter
server is on the host network, its WebSocket on the `home-internal` gateway.

## IPv6 and Thread
- The LAN carries IPv6 unique local addresses (ULA) from the gateway's router
  advertisements
- The Google TV Streamer is the house's Thread border router; its router
  advertisements give docker-vm a route to the Thread prefix, which the
  Matter server uses to reach Thread devices
- ufw on docker-vm admits unicast mDNS from the LAN's IPv6 prefixes for the
  Matter server ([notes](../../docs/operational-notes.md#matter-server))

## Remote Access (Tailscale VPN)

Tailscale mesh VPN on the Docker VM provides remote access to the entire LAN.
See `../tailscale.md` for setup details.

- SSH: `ssh khe@docker-vm` (MagicDNS)
- Subnet route: 192.168.0.0/24 → all LAN services accessible remotely
- No open ports on the router
