# Service choices

Why this homelab runs the software it does. Each entry compares the active
choice to the realistic alternatives at decision time, names the constraint
that drove the pick, and lists the conditions that would force a re-evaluation.

This is not a feature exhaustive vendor matrix. It is *our* reasoning for
*our* constraints. Generic comparisons exist on the open web; this doc only
captures what is non-obvious from the code or the standard reviews.

## Constraints that drive every choice

These are the recurring tiebreakers — when two services are otherwise
comparable, the one that scores better on these wins.

1. **Single-VM Docker host.** No Kubernetes, no multi-node clusters. Anything
   requiring a control plane or 4+ companion containers per service has a
   high bar to clear.
2. **Family + small-scale.** 2-5 active users. Throughput-optimised
   solutions (vLLM, Seafile's deduped sync) gain little; UX and mobile apps
   matter more.
3. **Low-touch operations.** Renovate-driven image bumps, no manual
   patch days. Services that need hand-tuning per release lose points.
4. **ZFS-mirror NFS bulk storage at `/srv`.** Anything that wants to manage
   its own storage backend (object stores, custom block formats) fights
   the existing layout.
5. **EU data sovereignty preference.** Not absolute, but breaks ties.
6. **Public-repo blast radius.** Every config and `compose.yml` is in a
   public repo. Anything storing identifiers, MACs, or creds in plain
   YAML loses points unless a clean `.env` split exists.
7. **Mature open source over commercial freemium.** Paywalls behind hardware
   transcoding, sync limits, or "team features" are brittle long-term
   commitments that age poorly.

## Index

| Category              | Active choice         | Confidence | Last reviewed |
|-----------------------|-----------------------|-----------:|---------------|
| DNS blocker           | AdGuard Home          | High       | 2026-05-05    |
| Reverse proxy (LAN)   | Nginx Proxy Manager   | Medium     | 2026-05-05    |
| External tunnel       | Cloudflare Tunnel     | High       | 2026-05-05    |
| Static fallback       | Cloudflare Workers    | Medium     | 2026-10-20    |
| Mesh VPN              | Tailscale             | High       | 2026-05-05    |
| Password manager      | Vaultwarden           | High       | 2026-05-05    |
| Photo management      | Immich                | High       | 2026-05-05    |
| Trip planner          | TREK                  | Medium     | 2026-12-16    |
| Photo triage UI       | Immich Swipe          | Medium     | 2026-11-24    |
| Media server          | Jellyfin, removed 2026-10 | —      | 2026-10-01    |
| Audiobook server      | Audiobookshelf, removed 2026-10 | — | 2026-10-01   |
| Cloud / file sync     | Nextcloud, removed 2026-10 | —     | 2026-10-01    |
| Document base         | Paperless-ngx         | Medium     | 2026-12-27    |
| LLM serving           | Ollama, removed 2026-10 | —        | 2026-10-01    |
| Workflow automation   | n8n, removed 2026-10  | —          | 2026-10-01    |
| Ad-hoc page publishing| dufs (+ nginx)        | Medium     | 2026-10-01    |
| Offsite backup        | restic → R2, bucket lock | High    | 2026-11-26    |
| Visitor statistics    | Umami                 | Medium     | 2027-01-01    |
| Uptime monitoring     | Uptime Kuma           | High       | 2026-05-05    |
| Logs and log alerts   | Loki + Alloy + Grafana| Medium     | 2026-10-01    |
| Metrics and host alerts | Prometheus + node_exporter | High | 2026-11-29    |
| Dead-man's switch     | healthchecks.io (hosted) | Medium  | 2026-11-27    |
| Dashboard             | Homepage              | High       | 2026-05-05    |
| Hypervisor            | Proxmox VE            | High       | 2026-05-05    |
| Workspace agent       | agent-vm + Remote Control | Medium     | 2026-11-14    |
| Container auto-heal   | autoheal              | High       | 2026-11-23    |
| Dependency updates    | Renovate              | High       | 2026-05-05    |
| House automation      | Home Assistant (Container) | High  | 2026-09-13    |
| MQTT broker           | Mosquitto (see House automation) | — | 2026-10-02 |
| Alarm panel bridge    | PAI (see House automation) | —     | 2026-10-02    |
| Matter controller     | Open Home Foundation Matter Server | High | 2026-11-29 |

`Confidence` reflects how stable the choice is given current constraints —
**High** = no realistic reason to migrate, **Medium** = working but a known
contender exists, **Low** = actively considering replacement.

---

## DNS blocker — AdGuard Home

### Alternatives considered

| Tool          | Notable strengths                                                       | Why not for us                                                       |
|---------------|-------------------------------------------------------------------------|----------------------------------------------------------------------|
| **AdGuard Home** | Built-in DoH/DoT/DoQ upstream + server, per-client filters, modern UI, single binary | (selected)                                                           |
| Pi-hole       | Largest community, longest history, v6 modernised the stack             | DoH upstream still requires `cloudflared` sidecar; per-client UX worse |
| Technitium    | Recursive DNS resolver included, multi-node clustering, advanced zones  | Heavier RAM, overkill for single-LAN home; less polished UI          |
| Blocky        | Lightest footprint (~30 MB), fastest, YAML config                       | No GUI; stats/query log thinner; per-client filters need restarts    |

### Why AdGuard

- **Built-in DoH upstream** matters because the LAN router points at AdGuard
  as primary DNS, no fallback ([infrastructure/network/README.md](../infrastructure/network/README.md)).
  Encrypted upstream without a `cloudflared` sidecar reduces moving parts.
- **Per-client filtering** is the path for parental controls (kids' devices
  filter adult content + safesearch, while adults are unfiltered). Pi-hole
  and Blocky require workarounds; AdGuard treats it as first-class.
- **DNSSEC + DoH/DoT/DoQ server** built in — useful if we ever expose DNS
  externally for travel devices.
- **Filter list pipeline handles overlap automatically** — running OISD big
  alongside Hagezi Pro Plus and Hagezi TIF is not redundant; AdGuard
  deduplicates rules at load time, and the lists are philosophically
  different (OISD = compatibility-first, Hagezi = aggressive precision).

### When we'd revisit

- AdGuard Home goes commercial-only or stagnates (project is healthy as of
  2026-05; multiple releases per quarter, active maintainer team).
- We need to multi-master DNS across sites (would push us to Technitium).
- Memory pressure on the Docker VM forces shedding 200+ MB (Blocky becomes
  attractive, but at the cost of per-client UX).

### Tuning notes

Live config-specific tuning lives in [operational-notes.md](operational-notes.md#adguard-home).
The non-obvious calls:

- Upstream: Cloudflare DoH + DNS4EU Protective DoH, `parallel` mode.
  Quad9 was dropped 2026-05-05 (see commit `630b6ee`) due to
  [AdGuardHome#8014](https://github.com/AdguardTeam/AdGuardHome/issues/8014).
- `cache_optimistic: true` smooths over upstream blips invisibly.
- `ratelimit: 100` per-/24 — bumped from default 20 because browser
  preconnect bursts on multi-tab Safari/Chrome trip the lower limit.
- `safebrowsing_enabled: true` (one word — `safe_browsing_enabled` is a
  silent no-op). `parental_enabled: false` global; per-client lookups will
  be wired separately when kids' device IDs are stable.

---

## Reverse proxy (LAN) — Nginx Proxy Manager

### Alternatives considered

| Tool          | Notable strengths                                                | Why not for us                                                          |
|---------------|------------------------------------------------------------------|-------------------------------------------------------------------------|
| **NPM**       | GUI for issuing wildcard LE certs, simple per-host configuration | (selected)                                                              |
| Caddy         | Auto-HTTPS in 3 lines, smallest footprint, plain Caddyfile in git | No GUI; less ergonomic for adding hosts under time pressure              |
| Traefik       | Native Docker label discovery, no per-host config drift          | Steepest learning curve; YAML/labels harder to debug than NPM's GUI     |
| SWAG          | Linuxserver.io ecosystem; bundled fail2ban                       | Bundles cert + proxy + fail2ban — coupling we don't want                 |

### Why NPM

- **The LAN hosts sit behind one wildcard `*.khe.ee` cert** issued via Cloudflare
  DNS-01. NPM's GUI handles this in 3 clicks; doing the same in Caddy
  requires the Cloudflare DNS plugin and cert bookkeeping by hand.
- **Per-host upload limits** (photos at unlimited body size + 600s
  timeouts) are a checkbox in NPM, a stanza in Caddy.
- **Audit trail through the GUI** matters when troubleshooting at 23:00 —
  reading nginx error logs through NPM's "View Log" is faster than `docker
  logs` + grep.
- We pay one one-time cost (`npm_data` SQLite volume isn't in version
  control) for daily ops convenience.

### Confidence: Medium, not High

If we ever migrate to label-driven discovery (e.g., adding 10+ services
quickly during a rebuild), Traefik's Docker provider becomes very
attractive. NPM's GUI workflow is great for a stable fleet; it adds
friction during high-churn periods.

### When we'd revisit

- Service count crosses ~20 LAN-exposed hosts.
- We add a second Docker host and want centralised proxy state.
- Cloudflare DNS-01 stops being an option (forces manual cert renewals).

---

## External tunnel — Cloudflare Tunnel

### Alternatives considered

| Tool                | Notable strengths                                              | Why not for us                                                    |
|---------------------|----------------------------------------------------------------|-------------------------------------------------------------------|
| **Cloudflare Tunnel** | Free, no open ports, Access OTP, anycast DDoS, integrates with existing CF DNS | (selected)                                                        |
| Tailscale Funnel    | No CF dependency, Tailscale-native                             | Per-account bandwidth caps; no Access-equivalent OTP gate         |
| frp / rathole       | Self-hosted, no third party                                    | Need a public VPS endpoint = recurring cost + DDoS exposure        |
| Plain port-forward  | Simplest                                                       | Open ports on home router; ISP CGNAT may block; no DDoS shielding |

### Why CF Tunnel

- **`khe.ee` DNS already on Cloudflare** — choosing CF Tunnel means one
  vendor, one auth surface, one set of certs (CF edge cert).
- **CF Access** gates `dash.khe.ee`, `trips.khe.ee`, `draft.khe.ee`
  with email OTP. Replacing this with self-hosted equivalents (Authelia,
  Authentik) is real work for a 3-route gate.
- **Zero open ports** on the home router — single biggest win for
  attack-surface reduction.

### When we'd revisit

- Cloudflare changes the free-tier terms in a way that bites home use.
- We need Cloudflare-independent operation for resilience reasons.
- Tunnel becomes the bottleneck (currently nowhere near it).

---

## Static fallback - Cloudflare Workers

A copy of the static sites on `khe.ee` and `games.khe.ee` that answers only
when the homelab does not ([estate ADR-016](https://github.com/khelias/khe-architecture/blob/main/decisions/016-static-fallback-at-the-edge.md)). Code in
[`infrastructure/edge-fallback/`](../infrastructure/edge-fallback/), routes in
[cloudflare.md](../infrastructure/cloudflare.md#workers-routes).

### Alternatives considered

| Tool | Notable strengths | Why not for us |
|------|-------------------|----------------|
| **Workers with static assets on a route** | Runs in front of the existing tunnel origin, passes its answer through and serves the copy only on 5xx or no answer; free tier; same vendor as DNS and tunnel | (selected) |
| Cloudflare Pages | Made for static sites, Git integration | A custom domain replaces the hostname's DNS record, so Pages and the tunnel cannot both answer `khe.ee`; failover needs Load Balancing |
| Netlify / GitHub Pages | Independent of Cloudflare | Same DNS problem, and a second vendor to hold the copy |
| Cloudflare Load Balancing | Health-checked failover between pools | Paid add-on |
| Edge-primary hosting | Simplest failover: the edge always serves the static sites | The homelab leaves the static path, and with it the point of self-hosting (estate ADR-010) |

### Why Workers

- **Fails over per request.** The Worker sees the origin's 502 (container
  down) or 530 (tunnel down) and answers from its copy; there is no DNS
  switch and no health-check lag.
- **Fails open.** The routes are set to fail open in the dashboard, so a
  spent free quota (100,000 requests a day) leaves the sites as they were
  without the Worker, not behind an error page.
- **One owner.** This repo stages exactly what the homelab serves and
  deploys it hourly (`edge-fallback.yml`); the app pipelines do not change.

### When we'd revisit

- Traffic nears the free daily quota (check the zone analytics first).
- A private site needs a fallback.
- A second host arrives and failover can stay inside the estate.

## Mesh VPN — Tailscale

Single dominant choice for personal mesh VPN with NAT traversal. Headscale
exists as the self-hosted control plane, but the operational cost is real
and the closed-source coordinator is the part of Tailscale that "just
works." Subnet routing from the Docker VM exposes the entire LAN to
authorised devices, including SSH and admin UIs that aren't tunneled
publicly. See [infrastructure/tailscale.md](../infrastructure/tailscale.md).

**Realistic alternatives:** Headscale (self-hosted Tailscale control plane,
worth it if Tailscale changes terms), Netbird (open-source equivalent,
younger), Nebula (Slack's, more manual). None earn the migration cost
today.

---

## Password manager — Vaultwarden

### Alternatives considered

| Tool                    | Notable strengths                                  | Why not for us                                                  |
|-------------------------|----------------------------------------------------|-----------------------------------------------------------------|
| **Vaultwarden**         | Single container, ~50 MB RAM, Bitwarden-compatible | (selected)                                                      |
| Bitwarden self-hosted   | Official, formally audited, SOC 2                  | 4+ containers, 2 GB+ RAM, MSSQL — overkill for a family vault    |
| [Bitwarden lite](https://bitwarden.com/help/install-and-deploy-lite/) | Official, one container, 200 MB RAM, SQLite possible | Out since December 2025, but we did not compare it; worth it at the next revisit |
| Passbolt                | Team-collaboration-first, OpenPGP key model        | Stronger for orgs sharing creds; weaker mobile/browser UX for personal use |
| KeePassXC + Syncthing   | Local files only, zero server                      | No browser autofill story across devices; sync conflicts non-trivial |

### Why Vaultwarden

- **Same Bitwarden clients work unchanged** — browser extensions, mobile
  apps, CLI all see Vaultwarden as Bitwarden. Family members onboard with
  the standard Bitwarden iOS/Android app.
- **All Bitwarden Premium features unlocked** for free (TOTP, file
  attachments, vault health reports). Doing the same on Bitwarden official
  needs an enterprise license.
- **50 MB RAM, SQLite, single container** — no service deserves to cost
  more than the product it secures, and a family vault doesn't need MSSQL.

### When we'd revisit

- Bitwarden lite (above) lacks the weight that ruled the official server
  out; the Premium features stay behind a licence there.
- We start running this for an organisation rather than a family — the
  formal audits and SSO of official Bitwarden would matter.
- Rust upstream churn breaks the unofficial-API compatibility (hasn't yet
  in years).

---

## Photo management — Immich

### Alternatives considered

| Tool          | Notable strengths                                                       | Why not for us                                                    |
|---------------|-------------------------------------------------------------------------|-------------------------------------------------------------------|
| **Immich**    | Native iOS/Android apps with auto-backup, modern face/object ML, multi-user | (selected)                                                        |
| PhotoPrism    | Excellent at indexing existing libraries, Go (lighter)                  | No native mobile app — manual sync via Syncthing/rsync; bad UX for non-technical family |
| Ente self-host | Strong E2EE design                                                     | Self-hosting story still maturing; client UX trails Immich        |
| Nextcloud Memories | One fewer service while Nextcloud ran here (removed 2026-10)       | Mobile auto-backup via Nextcloud app is fragile; ML pipeline thinner |

### Why Immich

- **The mobile auto-backup app is the deal-breaker for the rest of the
  family.** Anything requiring "open the file manager and copy these to
  the share" loses 100% of non-technical users by week 2. Immich's app is
  the only one that meaningfully replaces Google Photos UX.
- **Per-user libraries** — each adult and (eventually) each kid gets their
  own space without admin intervention.
- **Active development pace** — Immich ships meaningful features monthly,
  PhotoPrism quarterly. We pay the higher RAM cost (4 containers,
  ~4-8 GB) for the ML quality and the app polish.

### Known costs

- 4 containers (server, ML, Postgres, Valkey) — heaviest service in the
  fleet by container count.
- ML container is the memory hog and the source of most healthcheck
  surprises (see commit `d65380e` "fix stuck ML healthcheck").
- Storage growth is unbounded — backed by the ZFS mirror at `/srv` so
  this is fine, but library size needs occasional review.

### When we'd revisit

- We stop using a phone for primary photo capture (unlikely).
- Immich pivots to closed-source / commercial-only (no signal of this).

---

## Trip planner - TREK

TREK holds the family's trips and their journals; the atlas at `trips.khe.ee`
(khe-trips) shows them in its own look by reading TREK through a read-only
reader, and keeps no copy of its own by hand
([estate ADR-054](https://github.com/khelias/khe-architecture/blob/main/decisions/054-trek-holds-the-familys-trips-and-trips-reads-them.md)).
The trial that was to end on 2027-01-31 ended early with this, on 2026-12-16.

Since 2026-12-14 TREK wears the colours and font of trips.khe.ee (khe-retk). A small nginx in front
of it adds our stylesheet to its pages
([how](operational-notes.md#trek)). TREK has no place for a stylesheet of one's
own, and an image of ours would need a rebuild for each TREK release, on a
server that builds none
([estate ADR-008](https://github.com/khelias/khe-architecture/blob/main/decisions/008-container-images.md)).

### Alternatives considered

| Tool | Notable strengths | Why not for us |
|------|-------------------|----------------|
| **[TREK](https://github.com/liketrek/TREK)** | Co-editing, phone apps that keep a trip offline, costs and bookings, an MCP endpoint for the agent; one container with SQLite | (chosen) |
| khe-trips as it is | Our own look, the memories view with Immich's photos, read offline | One writer: a trip is a JSON file in git, so nobody edits it on the road |
| khe-trips with a backend of its own | Fits exactly, every change recorded, edits offline | Months of work for what TREK largely does today |

### Known costs

- A young project (public since March 2026) under AGPL-3.0, with large releases
  close together. Migrations only go forward, so minors wait for review.
- Its login page is on the internet and some of its pictures open without one
  ([SECURITY.md](../SECURITY.md#network-exposure)).
- It does not record who changed a place, a day or a booking. Offline, only
  places, visit times and packing items can be edited.
- Map tiles, routes and place search come from public OpenStreetMap services,
  which see the places, not whose trip it is.
- The look hangs on the names of TREK's own page parts, which a release can change
  ([what then](operational-notes.md#trek)), and it puts one more container
  between the family and TREK: with `trek-look` down nobody gets in.

### When we'd revisit

- A release changes what its MCP tools return in a way the reader cannot
  follow.
- TREK is abandoned or changes its licence, or an update loses data.

---

## Photo triage UI - our own page (khe-albums), Immich Swipe before it

Since 2026-12-02 `swipe.khe.ee` is khe-albums' own triage page ([khe-albums ADR-002](https://github.com/khelias/khe-albums/blob/main/docs/decisions/002-own-triage-page-at-swipe-khe-ee.md), a private repo): static files its runner deploys, served by the `swipe` nginx beside Immich with a narrowed `/api/`. Right keeps into `valik: <period>`, left drops, undo takes a frame back out of the album, a video plays by itself and the frames of one ML moment sit side by side with the best marked. Immich Swipe below stays in the compose until the first period is written from the new page, then it is retired.

Why not keep Immich Swipe: two taps per photo on a phone, undo that leaves a photo in the album, and no moment view. The new page has the same shape where it mattered (no server-side state or secrets, `proxy` only, LAN + Tailscale only) and adds an nginx allowlist of the calls it makes; the cost is a page of our own to keep up with Immich's API.

The section below is the original choice (Immich Swipe, stateless `nginx:alpine` companion container `ghcr.io/dev-nick421/immich-swipe`) for fast human photo curation into Immich selection albums, which `khe-albums` then reads to write Apple Photos favourites.

### Alternatives considered

| Tool | Notable strengths | Why not for us |
|------|-------------------|----------------|
| **Immich Swipe** | Stateless nginx frontend with built-in `/api/` reverse proxy (`IMMICH_URL`), no server-side secrets, desktop `0-9` album hotkeys and mobile picker | (selected) |
| immich-cull | Fast desktop triage workflow | Heavier runtime surface and workflow oriented around deleting/culling rather than album curation without delete rights |
| Custom web UI | Exact date-range filter and one-tap mobile album add | Building and maintaining another app when a pinned stateless frontend already covers triage (chosen 2026-12-02, above) |

### Why Immich Swipe

- **Zero server-side state or secrets.** The container holds no database, no volumes and no API keys; the browser stores the Immich URL and a scoped user API key in `localStorage` and talks through the container's `/api/` reverse proxy to `http://immich-server:2283` without CORS changes on Immich.
- **Scoped delete-less key.** The operator creates an Immich API key without `asset.delete` (`user.read`, `asset.read`, `asset.view`, `asset.download`, `album.read`, `albumAsset.create`; optionally `asset.update`), so an accidental left-swipe returns 403 and cannot trash photos.
- **`proxy`-only isolation and LAN + Tailscale only.** The container joins only the `proxy` network (never `immich-internal`, keeping Postgres, Valkey and ML isolated), publishes no host ports and is not routed through the Cloudflare Tunnel.
- **Standard Renovate cadence.** Stateless frontend with no volumes, DB access or Docker socket, so it stays outside the critical-infrastructure hold in `renovate.json`.

### Known costs

- v1.0 has no built-in date-range filter (`All`, `No album`, or `In album`), so triaging a single period starts by putting that period's photos into a staging album in Immich once.
- Swiping right only marks a frame kept in browser `localStorage`; adding to an Immich selection album uses `0-9` hotkeys on desktop or AlbumPicker on a phone, and Undo does not remove an added photo from the album.

### When we'd revisit

- Upstream stagnates or breaks against a future Immich API change.
- Immich ships a native fast-triage mode with keyboard/swipe album assignment.
- Manual staging + swiping large trips proves too slow without a date-range filter or ML pre-filter.

---

## Media server — Jellyfin (removed 2026-10)

Chosen 2026-05 over Plex and Emby because Quick Sync transcoding through the
passed-through iGPU came free, with no account and no telemetry. Removed on
2026-10-01: the household watches through Stremio and did not use Jellyfin.
It held a 3G memory limit, a public hostname and a pending major upgrade
(10.11 to 12.1). The `/dev/dri` passthrough stays for immich-server and
Immich ML.

**When we'd revisit:** a local media library that Stremio does not cover,
and someone who watches it. The compose file and the QSV init container are
in git history.

---

## Cloud / file sync — Nextcloud (removed 2026-10)

Chosen 2026-05 over Seafile and ownCloud Infinite Scale for breadth:
CalDAV/CardDAV, file sync and an app ecosystem in one stack. Removed on
2026-10-01: the household keeps calendars, contacts and files in Apple
Calendar and similar services, and did not use Nextcloud. It was the
heaviest stack by config surface (PHP, Postgres and Redis tuning, an init
script for a `CREATEROLE` quirk), held 4.4G of memory limits and a public
hostname, and its healthcheck stayed green while the app was broken. The
weekly restore check now restores the Immich dump instead.

**When we'd revisit:** the family wants calendars, contacts or files off
the big clouds. Seafile plus Radicale is the lighter pair to compare then.

---

## LLM serving — Ollama (removed 2026-10)

Chosen 2026-05 over llama.cpp, LocalAI and vLLM for one-command model pulls
and an OpenAI-compatible API. Removed on 2026-10-01: nothing called it after
n8n went, it kept CPU-only `qwen2.5:7b` resident under a 10G memory limit,
and its API was open on the LAN without authentication. khe-ai-adventure's
local-model item re-adds it from git history, with the `ai-internal`
network, when its benchmark runs.

**When we'd revisit:** a GPU, or a measured case for a local model in
khe-ai-adventure.

---

## Audiobook server — Audiobookshelf (removed 2026-10)

Chosen 2026-05 as the de-facto self-hosted audiobook server: native apps,
active development. Removed on 2026-10-01: the household listens through
BookPlayer and did not use it. Its live SQLite was tarred by `backup.sh`
while running, one of the known consistency risks.

**When we'd revisit:** a shared family audiobook library that a phone app
cannot hold on its own.

---

## Document base - Paperless-ngx

Removed on 2026-10-01, when documents lived in Google Drive and nobody opened
it, and back on 2026-12-27 for a need it did not have then: one place for the
family's papers and our own reports, which the workspace agent searches and
fills. It is smaller this time: SQLite in place of Postgres, no public
hostname, no watched folder, no mail.

### Alternatives considered

| Tool | Notable strengths | Why not for us |
|------|-------------------|----------------|
| **[Paperless-ngx](https://docs.paperless-ngx.com/)** | Estonian OCR, file versions, a trash, rights per user with delete apart from change, MCP servers others keep up | (chosen) |
| Google Drive as before | Nothing to run, a connector exists | The papers are not on our server |
| [Docmost](https://docmost.com/docs) | A wiki with an official MCP server | The MCP server and the search in PDFs need a paid licence |
| [Papra](https://docs.papra.app) | One container, scoped API keys | No MCP server found, no replacing of a file |
| [Outline](https://docs.getoutline.com) | A good wiki | Wants an identity provider; a BSL licence; not a place for scans |

### Known costs

- Word files go in as PDF: Paperless reads them only with two more containers
  (Tika and Gotenberg). A signed `.asice` container is refused, so it goes in
  attached to its PDF.
- The MCP server is a small third-party project that follows Paperless minor by
  minor, so the two are updated together.
- The agent's phone chat and agent-vm do not reach it.

### When we'd revisit

- Papers go on being saved to Google Drive, so that there are two places again.
- The MCP server is abandoned; the API stays, and a client of our own is small.

---

## Workflow automation — n8n (removed 2026-10)

Chosen 2026-05 over Node-RED, Huginn and Activepieces for its integration
breadth, removed on 2026-10-01:

- **One workflow, no reader.** n8n ran only the weekly report. Nothing read
  its outputs (the public metrics file at `khe.ee/reports/` was fetched by
  nobody, the internal one never), and its Telegram step never delivered.
- **Every planned use had another carrier.** The architecture page numbers
  are a CI snapshot, the maintenance digest a `/schedule` routine, house
  data Home Assistant, trips jobs TREK and the trips reader, OS update reminders
  Uptime Kuma push monitors
  ([notes](operational-notes.md#os-update-heartbeats)). Paperless-ngx
  fetched mail itself.
- **It did not rebuild from git.** Workflows live in n8n's database, the
  Community Edition has no git sync, and a re-import wipes their settings.
- **Patch cost.** The pinned 2.39.4 was two High advisory batches behind
  (September 2026), and upstream published dozens of advisories that month.

**When we'd revisit:** a real need to glue three or more services with
inbound events and human approval that a script or Home Assistant cannot do
cleanly. Activepieces is the fully open alternative to compare then.

---

## Ad-hoc page publishing — dufs

Chosen 2026-10-01, replacing FileBrowser (chosen 2026-06-06), which upstream
archived on 2026-09-01.

The need: an idea strikes on any device, an AI generates a self-contained
HTML page, and you want it live at a shareable public URL in under a
minute — without a git commit, a CI run, or fighting the `khe-sites` build
(whose strict `npm run check` rejects standalone inline-style HTML). The
authoring surface must stay private (only the owner publishes); the
published page must be public (anyone with the link can open it). It is
used as "paste and forget" from several devices, so a browser UI stays the
primary surface.

### Alternatives considered

| Tool                 | Notable strengths                                                                 | Why not for us                                                                 |
|----------------------|-----------------------------------------------------------------------------------|---------------------------------------------------------------------------------|
| **dufs**             | Single Rust binary on a scratch image; web UI with New File and an editor with save (since 2023-02, dufs #179, #180); plain `PUT` for a later script publisher | (selected)                                                                      |
| FileBrowser          | Ace editor, create-paste-save from a phone browser                                | Archived upstream 2026-09-01; advisories published after that stay unfixed     |
| FileBrowser Quantum  | Same codebase lineage, actively developed                                         | 25 advisories in 2026, 4 of them critical; 2.x is still beta                    |
| copyparty            | Fits the need                                                                     | Far more surface than paste and forget needs                                    |
| Pastefy              | Purpose-built paste-sharing, nice UX                                              | Own DB + auth (duplicates CF Access); serves via its own UI, no clean filesystem output for a public nginx |
| WebDAV + nginx       | Minimal, nginx already in the fleet                                               | No phone-friendly create/edit UI — you'd hand-build the authoring surface       |
| Bespoke container    | Exactly the wanted features                                                       | Build + maintain custom code for what dufs already does                         |

The 2026-06 record rejected dufs for having "no create-and-edit-text
affordance". That was a factual error: New File and the editor had shipped
in 2023.

### Why dufs

- **It has the editor, and little else.** New File, paste, save in a phone
  browser is the whole job. dufs does it without a database, users or
  stored settings, so there is nothing stateful besides the page files.
- **Small surface, small image.** A scratch image with one binary, run as
  UID 1000 with a read-only root filesystem, no capabilities and
  `no-new-privileges`. Write scope is the page tree.
- **"Render as a page, not source" stays out of the tool.** The writer/reader
  split carries over: dufs writes a file, a separate read-only nginx serves
  it with a real `text/html` response.
- **Files stay plain.** A later swap to another editor is a compose change,
  no migration.

### How it's wired

- Two containers in `services/apps/pages/`:
  - `draft` (dufs, **private behind CF Access**, internal port 8080) writes
    to `/srv/data/pages/app`. It sits only on `draft-tunnel`, an internal
    network shared with `cloudflare-tunnel` alone and owned by the tunnel
    stack, which deploys first. No other container can reach it.
  - `pages` (nginx `:ro`, **public, no Access**) serves that tree from the
    `proxy` network.
- **CF Access is the only auth layer.** dufs runs without `--auth`
  (its own basic-auth accounts) and has no proxy-header auth; Access gates
  the hostname, and the dedicated network
  keeps neighbours on `proxy` from reaching `draft:8080` directly.
- Hosts: `draft.khe.ee` (Access: Email=owner AND Country=EE) and
  `pages.khe.ee` (fully public). The two-host split is forced — CF Access
  gates an entire hostname, so public-GET and private-write cannot share one.
- `/srv/data/pages` is its own tree, separate from the `khe-sites`-managed
  tree (`/srv/data/sites/published`), so site deploys
  never touch it. The page tree must be owned by UID 1000.
- Clean URLs: nginx `try_files $uri $uri.html $uri/ =404` — a flat
  `leht1.html` serves at `pages.khe.ee/leht1`.
- noindex in two layers: `X-Robots-Tag: noindex` header (authoritative for
  search engines) plus a `robots.txt` Disallow. House security headers
  (HSTS, Permissions-Policy, `frame-ancestors 'none'`, `nosniff`) match
  `games`/`adventure`.
- **Backup-worthy.** `/srv/data/pages` is the one app tree not reproducible
  from any git repo (content is user-authored), so it goes in `backup.sh`
  BIND_MOUNTS — unlike `sites`/`games`/`trips`, which are rebuilt from source.

### Known costs / open decisions

- **CF Access is the sole auth layer.** Removing or loosening the
  `draft.khe.ee` Access application exposes a writable editor to the
  internet.
- **Clicking a file's name in the dufs list opens the raw page on the
  editor's origin.** The link opens in a new tab on `draft.khe.ee`
  (`assets/index.js`, `target="_blank"`), so the page's JS runs there and
  can write and delete pages (dufs has no CSRF token). Edit through the
  pencil icon (`?edit`) and view pages on `pages.khe.ee`. For the same
  reason a published page can frame the editor: dufs sends no
  `frame-ancestors`, and `pages.khe.ee` is same-site, so the Access cookie
  goes along. Acceptable while only the owner publishes.
- **A failed save is silent.** The editor's save ignores the HTTP status and
  reloads, so a failed save loses the paste. An upload that breaks mid-body
  deletes the file (`handle_upload` truncates, then removes on stream
  error), so a dropped connection while overwriting removes the old page.
- **No healthcheck.** The image has no probe binary and Uptime Kuma cannot
  reach `draft-tunnel`; liveness is `restart: unless-stopped`.
- **Single maintainer, slow release cadence.** Accepted for the small
  surface; files are plain, so a later swap is cheap.
- **Arbitrary public HTML/JS under `*.khe.ee`.** Owner-authored only, and
  `pages.khe.ee` is same-site-but-not-same-origin to `vault` and the other
  apps; CF Access cookies are host-scoped. Acceptable while only the owner
  publishes. If untrusted third-party content ever enters scope, the durable
  fix is moving `pages` to a non-`khe.ee` registrable domain.
- **No auto-expiry.** Pages accumulate and stay public until deleted in the
  dufs UI. A TTL cron (delete older than N days) plus unguessable slugs is
  the upgrade path if this bites; not built.

### When we'd revisit

- dufs goes unmaintained, or an advisory affects the editor or upload path
  and stays unfixed.
- We want true paste-and-go with auto-expiring links at volume → a
  purpose-built pastebin, or the TTL-cron upgrade above.
- We need multi-user publishing with per-user spaces.

---

## Offsite backup - restic to Cloudflare R2, locked bucket

The third backup tier, set up in
[offsite-backup.md](../infrastructure/offsite-backup.md). The question here is
how the copy survives the VM that writes it: R2 has no permission that writes
without deleting and no object versioning, so the R2 token on the VM can
delete everything.

### Alternatives considered

| Option | Notable strengths | Why not for us |
|--------|-------------------|----------------|
| **Indefinite R2 bucket lock on all but `locks/`, attended prune** | Built into R2 and free; the VM can only add; no new host or service | (selected) Prune needs the operator to turn the rules off; storage grows between prunes |
| R2 lock by age (30 days), nightly prune | No attended step | Restic reuses old packs in new snapshots, so the packs behind recent snapshots become deletable; restic only warns on a refused delete, so a nightly prune fails silently |
| rest-server or `rclone serve restic --append-only` | Restic's own append-only model | A second host holding the R2 credentials and a service to run |
| Prune from elsewhere (GitHub-hosted job, laptop) | Prune rights off the VM | The VM's token still deletes; it only helps with a write-only token, which R2 lacks |

### When we'd revisit

- R2 gains a write-without-delete permission or object versioning.
- The quarterly prune is skipped often enough that storage cost matters.
- The second site in [ROADMAP.md](../ROADMAP.md) lands with an
  append-only repository of its own.

---

## Uptime monitoring — Uptime Kuma

The de-facto self-hosted Pingdom replacement. Realistic alternatives are
Gatus (YAML config, lighter, no GUI), Healthchecks.io self-hosted
(better at cron monitoring than uptime monitoring), and Statping-ng
(less active). Uptime Kuma's GUI + notification breadth + 60-service
homepage is hard to beat at this scale.

**When we'd revisit:** Uptime Kuma stagnates (it has slowed somewhat in
2025-26 — Gatus is gaining); we move to a config-as-code monitoring stance.

---

## Visitor statistics - Umami

Chosen 2027-01-01 ([estate ADR-061](https://github.com/khelias/khe-architecture/blob/main/decisions/061-one-statistics-tool-counts-every-public-site-at-the-edge.md)).
It replaces a counter per site: a Grafana query over the nginx logs, and
Cloudflare Web Analytics for those who consent.

| Tool | For | Against |
|------|-----|---------|
| **[Umami](https://github.com/umami-software/umami)** | People, openings, sources and countries for each site; takes an opening from a server; stores no address | (chosen) Postgres, two small containers |
| [GoatCounter](https://github.com/arp242/goatcounter) | One program, SQLite, reads nginx logs | Counts a page's visits, not people; does not keep which site |
| [Plausible CE](https://github.com/plausible/community-edition) | The best known of the three | ClickHouse, 2 GB of memory or more |
| Cloudflare Web Analytics | Nothing to run; loading speed from real devices | Only those who consent, no count of people, a third party |
| Grafana over the logs | No new service | 30 days, and a query of our own to keep right |

Umami's own script is not used: a script on the page needs the visitor's
consent, and those who decline are not counted.

**When we'd revisit:** the numbers are not looked at for three months, a
minor update breaks `umami-trial.yml`, or the EU lets a site measure its own
audience without consent, and the script becomes the simpler way.

---

## Logs and log alerts — Loki + Alloy + Grafana

Uptime Kuma answers "does it respond"; this stack answers "what happened
inside". Alloy ships every container's output to Loki (30 days on the ZFS
mirror), Grafana is the query UI, and the Loki ruler fires log-content
alerts through Alertmanager to the same Telegram bot Kuma uses. A container
that passes its probe while logging errors is invisible to Kuma; Loki
cannot watch itself, so Kuma probes Loki's `/ready`. Neither sees a tunnel
outage ([operational notes](operational-notes.md#cloudflare-tunnel--access)).

The stack went in on 2026-05-12 without a written comparison; this entry
records it after the fact. Realistic alternatives today are VictoriaLogs
(single binary, lighter, has a Grafana datasource), Graylog or
ELK/OpenSearch (a JVM search cluster, against constraint 1), and Dozzle
(live tail only: no retention, alerts or query API). Alloy over Promtail
and the OTel Collector is covered in
[operational notes](operational-notes.md#observability-loki--prometheus--grafana--alloy--alertmanager).

Cloudflare's own visitor and WAF numbers reach the same Grafana through the
Infinity datasource plugin, which queries Cloudflare's GraphQL API directly:
no poller, no store and no second copy of visitors' addresses (decided
2026-12-06; the numbers are counted at the edge, so nothing runs on a
visitor's device).

How many play Over the Edge is counted from the same log, without cookies or
a counter of its own (decided 2026-12-26): the page fetches a tiny file under
`/workshop/step/` when the first plank moves and when the first tower stands,
and `scripts/players.py` appends a week's counts to a CSV in the private
`khe-meta` repo. Only counts are kept, since the log itself goes after 30 days.

What is played in Lallipall comes the same way, only once a parent allows it
(decided 2026-12-30, khe-study ADR 0010): the game POSTs one nameless line a
round to `/played/` on lallipall.ee, and the `Lallipall` dashboard reads the
30 days Loki holds. It stays apart from
Umami, which would tie a child's rounds to a visitor.

**Known cost:** five containers (Loki, Grafana, Alloy and its socket proxy,
Alertmanager) for two alert rules, above the bar in constraint 1. What
carries it is that Grafana is in regular use and is the agent's read
channel: an agent queries Loki through Grafana read-only
(`scripts/mcp-grafana.sh`), never through the Docker socket.

**When we'd revisit:** the agent stops reading through Grafana and Grafana
falls out of use; Loki needs per-release tuning; or a single store for
logs and metrics (VictoriaMetrics + VictoriaLogs) becomes cheaper than
Prometheus beside Loki, which runs since 2026-11-29.

---

## Metrics and host alerts — Prometheus + node_exporter

Logs say what happened; metrics say how full and how busy. Prometheus
scrapes node_exporter for the VM's CPU, memory and disks, Grafana shows
them beside the logs, and three rules (disk, memory, OOM kill) page
through the Alertmanager the Loki ruler uses. node_exporter is its own
container rather than Alloy's built-in exporter, so Alloy keeps its
logs-only job and its socket proxy. The estate roadmap had already
chosen Prometheus; VictoriaMetrics (one binary, lighter) is the contender
if logs and metrics move to one store (above).

**Known cost:** two containers and a 4 GB volume for three alerts and a
dashboard. Per-container numbers (cAdvisor) are missing for now
([notes](operational-notes.md#prometheus)).

**When we'd revisit:** the dashboard falls out of use and the alerts
never fire, or Loki and Prometheus together cost more than one Victoria
store.

---

## Dead-man's switch — healthchecks.io

Every alert path in the homelab runs on docker-vm and ends in the one
Telegram bot, so none of them can report its own death. healthchecks.io's
hosted free plan (20 checks) waits for pings and pages through its own
e-mail and Telegram bot when they stop
([notes](operational-notes.md#dead-mans-switch)). It has to run outside the
house, so the self-hosted edition is out.

Realistic alternatives were UptimeRobot (already the outside-in HTTP
check, but its heartbeat monitors are paid-plan only), Dead Man's Snitch,
ilert or PagerDuty (the same at a price or with more set-up), and a
Cloudflare Worker cron checking a timestamp (code to own for what a free
service does). Constraint 7 holds: healthchecks.io is BSD-licensed open
source, so the way out is running it on a small host off the homelab.

**When we'd revisit:** the free plan loses Telegram, e-mail or the check
count, its terms change, or a second outside host appears that could run
the open-source edition.

---

## Compose UI — none

Dockge was removed on 2026-09-25: the push-to-deploy pipeline made a UI
redundant, it had been unreachable for a month without anyone missing it,
and its socket proxy with `POST: 1` was a root-equivalent control surface
outside git. Compose stacks change only through this repo.

---

## Dashboard — Homepage

Realistic alternatives are Heimdall (older, heavier), Dashy (YAML-driven,
flashier, slower iteration), Glance (newer, RSS-strong), Flame (similar).
Homepage's win is **service integrations** — it talks to Immich, Proxmox,
AdGuard, Uptime Kuma, etc., and surfaces real status, not just
bookmarks. YAML config sits next to the rest of the IaC.

**When we'd revisit:** integration breadth with our specific stack falls
behind Glance or successors.

---

## Hypervisor — Proxmox VE

For bare-metal-on-consumer-hardware homelabs the realistic alternatives
are XCP-ng (Citrix Hypervisor open-source successor — solid but smaller
community), TrueNAS SCALE (NAS-first, hypervisor secondary), and ESXi
(no longer free for home use as of 2024). Proxmox is the clear choice
on community size, hardware support, and ZFS+LXC+QEMU combo.

**When we'd revisit:** Proxmox commercialises in a way that bites home
use; XCP-ng's community surpasses Proxmox's (no signal).

---

## Workspace agent - agent-vm

The operator's Claude Code agent used to run on a laptop, so it stopped when
the laptop did. It now runs in a VM of its own, `claude remote-control
--spawn same-dir` under systemd in a clone of the workspace, reachable from
the phone and the laptop ([infrastructure/agent-vm.md](../infrastructure/agent-vm.md)).

**Why a VM, not docker-vm or a container there:** docker-vm holds every
service's secrets and the six Actions runners, and the agent builds, browses
and runs untrusted dependencies' scripts. The OpenClaw removal (2026-09-25)
is the precedent. It is reversible: stop the VM and use the laptop.

**Why the factory runs here** (2026-12-29): a job that finishes work cards alone was first
built on GitHub's machines, where it could only open pull requests for a person to merge, and
that made more work than it took away. Here it has the workspace, the commit gate and the
review agents a normal session has, and systemd holds it tighter than those sessions
([estate ADR-059](https://github.com/khelias/khe-architecture/blob/main/decisions/059-the-factory-finishes-ready-cards-on-agent-vm.md)). `claude -p` under a timer needs no
code of ours. Not the desktop app's scheduler, which needs the laptop awake, nor cloud
scheduled tasks, which push past the branch rules. Revisit if it finishes under three cards in
seven nights that had one ready.

**Why Remote Control sessions for background work:** the operator starts a
session on agent-vm from the phone, it runs in the workspace with the commit
gate, and the phone gets the permission prompts. The claude.ai Projects
feature, which would start a thread per task and run each one sent with Work
locally on agent-vm, reached the account on 2026-11-16.
A cloud thread or session would skip the commit gate. Other work without the
operator in the session, but for the factory above, runs on GitHub-hosted
Actions ([estate ADR-027](https://github.com/khelias/khe-architecture/blob/main/decisions/027-attended-and-unattended-agent-tiers.md), the weekly digest first); a self-built
unattended worker with a session's own rights was reviewed and dropped there. Sessions here
also control Home Assistant, each write behind a tap, inside Claude Code's
strict Bash sandbox (ADR-027).

**Why the agent reaches docker-vm as `agent` (2026-12-05):** the agent's
key used to be `khe`'s, which has sudo and the docker group, so a session
talked into misusing it had root on the host every service runs on. Now
both machines' agents reach docker-vm as `agent`: no password, no groups,
and keys whose `authorized_keys` lines are `restrict`, a `from=` list and a
forced command, with an sshd Match block that forces the same command and
allows no TTY or forwarding. The forced command is
[`scripts/agent-ops.sh`](../scripts/agent-ops.sh), a bash dispatcher with a
fixed list of verbs (`docker-vm-agent help`): no `eval` and no shell on the
string; it splits the command on spaces with globbing off, matches the verb
and every argument against a pattern, logs the call, and re-runs itself as
root through one sudoers entry that checks argv again. Files that `khe` or
the checkout's code can write are read as `khe`. The verbs that change
something: `restart` of a container that exists and belongs to a compose
project; `audio-put`, which adds a story audio file only if its bytes hash
to its name and it is new; `print-put` and `print-delete` (2026-12-22), for
the print store below; and `job-run` (2026-12-21), which starts a
one-off data job, `scripts/jobs/<job>.py`, in a container the dispatcher
shapes: a pinned image, a fixed command under a time cap, no capabilities,
no network, no socket, and one folder under `/srv/data` from the
dispatcher's own list of areas, read-only unless the list allows writing.
The script and its `.conf` are read through git from the commit the
checkout last pulled, never from the working tree, and only if that commit
is on `origin/main`, so what runs is on `main`. Every other
change is git and a deploy, a pre-written workflow or the operator's `ssh -t
khe@docker-vm`. The installed copy changes only when the operator runs
[`setup-agent-user.sh`](../scripts/setup-agent-user.sh), which shows its
diff; a session can push a verb, or widen a job's reach, but not install
it, the same pattern as the K2 server. Only a job's script is the agent's
alone: it replaced one `ssh khe@docker-vm 'docker run ...'` handover per
data task, which the Takeout and disk imports made a dozen of a day. The client, `docker-vm-agent`, refuses any argument that starts
with a dash and puts `--` before the host, so no ssh option rides along,
which a permission rule on `ssh` could not stop; verbs take `key=value`
arguments for that reason. On agent-vm it is root-owned and runs without a
tap, because the list on docker-vm is the boundary; `ssh`, `scp` and `sftp`
still ask there (`ask` rules, which beat allows and hold in auto mode). On
the laptop the operator's own key is in the agent's reach, so the same rule
is a convention backed by deny rules in the workspace's settings. Not a
Docker socket proxy: a new container that covers only Docker reads. Not
`ask` on `khe`'s key alone: a tap on a compound command string is not a
review, and the key stayed root. The deploy route stays as it was: a push to
`main` deploys with the docker group, in git and in the Actions log.

**The print store (2026-12-22):** `/srv/data/prints`
([estate ADR-055](https://github.com/khelias/khe-architecture/blob/main/decisions/055-large-files-stay-out-of-git.md))
holds the workshop's large files that stay out of git: never served, and in the
nightly offsite backup (2026-12-28), so it can hold a file that cannot be made
again. Its verbs take a key, `<project>/<folder>/<file>`, the folder one of
`slices`, `source`, `model`, `plates` and `proof`, and the file's SHA-256:
`print-put` never replaces a file and never names the hash of the bytes it
refused, `print-get` sends only a file that hashes to it, and `print-delete`,
the first verb that deletes, removes only that file. `file=` on the client
stands in for a redirect, which on agent-vm would keep the call in the
sandbox, and only under `khe-workshop-data/projects/`.

**Why pushes do not ask (2026-11-14):** the commit gate refuses a push that
could run a command or whose options it cannot read. Sessions start in auto
mode, which the operator chose so that only real decisions reach the phone.
Pushes stay unprompted, but only as `git push ...`: a `git -C <dir> push`
allow would let any global option ride along (`--exec-path`, `-c`). GitHub's
branch rules and the gate stop mistakes on `main`. The token has the `workflow`
scope since 2026-12-28, over a narrower grant for chosen repos: without it every
change of a deploy waited for the laptop. What that opens and what is left to
hold it: [SECURITY.md](../SECURITY.md#the-workspace-agent-agent-vm). Loki
through mcp-grafana stays the first way to read the VM. The settings
template owns the permission rules, so a rerun of `setup-agent-vm.sh` drops
a rule the template no longer has, and an "always allow" given in a session
does not survive it. Reversible by one edit; ADR-023 stands.

**Why Tailscale runs with nodivert there:** by default tailscaled accepts
every tailnet packet before ufw, so a dev server a session starts is open to
every tailnet device, a family phone included. nodivert leaves inbound to
ufw (ssh only) and gives up Taildrop and Tailscale's anti-spoof rule, which
the VM does not need ([tailscale.md](../infrastructure/tailscale.md)).

**Alternatives considered:** an unattended worker here with a
session's rights (dropped in estate ADR-027; the factory has fewer), Claude Code on the cloud (no gate,
no skills), a laptop that stays awake.

**When we'd revisit:** Projects reaches the account (then its threads run
locally or not at all), Remote Control is dropped, a session starts without
the operator's confirmation, a diagnosis keeps needing a verb the list lacks, or
an unattended job has to reach the homelab (ADR-027's revisit trigger).

---

## Container auto-heal — autoheal

Single-purpose tool: restart unhealthy containers. Alternatives are
Watchtower (does both updates and restarts, but we use Renovate for the
update path) and writing custom health checks. autoheal does one thing
well; nothing is worth changing here.

Its socket proxy is `linuxserver/socket-proxy` (2026-11-23), not the
Tecnativa image Homepage and Alloy use, because Tecnativa's denied every
restart ([notes](operational-notes.md#autoheal)). Revisit when Tecnativa
#194 lands, so all three proxies can be one image again.

---

## Dependency updates — Renovate

GitHub-native dependency-update bot. Dependabot is the realistic alternative
but Renovate's grouping + scheduling + Docker-tag strategies are richer.
It runs every weekend; each image's bump comes in its own PR, and patch,
minor and digest bumps automerge, except the critical-infrastructure group
(one PR, never automerged), Home Assistant, TREK and Paperless minor releases, every Matter
server update (it holds the fabric's keys) and autoheal,
which has no version tag and comes once a month for review. Majors wait
for approval on the Dependency Dashboard before a PR opens. A Docker Hub release waits three days before its PR. Configured in `renovate.json` at repo root.

---

## House automation — Home Assistant (Container)

At this scale HA has no serious open-source rival, so the decision that
actually mattered was **Container over HAOS**. HAOS ships the Supervisor and
the add-on store, but it wants to own the machine, which breaks the single-VM
Docker model, the pinned-image + Renovate flow, `backup.sh` and the Kuma
monitor. The official container keeps all of that; the price is no add-ons, so
their equivalents run as ordinary containers in `services/home/` (Mosquitto
today, with PAI bridging the Paradox alarm panel to it, and the Matter
server; Zigbee2MQTT planned, ESPHome not set up) and integrations come from HACS instead.

**Known cost:** HACS and `custom_components/` are hand-installed and
deliberately untracked, so that layer is restored from the config backup, not
from git. Constraint 6 (public-repo blast radius) also bites harder here than
anywhere else — `.storage` holds the user database, tokens and integration
credentials, and the house's coordinates, so only the hand-written YAML is
in git, in the separate public `khe-home-assistant` repo, and the rest of the
config volume is covered by the backup alone.

**When we'd revisit:** we need something only the Supervisor provides, or a
HACS integration we depend on starts requiring it.

---

## Matter controller — Open Home Foundation Matter Server

HA's Matter integration needs a separate server, which HAOS ships as the
Matter Server app; on Container it is the same project's image,
`ghcr.io/matter-js/matterjs-server`. It is built on matter.js and replaced the
Python Matter Server in 2026 as a drop-in with the same WebSocket API, so
there is no real alternative to weigh. What mattered was the route in:
the house's Thread border router is the Google TV Streamer, devices are
commissioned in Apple or Google Home first and shared into HA (multi-admin),
so no Thread radio of our own is needed.

**Known cost:** the container needs the host network, the only one in the
homelab, and its WebSocket has no authentication
([notes](operational-notes.md#matter-server)). Upstream calls a standalone
container unsupported for HA users.

**When we'd revisit:** HA ships Matter inside Core, or a Thread device needs
a border router of our own (an OTBR container with a radio).

---

## Re-evaluation cadence

A service appears in this doc the moment its choice is made. The reasoning
captured here is point-in-time — every entry has a `Last reviewed` date
in the index. The bar for updating an entry is:

- **Review trigger.** Confidence drop (e.g., upstream pivots, our
  constraints shift, a contender ships a feature that closes the gap),
  service swap, or 12+ months since last review.
- **Update bar.** Make the same reasoning structure (alternatives →
  why this → when to revisit) hold. Don't tabulate features the open web
  already tabulates — capture *our* reasoning, the part that doesn't
  generalise.
