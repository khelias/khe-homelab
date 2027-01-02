# Security Policy

## Reporting a Vulnerability

Report a vulnerability privately with the **Report a vulnerability** button
on this repository's Security tab, as the
[default policy](https://github.com/khelias/.github/blob/main/SECURITY.md)
describes, not in a public issue.

## Supported Scope

Only the current `main` branch and the live homelab deployment are supported.
This is a personal infrastructure repository, so there is no formal SLA, but I
treat reports that could affect users, data, deployment credentials, or service
availability as high priority.

## Content Security Policy

khe.ee sends one CSP from `services/apps/landing/nginx.conf`, mirrored in the
edge fallback's `rules.mjs`. Only `/ha/` is wider: it adds `worker-src 'self'
blob:`, and `'unsafe-eval'` and `'wasm-unsafe-eval'` in `script-src`, so
three.js's KTX2 loader can decode textures for the 3D house's Foto style in a
worker it starts from a `blob:` URL. The worker's Basis transcoder compiles
WebAssembly and builds its bindings with `new Function`, which only
`'unsafe-eval'` allows. `/ha/` already allows inline script, and it is a static
demo with no login and no visitor data, so the eval adds little there; no other
path has it.

`/ha/demo/` keeps `/ha/`'s policy but sends `frame-ancestors 'self'` instead
of `'none'`: the `/ha/` page shows the demo in a window. Only khe.ee's own pages
may frame it, and every other path, its 404 page included, still refuses framing.

## Automated writers

A merge to `main` deploys to the VM, so every automated writer to
this repo is bounded by the required `validate.yml` check:

- **Renovate** opens image bump PRs and automerges patch, minor and digest
  updates outside the critical-infrastructure group, except Home Assistant,
  TREK and Paperless minor releases, which wait for review. It is disabled for the
  estate's own images (`ghcr.io/khelias/*`).
- **Per-repo pin Apps** (`khe-adventure-pins` for `khe-ai-adventure`,
  `khe-stories-pins` for `khe-stories`) open the
  estate image pin PRs with auto-merge. An App has Contents and Pull requests
  write here and nothing else, so it cannot change workflow files. The guard
  in `validate.yml` fails any PR the App wrote or pushed to that changes more
  than its own `:main@sha256:` digests, and `scripts/verify-estate-pins.sh`
  fails any PR whose `ghcr.io/khelias/*` digests are not attested by their
  repo's `ci.yml` on `main`, or whose images of one repo come from different
  commits. The accepted residual risk (the App can merge or fast-forward an
  already-green change it did not write) is in [estate ADR-008](https://github.com/khelias/khe-architecture/blob/main/decisions/008-container-images.md).
- **The workspace agent in TREK** changes the family's trip plans over TREK's
  MCP endpoint, in sessions the operator starts
  ([estate ADR-004](https://github.com/khelias/khe-architecture/blob/main/decisions/004-app-backend-and-identity.md) point 8).
  Its key is a machine client with six write scopes (trips, places,
  reservations, budget, to-dos, packing); deleting a trip is a scope of its
  own, which it does not have. The id and secret are on the operator's laptop
  in `~/.config/khe/trek` (mode 600). TREK does not record who changed a
  place, a day or a booking, so the way back is the nightly copy and a
  read-back saved before each batch of changes. Undone by deleting the
  client in TREK.
- **The workspace agent in Paperless** reads and files the family's documents,
  bank statements and tax papers included, over its API and a third-party MCP
  server, in sessions the operator starts
  ([estate ADR-004](https://github.com/khelias/khe-architecture/blob/main/decisions/004-app-backend-and-identity.md) point 8).
  Its user `claude` may view, add and change documents and their labels; it has
  no delete right, and none at all on workflows, users, share links or
  settings, which could delete or send documents for it
  (`services/apps/paperless/accounts.py`). Mailing a document needs only the
  view right, so Paperless has no mail server set and must not get one. What it reads goes to Anthropic. A
  document's text can try to steer it, and a session has other tools that
  reach the internet; the rights above bound what happens in Paperless, not
  that. The token is on the operator's laptop in `~/.config/khe/paperless`
  (mode 600). Paperless records who changed what; a replaced file stays as an
  earlier version, and the way back is the nightly export and a read-back
  saved before each batch. Undone by switching the user off in Paperless.
- **The trips reader** (`trips-reader`, khe-retk ADR-019) reads the family's
  trips from TREK with a machine client that has six read scopes and nothing
  that writes, and their linked photos from Immich with a key that can only
  read and view. Both are in `services/apps/trips/.env` on docker-vm (mode
  600), with the home coordinate it leaves out. It answers without a login, so
  only the trips stack's nginx reaches it, behind Access from outside and open
  on the LAN and the tailnet as the atlas is. Undone by deleting the client in
  TREK and the key in Immich.
- **A plan share's live trip** (khe-retk ADR-019): the landing server answers
  `khe.ee/r/<slug>/trip.json` and `khe.ee/r/<slug>/t/<picture>` from the reader,
  through the trips nginx, which is the one path on the public internet that reaches
  it. The reader answers only a slug the overlay marks as a plan share, matched
  whole, and only that trip's own place pictures, with a limit of 1200 requests a
  minute for all slugs together; the trip is the share filter's, never the journal.
  Not cached at the edge (`private`). Undone by removing the two locations from
  landing's nginx, after which a share shows what it was built with.
- **autoheal** restarts any container whose healthcheck reads unhealthy,
  through a socket proxy that allows container reads (list and inspect,
  every container's environment included) and restart, stop and kill,
  nothing else; it writes no code
  ([notes](docs/operational-notes.md#autoheal)).
- **The edge fallback sync** (`edge-fallback.yml`, hourly) deploys two
  Cloudflare Workers with a copy of the public static sites
  ([estate ADR-016](https://github.com/khelias/khe-architecture/blob/main/decisions/016-static-fallback-at-the-edge.md)).
  Its API token can edit Workers in the one account and zone only and sits in
  the `edge-fallback` environment, which only `main` can use; the workflow
  never runs on pull requests. The staging script copies an allowlist of
  public trees, fails on a symlink or an `apiSecret` value, and replaces the
  adventure `config.js` with a stub, so the private trips atlas and the API
  secret never reach Cloudflare.
- **The nightly offsite backup** (`offsite-backup.sh`, cron 03:00) holds an
  R2 token that can delete. The bucket lock refuses every delete outside
  restic's `locks/`, so the run only adds; pruning is an attended step. Its
  one other write is a conditional PUT to a sentinel that proves the lock
  (409 locked, 412 unchanged otherwise). It carries the print store too, so a
  file deleted there with `print-delete` stays in the snapshots until a prune.
  The lock holds only while no Cloudflare credential on the VM or its runners
  has R2 rights: the edge fallback token has none, NPM's DNS-01 token is Zone
  DNS only and the tunnel token is not an API token
  ([offsite-backup.md](infrastructure/offsite-backup.md#bucket-lock)).
- **The makett preview deploy** (khe-makett `ci.yml`, on a push to `main`
  or a manual run from it) deploys the Worker `makett-preview` on
  `makett.khe.ee`, behind Cloudflare Access, after the repo's full check
  passed at the same commit ([infrastructure/cloudflare.md](infrastructure/cloudflare.md#workers-routes)).
  Its token is custom, Account Workers Scripts Edit and Zone Workers Routes
  Edit on `khe.ee`, and sits in that private repo's secrets, since GitHub
  Free has no environments there; only its one collaborator can push.
  Accepted risk, 2026-11-26: Workers Scripts Edit is account-wide, so a
  leaked token could overwrite the edge fallback Workers and `khe-count` too, and then what
  the edge serves when the homelab is down and the token to `stats.khe.ee`; undone by revoking the token and
  redeploying the copy with `gh workflow run edge-fallback.yml`. The Worker refuses a Stripe key
  whose mode differs from its `STRIPE_MODE` (`test` here), so the preview
  cannot take real money.
- **The snow globe** (khe-kuul, `kuul.khe.ee`, public) can be written to by
  anybody: a short link's text goes into its D1 `khe-kuul`, locked in the sender's
  browser with a key that is only in the link's `#` part, so neither we nor a leaked
  database can read it (khe-kuul ADR-001). A write is 4 KB at most, never over
  another, 60 a minute from one address and 2,000 a day, so that the shop's gift
  cards keep their share of the free D1 writes. One is deleted by its link with
  khe-kuul's `scripts/delete.mjs`. The Worker also reads one R2 bucket of the state's open
  data, `taskukodu-geo3d`, counts steps without who took them, keeps no log and is
  deployed by hand. A visitor's
  browser sends the address to the state's address search, the building's number
  to the building register and the house's place to the state's height map; our Worker
  sees only which 500 m square is asked for.
  It shares the free quota with the edge fallback and `makett.khe.ee`, so a busy day,
  or a script, can stop the fallback until midnight UTC. Accepted, 2026-12-30.
- **The visit counter** (`infrastructure/edge-count/`, the Worker `khe-count`,
  deployed by hand) sees each opening of a public page and sends Umami the site, the
  path without any key, the site before, the browser's name and the address.
  Umami stores no address ([notes](docs/operational-notes.md#umami)); the
  Worker keeps no log. It enters `stats.khe.ee` with an Access service token
  that opens that application alone: a leaked one could add false visits and
  reach Umami's login page. Undone by deleting the token and the Worker's routes.
- **The building tiles** (khe-geo `tiles.yml`, a manual run
  from `main` only) rebuild the LoD2 tiles of the address preview and the snow globe from Maa- ja
  Ruumiamet's open data and upload them to the R2 bucket `taskukodu-geo3d`.
  Its R2 S3 token is Object Read & Write on that one bucket, so it gives no
  rights over the offsite backup's bucket and the bucket lock's condition
  above still holds; it runs on a GitHub-hosted runner. The run refuses a
  set with under 95 % of the live buildings. Accepted risk, 2026-11-30, amended
  2026-12-31: the token sits in an environment that only `main` may use, and
  a leaked one could overwrite the public tiles, so every preview shows
  wrong houses until the next run; undone by revoking the token and running
  the workflow again.
  khe-geo's `found.yml`, by hand from `main` too, puts the chimneys measured on
  the homes beside them in `found/v1/` with the same token, and only from a run of
  `heights.yml` on `main`, which holds no key. `tiles.yml` does not undo those:
  run `found.yml` again on a good run, whose artifacts are kept for 90 days, or
  upload what khe-geo's release `points-2027-01` keeps of the first one.
- **The weekly digest** (`weekly-digest.yml`, Friday night) opens one issue
  labelled `agent-digest` and closes the previous one
  ([estate ADR-027](https://github.com/khelias/khe-architecture/blob/main/decisions/027-attended-and-unattended-agent-tiers.md)).
  It runs on a GitHub-hosted runner, never the homelab runner, and pushes no
  code. Claude runs in a job whose `GITHUB_TOKEN` can only read and whose
  tools are a fixed list of `gh` reads, file reads, WebFetch and writing
  `digest.md`; a step with no model copies the updates waiting for approval
  from Renovate's own Dependency Dashboard into a file; a second job with `issues: write` and no model adds a
  section on top when Renovate has not edited that Dashboard for ten days, scans the file
  for secrets and personal data, defuses mentions and cross-repo references,
  and posts it (`scripts/agent-digest-post.sh`). The Claude subscription token
  sits in the `agent` environment, which only `main` can use, and is
  stripped from the commands Claude runs, which run in Claude Code's Bash
  sandbox, reach only GitHub and get their own PID namespace (its Unix-socket
  filter is off, because Ubuntu's bwrap profile stops it, and the runner's
  Docker socket is closed instead); outbound traffic from that job is
  open, so an injected run could still send it out, which spends the
  subscription until the token is revoked. The token from `claude
  setup-token` is valid for a year (created 2026-11-14): renew it in the
  environment before it lapses, or the job fails at its first call. Undone
  by disabling the workflow, revoking the token in claude.ai and deleting
  the issue.
- **The factory** (agent-vm, `khe-factory.timer`, every night) takes work cards from the
  queue, each in a session of its own, and publishes the changes by itself, in the repos its
  token covers, never khe-workspace
  or this one ([estate
  ADR-059](https://github.com/khelias/khe-architecture/blob/main/decisions/059-the-factory-finishes-ready-cards-on-agent-vm.md),
  [runbook](infrastructure/agent-vm.md#the-factory)). Nobody is there to refuse a step, and the
  commit gate runs a repo's check outside Claude's sandbox, so the limits are the unit's and
  its own user's: no sudo; no sight of the operator's home, with its ssh keys, house tokens and
  logins, or of the VM's other processes; no route to the home network or the tailnet, nor to
  tailscaled, which would dial for it, and no ssh login; and the workspace root, with the
  hooks, rules and programs that steer it, belongs to root, as does the folder it stands in.
  Its own settings and memory are wiped before each session. The test browsers are downloaded
  before the session, by the same user inside the same unit, so the session's sandbox opens no
  further host and no Unix socket for them. Its GitHub token cannot change
  workflows, secrets or settings. Its settings deny connectors, MCP servers, the web tools and
  every skip of the gate. Accepted risk, 2026-12-29: its outbound traffic is open to code the
  gate runs, and that code can read both its keys and its clones, the private khe-meta with its
  notes about the house among them, and send them out. What it plants in its own clones or
  caches lasts to later sessions, the same night's too, inside the same limits. What it pushes outlives it: the apps
  deploy, a khe-home-assistant change reaches the house through the homelab's runner once its
  pull request's checks pass, and the operator's sessions later pull and run that code, on this
  VM with sudo. Undone by `sudo systemctl disable --now khe-factory.timer` and revoking both
  keys; a suspected misuse also by `sudo userdel factory && sudo rm -r /home/factory` and a
  rerun of the setup.
- **Home Assistant DHW price control** (`khe-home-assistant`
  `config/packages/heating_price.yaml`) is opt-in behind
  `input_boolean.boileri_hinnajuhtimine` (off by default). While on, it writes
  only the Daikin Altherma hot-water tank target over the LAN WebSocket,
  clamped to 45-55 °C from the day-ahead electricity price forecast, skipping
  when the tank is off, in `performance` boost or in its weekly 60 °C
  anti-legionella cycle (`temperature >= 60`). Turning the toggle off, or
  losing the price sensor for 15 minutes while on, restores 55 °C.
  Ventilation stays read-only. Undone by turning off
  `input_boolean.boileri_hinnajuhtimine` in Home Assistant (which restores
  55 °C immediately) or reverting `heating_price.yaml`.
- **Home Assistant heating price control** (same file) is opt-in behind
  `input_boolean.kutte_hinnajuhtimine` (off by default). While it and the
  floor heating are on, it writes only the Daikin Altherma's heating curve
  shift over the LAN WebSocket: the household's own shift
  (`input_number.kutte_baasnihe`) plus a price step from the day-ahead
  forecast, the step clamped to the size the household sets (1 to 3 K) and
  the sum to the unit's -10 to 10. Within a calendar day it reduces at most
  4 hours in a row, then not for 2, and at most 8 hours in all; below -10 °C
  outdoors it reduces by at most 1 K. It never switches the heating on or
  off. Turning the toggle off, or losing the recommendation for 15 minutes
  while on, puts the household's shift back, repeating the write for up to
  30 min until the unit reports it. With the toggle off
  it writes only that shift, when it is changed. Undone by turning off
  `input_boolean.kutte_hinnajuhtimine` (which puts the shift back at once) or
  reverting `heating_price.yaml`, after which the unit keeps the last written
  shift until it is set by hand.

The pages that git-sync containers fetch are outside that check: khe.ee and the
games hub's front page from khe-sites, lallipall.ee and games.khe.ee/study from khe-study,
khe.ee/workshop from khe-workshop. Each looks at its repo's branch `site` every two minutes, so whoever can push to that
repo can put pages and scripts on the site within minutes. They get no further:
the containers hold no credential, have no Docker socket and write one folder
each, which nginx reads. No fork's pull request can write the branch.

Two private rooms go further: the deploys of khe-bunny-tales and khe-workshop-data run a script of
the public khe-stories and khe-workshop on their runners here, which have the docker group, from the
newest `main` commit whose checks passed. So whoever can push to those repos' `main` or `site` can run code on this host within a
day, as with khe-retk and khe-trips. No fork's pull request can, and no npm package runs in these two
([estate ADR-001](https://github.com/khelias/khe-architecture/blob/main/decisions/001-repo-per-product.md)).

## Automated readers

- **The Uptime Kuma check** in `homelab-status.sh` reads Kuma's `/metrics` on
  the VM's own port 3001 with an API key in `/home/khe/.config/kuma/metrics-key`
  (mode 600, never in git or in a command line). Kuma accepts the key for
  `/metrics` only. The metrics carry every monitor's URL and hostname; the
  check reads names and types alone into the status log
  ([notes](docs/operational-notes.md#uptime-kuma-monitors)).
- **The agent's log reader** is mcp-grafana on the operator's laptop and on
  agent-vm, run read-only by `scripts/mcp-grafana.sh` with a Grafana service
  account token of role Viewer in `~/.config/khe/grafana-token` (mode 600,
  never in git). It talks plain http to Grafana's published port, which the
  LAN and the Tailscale subnet route reach (see Network exposure). Loki itself has `auth_enabled: false` and
  is reachable only on the `observability` Docker network: Alloy pushes to
  it, Grafana reads it, the ruler sends to Alertmanager, and Uptime Kuma
  probes it; Kuma's login is behind Access from
  outside.
- **Grafana holds one Cloudflare credential**, `CLOUDFLARE_ANALYTICS_TOKEN` in
  `services/observability/grafana/.env` on the VM: an account-owned token with
  Zone Analytics Read on `khe.ee` only, no R2 rights, so it cannot touch the
  offsite bucket. The Infinity datasource allows only `api.cloudflare.com`.
  The Visitors dashboard shows totals, but the datasource can still return
  `clientIP` to anyone who may query it, the agent's Viewer account included.
- **node-exporter** mounts the VM's `/` read-only without the mounts under
  it, so the `/srv` NFS shares are not in it: the Vaultwarden
  database there is world-readable today (each day's backup is `khe`'s alone). It runs as `nobody`,
  so it cannot enter `/home/khe` (mode 700, the checkout and its `.env`
  files) or use the Docker socket. It serves only metrics. It and Prometheus sit only on the
  `observability` network with no published port; Prometheus has no auth
  and no admin or lifecycle API, so anything on that network can query it
  and nothing more.
- **The work cards' copy** (`scripts/export-cards.py`, nightly in `backup.sh`) reads
  the private khe-meta repo's issues with a fine-grained token of Issues: read
  on that repo alone, in `/home/khe/.config/khe/cards-token` on the VM (mode
  600, never in git). The copy lies with the other backups, closed to other
  users and encrypted offsite ([notes](docs/operational-notes.md#work-cards)).
- **Public Actions logs** get only aggregate output: `ops-status.yml` prints
  the snapshot's summary, and the snapshot itself goes to Loki.
- **Homepage** (dash.khe.ee, internet-facing behind Access) reads Docker
  through `homepage-socket-proxy`, not the socket: no writes or exec, but
  `CONTAINERS: 1` still lets it inspect every container, environment included.
  Its only host mounts are `./config` (read-write, Homepage writes sample files
  there) and `./images` (read-only, public logos and the typeface); the `/srv` share, with backups, runner credentials and service
  data, is not mounted.

## The workspace agent (agent-vm)

agent-vm runs the operator's Claude Code agent, always on
([infrastructure/agent-vm.md](infrastructure/agent-vm.md); in plain words:
[docs/agent-vm-in-plain-words.md](docs/agent-vm-in-plain-words.md)). What
that means for the blast radius:

- It holds an ssh key for user `agent` on docker-vm, which has no password,
  no sudo and no docker group. docker-vm takes the key only from agent-vm's
  LAN and tailnet addresses, with `restrict` and a forced command: the
  root-owned dispatcher (`scripts/agent-ops.sh`), whose verbs read
  containers, logs, the host, the journal and the firewall, restart a
  container, add story audio files whose bytes hash to their name, put, get
  and delete files of the print store (estate ADR-055; `print-delete` is the
  first verb that deletes) and run a one-off data job from `main` in a container without network or
  capabilities, on one listed `/srv/data` folder
  ([service choices](docs/service-choices.md), `docker-vm-agent help`). It checks every argument, logs each call with
  `logger -t agent-ops`, refused ones too, and runs its root part through one
  sudoers entry that checks the arguments again; sshd's Match block gives
  `agent` no TTY and no forwarding. `docker-vm-agent`, the client, is
  root-owned on agent-vm and, called by that path, runs without a tap (a
  session can write `~/.local/bin`, first in PATH): the list on docker-vm is
  the boundary. That also closes the detour a session once took through
  docker-vm round the sandbox's host list. Its one reach into local files,
  `file=` on the print verbs, stays under the workshop data's `projects/`. The
  laptop holds a key of its
  own, for its tailnet address. The VM pushes to GitHub as the operator,
  under
  [estate ADR-023](https://github.com/khelias/khe-architecture/blob/main/decisions/023-agent-pushes-where-its-session-allows.md).
  Accepted, 2026-12-05: a push to `main` still deploys as `khe`, whose
  runner has the docker group, so the agent's own user closes the root
  shell, not the deploy route, which stays in git and the Actions log, nor,
  since 2026-12-28, a workflow on a branch (the `workflow` scope below). And
  `setup-agent-user.sh`, which installs the dispatcher, runs with sudo from
  a checkout a session can push to, accepted like `setup-agent-vm.sh`: it
  shows the dispatcher's diff and installs it only on the operator's yes.
  Undone by putting the agent-vm key back in `khe`'s `authorized_keys` and
  removing the `agent` user, `/etc/sudoers.d/khe-agent` and
  `/etc/ssh/sshd_config.d/20-agent.conf`.
  It is reachable only over the LAN and the tailnet, with keys-only sshd and a
  default-deny firewall that Tailscale does not bypass
  ([tailscale.md](infrastructure/tailscale.md)).
- It holds the Home Assistant long-lived token (`~/.config/khe/ha-token`)
  and so controls the house: the attended tier of
  [estate ADR-027](https://github.com/khelias/khe-architecture/blob/main/decisions/027-attended-and-unattended-agent-tiers.md),
  a session the operator starts and steers. Every run of `ha-ws.py` or
  `ha-dashboard.py` asks the operator, and it writes no heat pump or
  ventilation setting. Undone by removing `ha-token` from the
  VM and revoking it in Home Assistant.
- It can start prints on the house's 3D printer
  ([agent-vm "MCP servers"](infrastructure/agent-vm.md#day-to-day)):
  the `k2` MCP server reads the printer's state, files and camera, switches
  its chamber light and uploads a sliced file without a tap, since none of
  that starts anything, and starts a print only after a prompt that the
  server's own code forces on every call, which no permission rule lifts.
  Print and light refuse unless the printer is idle, print and upload refuse
  a file whose side fan goes above S38 and read only an absolute path to a
  plain file under `~/khe` or the session's temp folder, opened without
  following a link, so an untapped upload sends nothing but the file named.
  The server writes no printer configuration and restarts no Klipper.
- Its MCP servers (`grafana` and `k2`) run outside the sandbox with the VM's
  LAN reach, so the VM has only those listed in the root-owned
  `/etc/claude-code/managed-mcp.json`, whose exclusive control keeps a
  session from adding a server of its own, and each runs a root-owned copy
  in `/usr/local/lib/khe/` that a session cannot change, `k2` through
  `/usr/bin/python3 -I` rather than the `python3` that `PATH` finds first.
  The setup script takes the K2 files from khe-meta's `origin/main`, which a
  session can push to, so it shows the diff against the installed copies and
  installs only on the operator's yes: reading that diff is the review.
  mcp-grafana's wrapper comes from the setup's own checkout, which already
  runs as root. The copies hold against sessions, not against a setup
  rerun: the setup runs repo build code (`npm ci`, the stories app build,
  `pip install -e`, `workspace.sh`) as `khe` with passwordless sudo, and
  that code is session-editable, so a rerun after a session was misused
  could replace them. Accepted with the rest of the VM's sudo (estate
  ADR-027). The camera runs Debian's root-owned `chromium`. The printer's
  address is in `~/.config/khe/k2-printer.json`. Slicing and OpenSCAD run
  inside the sandbox with no network, from pins that live with the repos
  that use them. Undone by deleting `/etc/claude-code/managed-mcp.json`,
  reverting the setup and template commits, rerunning `setup-agent-vm.sh`
  and deleting the address file.
- Its sessions start in auto mode, so edits and most commands run on the
  classifier's judgement, not a tap, and run in Claude Code's Bash sandbox in
  strict mode: no unsandboxed retry, and Bash's outbound traffic only to the
  template's hosts (GitHub, npm, PyPI, Anthropic, Debian, Playwright's
  downloads, and the Hinnavaatlus forum and site for khe-deals), with no
  per-command extra host. Connector calls do not pass through the sandbox
  (below). Sandboxed commands cannot read `~/.ssh`,
  `~/.config/khe` (the HA and Grafana tokens) or Claude's credentials, and the
  Read tool is denied the same paths. The gh token in `~/.config/gh/` stays
  readable, because `gh` and git's credential helper need it. Of the commands
  Claude runs, only `docker-vm-agent`, `ssh`, `scp` and the two HA scripts
  run outside the sandbox, and only when written alone on the command line. Claude Code's
  hooks, the commit gate among them, and the MCP servers of the managed list
  (above) run outside it too. Its settings template
  (`infrastructure/agent-vm/claude-settings.json`) is the floor: every `ssh`,
  `scp` and `sftp` asks the operator, in auto mode too, and `docker-vm-agent`
  does not; a push runs without a
  prompt only as `git push ...`; bypass mode is disabled. The claude.ai
  connectors (Claude Docs, Drive, Gmail and the like) load as they do on the
  laptop, chosen on 2026-11-17 so that the VM does what the laptop does. The
  risk accepted with it: connector calls run outside the Bash sandbox and
  reach Google and claude.ai as the operator, and a session in auto mode,
  steered from the phone, can read and write there on the classifier's
  judgement, with no tap, so something it reads could lead it to send data
  out that way. Undone by setting `disableClaudeAiConnectors` back to `true`
  in the template, rerunning `setup-agent-vm.sh` and restarting
  `remote-control`. The commit gate also refuses a push that
  could run a command of its choosing (`--receive-pack`, `--exec`, any
  global option but `-C`, `GIT_SSH*`, an ASKPASS) or whose options it cannot
  read, the other road out of the sandbox.
- The claude.ai account (2FA on) drives an always-on agent with that reach
  through Remote Control, so Require trusted devices is on: a phone or
  browser enrols with a passkey before it can steer a session.
- The gh token has the `workflow` scope, chosen by the operator on 2026-12-28
  so that no repo's work waits for the laptop. A pushed workflow runs from any
  branch, on the repo's homelab runner too, whose user has the docker group,
  and reads the repo's secrets. An environment limited to `main` does not hold
  against this token, which administers the repos. What is left are rules, not
  boundaries: the commit gate, which passes only reads through `gh api`, the
  security review of every workflow change, and a person for one that widens
  permissions, secrets or runner access (workspace `AGENTS.md`). The Actions
  log shows a run until somebody with this token deletes it. Undone by
  revoking GitHub CLI in GitHub's Settings, Applications, which ends the token
  itself, and signing `gh` in again without the scope.
- A Claude Code cloud session would skip the commit gate; the Claude GitHub
  App, which gives those sessions write access, was uninstalled on 2026-11-14
  (with Google Labs Jules) and is not to come back without a decision.
  Projects, whose threads could run either way, reached the account on
  2026-11-16; its threads are sent with Work locally, to agent-vm.
- Its `vzdump` backup holds the GitHub, Claude and ssh credentials: it stays on
  a storage that is not exported to docker-vm and is not copied offsite.
- Two things are scheduled here: the factory ([Automated writers](#automated-writers)), under
  limits of its own, and the morning note, a session of khe's that a timer opens with a list a
  script made from the work cards. Accepted, 2026-12-31: that list holds card titles and first
  lines, which the factory can write, so a misled factory could speak to a session with khe's
  rights before the operator answers. The text is cut to one short line without markup, the
  prompt calls it data, and a push, `gh pr` and `docker-vm-agent`, which other sessions run
  unasked, ask in this one. It starts in auto mode like them, so edits and connectors are
  left to that mode's own check (the operator's choice, the same day). Other
  work without the operator in the session runs
  on GitHub-hosted Actions, never on this VM (estate ADR-027, the weekly
  digest under Automated writers). Merges follow estate ADR-023 as on the
  laptop.
- Accepted, 2026-11-14: the permission rules and the commit gate guard
  against mistakes, not an adversary. A session the agent was talked into
  misusing has sudo on the VM and owns `~/khe`, Bash rules do not match every
  spelling of a command, a git hook or `core.sshCommand` written earlier runs
  on the next allowed push (khe-study's husky hooks live in the work tree,
  so a new `.husky/pre-push` is an ordinary edit, silent in auto mode), and
  the sandbox lets traffic reach github.com, so a sandboxed command could
  still send out the GitHub token or the repos there; `ssh`, `scp` and the
  HA scripts, which the agent can edit, run with full access after the
  operator's tap, and `docker-vm-agent` with no tap, reaching only the
  verbs; and the commit gate runs a repo's `check:` and git
  with full access and no tap, so a check script, a dependency, a
  test browser, a file of npm's cache or a git config that a sandboxed command changed runs outside the sandbox at the
  next commit; the session-start hook does the same with the workspace
  scripts and git at every session start, with no commit. `npm ci` and the
  setup's `pip install` can run dependency code as the user that holds the
  keys, and `create-vm.sh` fetches the Debian image over https without a
  checksum. The next control, if the
  VM starts reading more untrusted content, is an egress allowlist in the
  Proxmox firewall on the VM's NIC, out of the agent's reach.
- Accepted, 2026-11-19: what an agent-vm session pushes or saves reaches the
  laptop at its next session start. The laptop's hook fast-forwards the
  repos under `repos/`, so a pushed commit is there without a pull and its
  `check:` runs at the laptop's next commit in that repo, and the memory sync
  copies the notes agent-vm sessions saved into the memory the laptop's
  sessions load, naming each one in the session's opening lines. The
  workspace root, which holds the hooks and the commit gate, is only
  reported, never fast-forwarded, on either machine.

## Access model

Independent layers, each a way in with its own control:

- **External access, Cloudflare Tunnel.** Cloudflare terminates TLS and
  forwards to the containers over an outbound-only tunnel. Immich,
  Vaultwarden and TREK answer there with their own login. The private apps
  (the dashboard, status, trips, stories, the workshop's private room, the
  pages editor) sit behind Cloudflare Access with email OTP.
- **Remote admin, Tailscale.** The Docker VM is a Tailscale subnet router
  for the LAN, so a Tailscale device reaches the Proxmox UI, AdGuard, NPM
  admin and SSH to the VM. It also lets phones pass Cloudflare's 100MB upload
  limit: large Immich uploads go straight to NPM over the VPN.
- **LAN access, wildcard certificate.** A `*.khe.ee` Let's Encrypt
  certificate on NPM (Cloudflare DNS-01, auto-renewing) gives every LAN
  service HTTPS without per-service certificates. AdGuard's split-horizon DNS
  sends the LAN-served names to the VM at home, so a photo upload never
  leaves the house.
- **Host hardening.** SSH on the VM takes keys only. UFW and fail2ban run on
  the VM, though UFW does not filter Docker-published ports (below).
  Homepage, autoheal and Alloy reach Docker through a socket proxy each
  (Tecnativa's for Homepage and Alloy, linuxserver's for autoheal) instead
  of mounting `docker.sock`. Every secret is in a `.env` file on the
  VM and never committed.

## Network exposure

The router forwards no ports; the internet reaches the homelab only through
Cloudflare Tunnel. The edge fallback Workers sit in front of the tunnel on
`khe.ee/*`, `games.khe.ee/*` and `lallipall.ee/*` and add no path into the homelab: they
forward the request as it came and, on failure, answer from their own copy. Docker-published ports bypass UFW, because Docker's
iptables rules come before UFW's, so every published port (Grafana's 3030
included) is reachable from the LAN and over the Tailscale subnet route,
whatever the UFW port list says. The published ports are only those with
no other way in: NPM's 80, 443 and admin 81, AdGuard's DNS 53 and admin
8080, Grafana's 3030 (`mcp-grafana.sh`), Uptime Kuma's 3001 (the push URLs
of docker-vm and the Proxmox host) and Home Assistant's 8123 (the
NVR's event push and the HA scripts); Homepage and Immich publish none and
open only through NPM and the tunnel. Mosquitto and PAI (the alarm bridge)
are on `home-internal` only, shared with Home Assistant and not with
cloudflared or the public sites. The Matter server runs on the host network,
so ufw filters it: its unauthenticated WebSocket is open to `home-internal`
alone, and only unicast mDNS from the LAN's IPv6 prefixes is let in for it
([notes](docs/operational-notes.md#matter-server)). `dash`, `trips`, `stories` and `workshop` open without a
login, and `status` without Access (Kuma keeps its own login), from the
LAN and the tailnet, through AdGuard rewrites and NPM
([estate ADR-022](https://github.com/khelias/khe-architecture/blob/main/decisions/022-home-route-for-access-only-apps.md)).
`home.khe.ee`, `swipe.khe.ee` and `docs.khe.ee` are LAN and Tailscale only (not on Cloudflare
Tunnel). `docs` is Paperless behind its own login; its files are in local
volumes. It logs file names, which reach Loki. `swipe` (khe-albums ADR-002) and `immich-swipe` sit on `proxy` only
(isolated from `immich-internal`), publish no host port and hold no
server-side secrets. On `swipe` the browser keeps a scoped Immich key
(`khe-swipe`, no `asset.delete`, `asset.update` or `album.delete`) in a
`Path=/api; Secure; SameSite=Strict` cookie that nginx turns into
`x-api-key`; nginx passes only the method and path pairs the page uses,
drops the client's query string, Cookie and other Immich credentials, and
refuses a write without `X-Khe-Swipe: 1` and a JSON body type, which a form
on a sibling `*.khe.ee` host cannot send. The key's
`albumAsset.create`/`delete` still reach every album the operator owns, and
a lost phone means deleting the key in Immich.
`photos.khe.ee` has Immich's own login and no second factor, which Immich
does not offer, so each account needs a long password of its own. The
`immich-gate` nginx in front limits the tries
([notes](docs/operational-notes.md#immich)).
`trek.khe.ee` is on the tunnel alone, with no Access and no home route, so
its login page is open to the internet, through an nginx that only adds a
stylesheet and keeps no log
([estate ADR-022](https://github.com/khelias/khe-architecture/blob/main/decisions/022-home-route-for-access-only-apps.md)
point 3). Registration is closed and a second factor is required of everyone
([notes](docs/operational-notes.md#trek)). Sign-ins are limited per address,
which does not hold against someone with many of them, so each account has a
long password of its own. Accepted, 2026-12-13: TREK serves place pictures,
trip and journal covers and profile pictures (`/uploads/places`, `covers`,
`journey`, `avatars`) without a login, under random names that cannot be
guessed and with the location taken out, so whoever has a picture's link sees
it; trips, documents and the journal's other photos need the login. TREK's
encryption key is in the daily backup, as Vaultwarden's data is, readable to
`khe` alone; the key that signs sessions is left out of it.
Behind both routes, `stories.khe.ee/api/` asks for a paired phone of its own:
a parent pairs it once with the family phrase, four random words, which is
tried at most five times an hour per client address and twenty in all (a LAN
client can make NPM forward an address of its choosing)
([estate ADR-038](https://github.com/khelias/khe-architecture/blob/main/decisions/038-a-childs-device-is-paired-once-by-a-parent.md)).
