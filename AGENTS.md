# khe-homelab

Workspace-wide rules (push, review, docs, estate ADRs) are in [khe-workspace
`AGENTS.md`](https://github.com/khelias/khe-workspace/blob/main/AGENTS.md).

Family homelab as code: one Proxmox host, one Debian 13 VM running Docker
Compose stacks for core, media, home and app services, no Kubernetes
([estate ADR-010](https://github.com/khelias/khe-architecture/blob/main/decisions/010-one-host-docker-compose.md)).
Every compose file,
AdGuard and Homepage config lives here. This file holds rules and
pointers; the reference lives in:

- [README.md](README.md) - what the homelab is, the resilience layers in one line each,
  day-to-day ops
- [ARCHITECTURE.md](ARCHITECTURE.md) - the two paths in, the services
  table, the automation and the resilience layers (khe-sites checks the
  khe.ee architecture page against its numbered `## Resilience` list, a bold
  title per item)
- [docs/runbook.md](docs/runbook.md) - what to do when something is broken
- [docs/operational-notes.md](docs/operational-notes.md) - per-service quirks
  and measured integration behaviour
- [docs/service-choices.md](docs/service-choices.md) - why each service, and
  what would force a re-evaluation
- [SECURITY.md](SECURITY.md) (the access model), [ROADMAP.md](ROADMAP.md),
  [infrastructure/](infrastructure/) (Proxmox with the from-scratch setup,
  network, Cloudflare, Tailscale)

Home Assistant's configuration, dashboard generator and 3D house view are in
[khe-home-assistant](https://github.com/khelias/khe-home-assistant), whose
`AGENTS.md` points on to the house documentation in the private `khe-meta`
repo. This repo keeps HA's container and ops layer.

## Layout

```
services/
  core/            NPM, AdGuard, Cloudflare Tunnel, Vaultwarden,
                   Uptime Kuma, Homepage, autoheal
  media/           Immich, the nginx that limits its sign-ins, and the swipe
                   triage page
  home/            Home Assistant (container only), Mosquitto, PAI (Paradox alarm),
                   Matter server
  apps/            landing, games, pages, trips, stories, workshop, trek,
                   paperless
  observability/   Loki, Prometheus, Grafana, Alloy, Alertmanager, Umami
infrastructure/    Proxmox, network, Cloudflare, Tailscale docs; agent-vm.md and
                   agent-vm/ (units and settings template) for the workspace
                   agent's VM; edge-fallback/ holds the edge copy's Worker,
                   edge-count/ the one that counts visits for Umami
scripts/           setup, deploy, backup, hardening, validate-compose;
                   lib.sh holds the helpers they share; yard_animals.py
                   finds animals in the recorder's nights, by hand on a PC
```

Image tags live in each `docker-compose.yml`; Renovate opens the bump PRs,
except for the estate's own images (rule 3). CI (`validate.yml`, the required
check) runs the pin App guard, `scripts/verify-estate-pins.sh`, `bash -n` on
each `scripts/*.sh` and `scripts/validate-compose.sh`, every script from the
base branch against the PR tree, then the PR's own digest post,
`scripts/publish-static-test.sh` and server script tests
(`scripts/{deploy-marker,os-status,setup-storage,offsite-backup,homelab-status,agent-digest-renovate}-test.sh`,
`scripts/{verify-homeassistant-backup,export-cards}-test.py`) and
`scripts/nginx-cache-test.sh`, the web servers' configs in a local nginx. The edge fallback's Worker tests
(`node --test infrastructure/edge-fallback/test/`, no install needed) run in
`edge-fallback.yml` before every deploy and in the workspace commit gate, which
also runs the publish and server script tests, `scripts/agent-ops-test.sh` and
`scripts/verify-paperless-backup-test.py`.

## Rules

1. **Each service directory** has a `docker-compose.yml` and, if it uses env
   vars, a `.env.example`. Live `.env` files are gitignored.
2. **Public repo: nothing secret or identifying.** No `.env` files, keys,
   tokens, bcrypt or crypt hashes, MAC addresses or device identifiers. The
   gitleaks pre-commit hook enforces it for secrets (`./scripts/install-hooks.sh`
   after cloning). A false positive gets an exclusion in `.gitleaks.toml`, never
   `--no-verify`. Personal-data patterns (MAC and LAN addresses, coordinates,
   e-mail, phone) are caught by the khe-workspace commit gate, rules in its
   `.claude/hooks/pii-rules.toml`; names and street addresses by nobody.
3. **Pin image versions**, no `:latest`. Images the estate builds itself
   (`ghcr.io/khelias/*`, [estate ADR-008](https://github.com/khelias/khe-architecture/blob/main/decisions/008-container-images.md)) are pinned as
   `:main@sha256:<digest>`. The app's CI publishes them and then opens a pin
   PR here through a per-repo GitHub App (`khe-adventure-pins`, `khe-stories-pins`) with
   auto-merge; Renovate is disabled for them (`renovate.json`). An App PR is
   safe to automerge because `validate.yml` lets the App change nothing but
   its own `:main@` digests, one line for one line, and
   `verify-estate-pins.sh` requires every pinned digest to be attested by its
   repo's `ci.yml` on main, all images of a repo from one commit.
4. **State in named volumes or bind mounts under `/srv/data/<service>/`**,
   never `/home` or arbitrary paths. HA's config is the named volume
   `homeassistant_ha_config`, not `/srv/data`, because the recorder is SQLite
   and `/srv/data` is a soft NFS mount; khe-home-assistant's deploy writes
   its managed files there. State that lives in the checkout: Mosquitto's
   `./data`, and AdGuard's live `config/AdGuardHome.yaml` (gitignored, seeded
   from the committed template, rule 6). `backup.sh` tars HA's config
   volume (plus a recorder dump), TREK's two volumes (plus a DB copy),
   Paperless's own export, the
   Matter server's volume and Mosquitto's `config/`, not its `data/`.
5. **Ingress through the shared `proxy` network** for NPM; separate networks
   isolate databases. The `draft.khe.ee` editor, which runs without an app
   login, sits on `draft-tunnel`, shared only with `cloudflare-tunnel`; the
   tunnel stack owns that network because it deploys first. Mosquitto and
   PAI sit only on `home-internal` (owned by the Mosquitto stack, joined by
   Home Assistant), not on the tunnel's `proxy`. The Matter server is the one
   container on the host network, which Matter's IPv6 and mDNS need; its
   WebSocket listens on the `home-internal` gateway, for HA alone
   ([notes](docs/operational-notes.md#matter-server)). Public traffic enters
   only through the Cloudflare Tunnel, never a forwarded port, and an app
   without a login of its own sits behind Cloudflare Access
   ([estate ADR-022](https://github.com/khelias/khe-architecture/blob/main/decisions/022-home-route-for-access-only-apps.md)).
   Such an app gets a home route (an AdGuard rewrite and an NPM host) only
   while it has no backend that reads the Access identity; today `dash`,
   `trips`, `status`, `stories` and `workshop`. Trips' reader reads no identity
   and writes nothing, so its route stays (point 4).
   The one exception for the private khe-trips atlas is its public demo at
   `khe.ee/trips/`, which holds only invented trips and nothing of the
   family's (khe-retk ADR-018).
   Landing serves it as khe-retk built it, like `/r/`: no edge cache and
   never indexed.
6. **AdGuard's live `AdGuardHome.yaml` is gitignored.** Apply changes as
   delta patches against `AdGuardHome.template.yaml`; replacing it wholesale
   wipes admin credentials and sessions
   ([notes](docs/operational-notes.md#adguard-home)).
7. **Deployment surface changes update their doc in the same commit:** a
   service or domain goes into the services and stacks tables in
   `ARCHITECTURE.md`, a monitor added, renamed or removed in Uptime Kuma into
   the table in `docs/operational-notes.md`
   ([notes](docs/operational-notes.md#uptime-kuma-monitors); the status check
   pages on a difference), a
   service quirk into `docs/operational-notes.md`, a network, DNS,
   Cloudflare or Tailscale change into `infrastructure/*.md`, a security
   model change into `SECURITY.md`.
8. **The edge fallback mirrors the landing and games nginx**
   ([estate ADR-016](https://github.com/khelias/khe-architecture/blob/main/decisions/016-static-fallback-at-the-edge.md)).
   Three Cloudflare Workers (`infrastructure/edge-fallback/`), one a site, serve
   a copy of the static sites when the homelab answers 5xx or not at all. A header,
   redirect or SPA-fallback change in `services/apps/landing/nginx.conf` or
   `services/apps/games/nginx.conf`, or in the header sets they include
   (`landing/*-headers.conf`, `games/*headers.conf`), is mirrored in
   `infrastructure/edge-fallback/src/rules.mjs` in the same commit; the
   Worker tests catch header drift. The allowlist in
   `scripts/edge-fallback-stage.sh` is the only way a tree reaches the copy:
   `trips.khe.ee`, `stories.khe.ee` (`/srv/data/stories/app`), the stories'
   audio and secrets never do, and the adventure `config.js` is a
   stub without `API_SECRET`. The Worker routes live in the dashboard, fail
   open, and are not in `wrangler.jsonc`. games.khe.ee's root is khe-sites'
   launcher build. Its `/assets/analytics-consent.js`, a script that asks nothing, at the old
   consent banner's address
   ([estate ADR-061](https://github.com/khelias/khe-architecture/blob/main/decisions/061-one-statistics-tool-counts-every-public-site-at-the-edge.md)),
   stays on the launcher in the games nginx, in `rules.mjs` and in the staged copy,
   also for lallipall.ee, while saved pages of installed apps ask for it.

## Access and operations

- Proxmox `192.168.0.10` (`pve.khe.ee`, UI on `:8006`); Docker VM
  `192.168.0.11`, SSH `khe@docker-vm` over Tailscale MagicDNS, key auth
  only. Admin credentials live in the VM's `.env` files, except NPM's login
  (in its database) and AdGuard's (in its live `AdGuardHome.yaml`).
- **Sessions on agent-vm** ([infrastructure/agent-vm.md](infrastructure/agent-vm.md))
  are the interactive agent: it works in `~/khe` and reaches docker-vm by
  `docker-vm-agent`, with the same limits as everywhere (estate ADR-023).
- On the VM: `./scripts/deploy.sh status|pull|up|down`, `./scripts/backup.sh`
  (Postgres dumps, config snapshots, HA's config volume and recorder, the
  Vaultwarden and TREK DB copies, the Paperless export). Per service:
  `cd services/<group>/<service> && docker compose up -d`.
- **A push to `main` is the deploy.** `deploy.yml` runs when `services/**`,
  `scripts/deploy.sh`, `scripts/deploy-stacks.sh`, `scripts/lib.sh` (which
  deploy-stacks.sh and the cron backups source), `scripts/homelab-status.sh`,
  `scripts/retire-stack.sh` (the status timer runs those two from the VM
  checkout), `scripts/jobs/**` (the dispatcher's jobs),
  `docs/operational-notes.md` (the status check reads its Uptime Kuma table)
  or the workflow changes: the runner pulls `/home/khe/homelab`
  with `git pull --ff-only` and deploys the stacks changed since
  `.deploy/last-successful-sha`, running a stack's `pre-deploy.sh` before
  (Paperless's and Umami's first `.env`) and `post-deploy.sh` after its `up -d`
  (Alertmanager's reload, Umami's password and sites) when it has one. A manual deploy after that
  push is a no-op.
  One is needed only for changes outside the paths filter or when CI is
  down, and then it is `gh workflow run deploy.yml` (inputs `mode`, `stack`,
  `force_recreate`, `dry_run`). Naming one `stack` leaves the marker, so other
  stacks' pending changes still deploy next time.
- **`scripts/publish-static.sh` publishes static app builds** from this
  checkout on the runner: it renames a staged copy in entry by entry and keeps
  the bind-mounted directory. The deploys of khe-albums' swipe page, the
  private workshop room, khe-trips and khe-home-assistant's demo use it. A change to it
  reaches the runner only with a pull, since it is outside `deploy.yml`'s
  paths filter: dispatch `deploy.yml` with `dry_run`. khe-bunny-tales keeps
  its own swap: its staged tree hard-links the audio store, which a copy
  would duplicate.
- **Rolling back an estate app** is a git change here. Pin every image of
  the app to the same `sha-<full commit>@sha256:<digest>` and push. The pin
  job skips a `sha-` pin, so the rollback stays until the operator returns
  the pins to `:main@sha256:<current>`, the digest from an anonymous
  manifest fetch of `ghcr.io/v2/khelias/<image>/manifests/main`; the next
  app push then moves them again. `homelab-status.sh` prints the revision
  each estate container runs.
- **Automated writers**
  ([estate ADR-007](https://github.com/khelias/khe-architecture/blob/main/decisions/007-automated-writers.md)): Renovate
  automerges Docker patch, minor and digest updates except Home Assistant,
  TREK, Paperless and Umami minors, the Matter server, the critical-infrastructure group and autoheal
  (a monthly PR for review), and Docker Hub updates wait three days first (`renovate.json`), the pin
  Apps automerge estate image pins (rule 3), every merge to `main` deploys,
  and scheduled jobs back up (the offsite prune is attended), verify a
  restore and clean the runner. `edge-fallback.yml` deploys the edge copy hourly when a served tree
  changed; it is undone by disabling the workflow and deleting the two
  Worker routes. `weekly-digest.yml` opens one `agent-digest` issue a week
  from a Claude run on a GitHub-hosted runner, posted by a model-free job
  ([estate ADR-027](https://github.com/khelias/khe-architecture/blob/main/decisions/027-attended-and-unattended-agent-tiers.md),
  [SECURITY.md](SECURITY.md#automated-writers)); it is undone by disabling
  the workflow. The way back from a bad update is to revert its commit on `main`
  and push; for an image that keeps state, also restore its data from the
  backup taken before the update
  ([runbook](docs/runbook.md#undoing-an-automerged-update)).
- **A new app database** gets a consistent copy in `scripts/backup.sh` (Postgres
  through `POSTGRES_JOBS`, SQLite through its backup API) and joins the
  weekly restore check (`restore-verify.yml`; Immich, Vaultwarden, TREK, Paperless, Umami and Home Assistant today) in the
  change that creates it, and one passing restore of it comes before any
  data that is not the family's own
  ([estate ADR-004](https://github.com/khelias/khe-architecture/blob/main/decisions/004-app-backend-and-identity.md) point 6).
- **Check the branch before writing.** The VM pulls `main`, and finished work
  sometimes sits on a feature branch for weeks. A push to the wrong branch
  shows up as "Already up to date" on the VM and "Unknown stack" from the
  deploy.
- **Operations go through `workflow_dispatch`** on the homelab runner:
  `ops-status.yml` refreshes the status snapshot ([runbook](docs/runbook.md)),
  `deploy.yml` deploys, `retire-stack.yml` removes what a stack deleted from
  git leaves on the VM (`apply=false` to see the list). Dispatching `deploy.yml`,
  and `retire-stack.yml` with `apply=false`, is the agent's; `apply=true`
  deletes volumes and stays the operator's
  ([estate ADR-023](https://github.com/khelias/khe-architecture/blob/main/decisions/023-agent-pushes-where-its-session-allows.md)). A workflow never
  takes a shell command as input; that would be SSH under another name.
  Narrow, pre-written actions only.
- **The agent reads the VM through Loki first**, with the official mcp-grafana
  server (`scripts/mcp-grafana.sh`, read-only, Grafana Viewer token in
  `~/.config/khe/grafana-token`): container logs, and `{job="homelab-status"}`
  for the `homelab-status.sh` snapshot that the `khe-homelab-status` timer
  writes every 5 min. This repo's Actions logs are public, so `ops-status.yml`
  prints only the summary. Loki has no per-stream access control, so
  Vaultwarden, Home Assistant, Immich, trips, TREK and Paperless logs are reachable too: query
  only what the task needs, and never quote personal data or tokens from them.
- **`docker-vm-agent <verb>` for what Loki does not show** (estate
  ADR-023), on the laptop, the Windows desktop and agent-vm, where it is called by its full
  path `/usr/local/bin/docker-vm-agent` ([agent-vm.md](infrastructure/agent-vm.md)): user `agent` on docker-vm has no
  sudo and no docker group, and its key runs only `scripts/agent-ops.sh`,
  installed root-owned by `scripts/setup-agent-user.sh`
  ([SECURITY.md](SECURITY.md#the-workspace-agent-agent-vm)).
  `docker-vm-agent help` lists the verbs; the list is copied nowhere. Loki
  through mcp-grafana comes first, and Prometheus and Alertmanager are read
  through Grafana too. A new verb is an edit to `agent-ops.sh` and its test,
  a push, then the operator's `ssh -t khe@docker-vm "cd ~/homelab && git
  pull --ff-only && sudo scripts/setup-agent-user.sh"`, which shows the
  dispatcher's diff before installing it. A one-off data job is a script and
  a conf in `scripts/jobs/`, pushed to `main`, which pulls it, then
  `docker-vm-agent job-run <job> [KEY=value]` and `logs agent-job-<job>`; a
  new area or a write mount is a dispatcher change, and before any run that
  writes the agent asks in chat, naming the job and what it changes. A change to the host still goes through git and a
  deploy, never an edit on the VM; anything that needs root or the docker
  group beyond the verbs (the runbook's procedures, fetching a secret,
  deleting data) is a handover `ssh -t khe@docker-vm "..."` for the operator.
  The one verb that deletes is `print-delete`: one file of the print store,
  named by its key and hash (estate ADR-055,
  [service choices](docs/service-choices.md)).
- **Fork PRs can reach the runner**, since every deploy and operation runs
  there: approve a fork run as the workspace `AGENTS.md` says
  ([estate ADR-023](https://github.com/khelias/khe-architecture/blob/main/decisions/023-agent-pushes-where-its-session-allows.md)
  point 5).

## Working on Home Assistant

The procedure (API, token, reloads, the dashboard generator) is in
[khe-home-assistant's AGENTS.md](https://github.com/khelias/khe-home-assistant/blob/main/AGENTS.md);
its deploy writes the config into the `homeassistant_ha_config` volume and
never restarts HA. What stays here: the container in
`services/home/homeassistant/docker-compose.yml` and its volume, the image
pin, the Renovate hold on HA bumps and the backup in `scripts/backup.sh`
([notes](docs/operational-notes.md#home-assistant)).
