# Architecture

How the homelab fits together: the two paths in, the services and their
domains, the automation that keeps it running and the resilience layers. The
access model is in
[SECURITY.md](SECURITY.md#access-model), the LAN and DNS in
[infrastructure/network/](infrastructure/network/) and the hardware in
[infrastructure/proxmox/](infrastructure/proxmox/).

## Overview

[khe.ee/architecture](https://khe.ee/architecture/) shows in pictures what happens
when a page is opened and when an app, the server or the power fails.

Two independent paths to the same containers:
- **External**: the internet reaches each container directly through Cloudflare Tunnel, on its public hostname. CF Access OTP gates the private apps. Subject to Cloudflare's 100MB upload limit.
- **LAN / Tailscale**: LAN devices, and Tailscale devices through the subnet route to `192.168.0.0/24`, ask AdGuard Home, whose split-horizon DNS rewrites the LAN-served hostnames to `192.168.0.11`, so they hit Nginx Proxy Manager (LAN-only) with the wildcard `*.khe.ee` cert and no upload limit. `draft`, games, pages and TREK have no LAN shortcut and always go through Cloudflare; `dash`, `trips`, `stories` and `status` are Access-gated only from outside.

Proxmox VE (192.168.0.10) is the hypervisor; the Docker VM (192.168.0.11) runs every service, in five stacks:

| Stack | Services |
|-------|----------|
| Core | Nginx Proxy Manager, AdGuard Home and Cloudflare Tunnel (the ingress above), Homepage, Vaultwarden, Uptime Kuma, autoheal |
| Media | Immich, immich-gate, swipe, immich-swipe |
| Apps | Landing Page, games hub, pages, trips, stories, workshop, TREK, Paperless |
| Observability | Loki, Prometheus, Grafana, Alloy, Alertmanager, Umami |
| Home | Home Assistant, Mosquitto, PAI, Matter server |

Which hostname goes where, and which ones Access gates, is in [infrastructure/cloudflare.md](infrastructure/cloudflare.md).

Fast storage (NVMe, 2TB) holds the VM root + DB volumes; bulk storage (ZFS mirror of two 12TB disks, NFS-mounted at `/srv`) holds photos and backups.

## Services

| | Service | Domain | What it does |
|---|---------|--------|-------------|
| 🌐 | **Landing Page** | `khe.ee` | Public family landing page; shared trips under `/r/`, the trip atlas demo under `/trips/`, the published bedtime stories under `/stories/`, the public workshop under `/workshop/` |
| 🏠 | **Homepage** | `dash.khe.ee` | Service dashboard with live widgets (CF Access protected) |
| <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/svg/immich.svg" width="22" /> | **Immich** | `photos.khe.ee` | Photo library with ML tagging (Google Photos replacement) |
| | **swipe** | `swipe.khe.ee` (LAN + Tailscale) | khe-albums' phone triage page for Immich staging albums (khe-albums ADR-002); its runner deploys it to `/srv/data/swipe/app`, nginx passes `/api/` calls the page makes to Immich; not on the Cloudflare Tunnel |
| | **immich-swipe** | none once NPM points `swipe.khe.ee` at `swipe` | The earlier triage frontend, kept until the first period is written from the new page, then retired |
| <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/svg/vaultwarden.svg" width="22" /> | **Vaultwarden** | `vault.khe.ee` | Password manager with Passkey support |
| <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/svg/uptime-kuma.svg" width="22" /> | **Uptime Kuma** | `status.khe.ee` | Service monitoring and alerts (CF Access protected) |
| 🎮 | **games hub** | `games.khe.ee` | Launcher, khe-study (lallipall.ee from its own server block; `/study/` sends visitors there) and khe-ai-adventure (`/adventure/`), auto-deployed from GitHub |
| 🗺️ | **trips** | `trips.khe.ee` | Private family trip atlas, CF Access protected, own GitHub runner; a read-only reader of TREK answers `/api/` |
| 🧳 | **TREK** | `trek.khe.ee` | Trip planner with its own login and second factor, holds the family's trips, in trips' look, which an nginx in front adds ([why](docs/service-choices.md#trip-planner---trek)); pictures and database in local volumes |
| 🗄️ | **Paperless** | `docs.khe.ee` (LAN + Tailscale) | The family's one document base: scans, contracts, bills, statements and our own reports, searchable by what is in them; the workspace agent files there and cannot delete ([why](docs/service-choices.md#document-base---paperless-ngx)) |
| 🌙 | **stories** | `stories.khe.ee` | Unejänku, the family's bedtime stories app, CF Access protected; khe-bunny-tales' runner deploys it, audio in `/srv/data/stories/audio`; `stories-api` under `/api/` takes the children's story requests |
| 🛠️ | **workshop** | `workshop.khe.ee` | Riiul's private room: every print project with its state and the printer's record, CF Access protected; khe-workshop-data's runner deploys it |
| 📝 | **pages** | `pages.khe.ee` | Quick-publish HTML pages; edited at `draft.khe.ee` (CF Access protected) |
| <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/svg/home-assistant.svg" width="22" /> | Home Assistant | `home.khe.ee` (LAN + Tailscale) | House automation: HVAC, grid metering and cameras over local protocols. Deliberately not on the tunnel; the house detail is in the private khe-meta repo |
| | Mosquitto | internal only | MQTT broker for Home Assistant and PAI; on `home-internal` only, publishes no host port |
| | PAI | internal only | Bridges the Paradox alarm panel to MQTT; on `home-internal` only |
| | Matter server | internal only | Matter controller for Home Assistant, reaching Thread devices through the house's Thread border router; host network, its WebSocket open to `home-internal` only |
| <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/svg/adguard-home.svg" width="22" /> | AdGuard Home | LAN + Tailscale | DNS ad-blocking on the LAN + split-horizon DNS; over Tailscale it answers only the `khe.ee` zone |
| <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/svg/nginx-proxy-manager.svg" width="22" /> | Nginx Proxy Manager | LAN only | Reverse proxy + wildcard SSL for LAN traffic |
| <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/svg/cloudflare.svg" width="22" /> | Cloudflare Tunnel | — | Secure external access (no open ports) |
| <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/svg/grafana.svg" width="22" /> | Grafana + Loki + Alloy + Alertmanager | LAN only | Log aggregation for every container, Telegram alerting via Loki ruler |
| <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/svg/prometheus.svg" width="22" /> | Prometheus + node_exporter | internal only | Host metrics in Grafana; disk, memory and OOM alerts to the same Telegram |
| 📈 | **Umami** | `stats.khe.ee` | Visitor statistics of every public site, CF Access protected; the sites load nothing from it, a Worker at the edge sends it each opening ([why](docs/service-choices.md#visitor-statistics---umami)) |
| | autoheal | — | Restarts any container whose healthcheck turns unhealthy |

## Automation

Operational work is kept to a minimum by pushing everything into code and cron.

- **GitOps** — every `docker-compose.yml`, Homepage config and AdGuard config
  is version-controlled here. Rebuilding any service is `git pull && docker compose up -d`.
- **Renovate** — watches every pinned image tag except the estate's own and opens PRs for updates (digests + changelogs).
- **GitHub Actions self-hosted runners** — repo-specific runners on the Docker VM deploy
  `khe-trips` (the trip atlas and the shared trips),
  `khe-bunny-tales` (the stories app), `khe-workshop-data` (the private workshop) and `khe-albums` (the swipe triage page) into `/srv/data/...` directories served by nginx, and `khe-home-assistant` its demo house's dashboard there and its config into Home
  Assistant's config volume.
- **Fetched pages**: `khe-sites` (`khe.ee` and the games launcher), `khe-study` (lallipall.ee, and games.khe.ee/study/ which sends visitors there), `khe-workshop` (khe.ee/workshop) and `khe-retk` (khe.ee/trips)
  commit their built pages to a branch, and git-sync containers in the landing stack fetch them
  within two minutes.
- **Estate images**: `khe-ai-adventure` is built in GitHub-hosted CI and published to
  GHCR; this repo pins the digests and the app's CI moves them in an automerged pin PR,
  so its deploy is a merge here, minutes after the push.
- **OS update reminders** — `scripts/os-status.sh` pushes the Proxmox host's and
  the VM's update state to Uptime Kuma daily, which pages Telegram when a reboot is
  due or an update has waited 30 days, and on the host also when a ZFS pool, a
  disk's SMART verdict or the last scrub's age is bad.
- **Dead-man's switch** — the Loki `Watchdog` (through Alertmanager) and Uptime
  Kuma ping two healthchecks.io checks, which write by e-mail and their own
  Telegram bot when the pings stop
  ([notes](docs/operational-notes.md#dead-mans-switch)).
- **Certificate renewal** — NPM auto-renews the wildcard cert via Cloudflare DNS API. No manual steps;
  the status check reads its end date and an alert comes 25 days before it.
- **Backups** — `scripts/backup.sh` dumps every Postgres DB, copies the Home
  Assistant, Vaultwarden and TREK databases, exports Paperless and the work cards and tars the service configs on a schedule; `scripts/offsite-backup.sh` then
  pushes the set to Cloudflare R2 with `restic` (client-side AES-256), which is what
  makes this 3-2-1. See [infrastructure/offsite-backup.md](infrastructure/offsite-backup.md).

## Resilience

Six layers, each catching what the others miss:

1. **Kernel hang: hardware watchdog.** The Docker VM runs the `watchdog` daemon
   pinging `/dev/watchdog` (Proxmox-emulated iTCO, 30s hardware timeout). If the
   kernel wedges (OOM, I/O lock, driver bug), the hypervisor force-resets the
   VM and Proxmox boots it back up. Conservative config: only pings the device,
   no load/memory/network checks (those cause false-positive reboots on blips).
2. **Unhealthy container: autoheal sidecar.** `willfarrell/autoheal` talks to a
   narrow-scope socket proxy and restarts
   any container whose Docker healthcheck reports `unhealthy`. Fills the gap
   left by `restart: unless-stopped`, which only reacts to full crashes. This
   caught a stuck immich-ml worker the day it was deployed.
3. **Runaway service: Compose resource limits.** Every long-running container
   has conservative memory and CPU limits in its `docker-compose.yml`; media
   and database workloads get larger caps than static web services. This
   keeps one bad process from consuming the whole VM.
4. **Service down: Uptime Kuma + Telegram push.** Kuma watches the services
   with HTTP monitors and takes push heartbeats from the backups and the OS
   update reports; all notify the same Telegram bot (`@khe_homelab_bot`).
   Alert lands on the owner's phone within ~90s. Kuma
   DB is in `backup.sh`, so monitor + notification config survives a VM rebuild.
   The list of monitors is kept in git and the status timer compares Kuma with
   it ([`docs/operational-notes.md`](docs/operational-notes.md#uptime-kuma-monitors)).
5. **Whole homelab or its alerting down: checks from outside.** UptimeRobot
   pings `khe.ee/healthz` every 5 min from outside the home network and
   pushes to its iOS app; healthchecks.io writes by e-mail and Telegram when
   the alerting's heartbeats stop
   ([dead-man's switch](docs/operational-notes.md#dead-mans-switch)). These
   notify when the VM, Proxmox, the home internet or layer 4 itself is down.
6. **Whole homelab down, static copy at the edge.** A Cloudflare Worker in
   front of `khe.ee`, `games.khe.ee` and `lallipall.ee` serves an hourly copy of the static
   sites when the homelab answers 5xx or not at all
   ([estate ADR-016](https://github.com/khelias/khe-architecture/blob/main/decisions/016-static-fallback-at-the-edge.md)). Visitors outside the home network still get the
   pages; the APIs and `/healthz` fail as they should, so layer 5 still
   alerts.
