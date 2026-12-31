# agent-vm: the workspace agent's home

A Debian 13 VM that runs the operator's own Claude Code agent, always on, so
the work does not depend on a laptop. `claude remote-control --spawn same-dir`
runs in `~/khe` (a clone of the khe-workspace root) under a systemd user unit
as `khe`. Sessions are reached from the Claude phone app, claude.ai and the
laptop's desktop app (as an SSH host). Projects' local threads run there too:
the claude.ai project "KHE" has been on the account since 2026-11-16. The agent has the same rights as on the laptop
([estate ADR-023](https://github.com/khelias/khe-architecture/blob/main/decisions/023-agent-pushes-where-its-session-allows.md)):
push, PR, auto-merge, `docker-vm-agent` on docker-vm (a user of its own,
without sudo or the docker group, whose key runs only a fixed list of
commands), and Home Assistant control behind a tap per write: the
attended tier of [estate ADR-027](https://github.com/khelias/khe-architecture/blob/main/decisions/027-attended-and-unattended-agent-tiers.md). Two jobs start here without the
operator, [the factory](#the-factory) and [the morning note](#the-morning-note); the others run on GitHub-hosted Actions (ADR-027). Why a VM and how it is used: [service-choices.md](../docs/service-choices.md#workspace-agent---agent-vm);
what it can reach: [SECURITY.md](../SECURITY.md#the-workspace-agent-agent-vm),
and in plain words: [agent-vm-in-plain-words.md](../docs/agent-vm-in-plain-words.md).
Its VM ID and address are in the private khe-meta `house/` network document.

2 vCPU, 8 GB with ballooning off, 40 GB, no passthrough. docker-vm's 16 GB is
pinned on the host by VFIO, so the host needs 8 GB free before the VM is
created. With a balloon minimum of 4 GB, Proxmox shrank the VM to it above 80%
host use and the VM locked up under `npm ci`.

## Build order

1. **Proxmox UI shell, operator** (root on the host stays with the operator).
   Check the host has 8 GB free. Then, with the values in place:

   ```bash
   VM_ID=<id> VM_NAME=agent-vm VM_IP=<address>/24 VM_SSH_PUBKEY='<public key>' \
     VM_CORES=2 VM_MEMORY=8192 VM_DISK_SIZE=40G ./scripts/create-vm.sh
   ```

   The script prints the key's fingerprint: compare it with the key's owner.
   Add a weekly `vzdump` job for the VM to a storage that is not exported to
   docker-vm, and not copied offsite.
2. **Inside the VM, as `khe`.** Copy `scripts/` and `infrastructure/agent-vm/`
   there together, then `GIT_USER_NAME=... GIT_USER_EMAIL=... ./scripts/setup-agent-vm.sh`
   (the identity is the GitHub noreply one, passed at run time, never
   committed). It stops at `tailscale up` for its login link; afterwards the
   operator disables the node's key expiry. Tailscale runs with
   `--netfilter-mode=nodivert` so ufw decides what the tailnet reaches
   ([tailscale.md](tailscale.md)). This first run also installs `uv` and the
   Python it pins, and builds the data and picture tools in
   `~/.local/share/khe/py-tools` from [`py-tools.txt`](agent-vm/py-tools.txt),
   and Blender as the `blender` command (Day to day).
   `python3` stays Debian's: `uv` puts nothing on `PATH`.
3. **Sign in.** `gh auth login -s workflow` ([why](../SECURITY.md#the-workspace-agent-agent-vm)) and `claude auth login` (the operator opens
   the links; 2FA on the claude.ai account). Rerun `setup-agent-vm.sh`: it now
   clones the workspace and every repo, runs `npm ci`, installs Playwright
   browsers, builds the `.venv` of ha-estfeed and khe-albums (on step 2's
   pinned Python, since both need a newer one than Debian's), of
   khe-bunny-tales (its spellcheck, then the stories app in `.app/` through
   `scripts/build_app.sh`) and of khe-home-assistant (ruff and `websockets`,
   for `ha-ws.py` and `ha-dashboard.py`), copies the K2 printer server from
   khe-meta into `/usr/local/lib/khe/k2/` (below), unpacks the pinned
   OrcaSlicer and OpenSCAD AppImages into `/usr/local/lib/` behind the
   `orca-slicer` and `openscad` commands, and writes the MCP servers into
   `/etc/claude-code/managed-mcp.json`
   ([MCP servers](#day-to-day) below).
4. **Authorise** the VM's docker-vm key line (printed by the script, with
   its `restrict,from,command` prefix) for user `agent` on docker-vm: add it
   to the keys file and rerun `sudo scripts/setup-agent-user.sh <keys file>`
   there ([SECURITY.md](../SECURITY.md#the-workspace-agent-agent-vm)), so the
   key works from nowhere else and runs only the dispatcher; put a Grafana Viewer service-account
   token in `~/.config/khe/grafana-token` (mode 600), and copy the laptop's
   `~/.config/khe/{ha-token,ha-house.json,ha-people.json}` there too (mode
   600; fetching them is the operator's), and write the K2's address as
   `{"address": "<address>"}` to `~/.config/khe/k2-printer.json` (mode 600). The first
   `docker-vm-agent` call trusts the host key it sees (`accept-new`): compare its
   fingerprint with the one docker-vm shows for itself before relying on it.
5. **Memory.** The agent's memory folder is keyed by the workspace path, so
   the laptop's `~/.claude-isiklik/projects/<path>/memory/` is copied into
   `~/.claude/projects/-home-khe-khe/memory/`. From then on the laptop's
   session-start hook keeps the two the same (`scripts/memory-sync.py` in
   khe-workspace): the newer of two edited copies wins, and the laptop keeps
   backups in `~/.local/state/khe/memory-backups/`.
6. **First run of remote control**, once in a terminal: `cd ~/khe && claude
   remote-control --spawn same-dir`, answering the trust and "Enable Remote
   Control?" prompts. If it runs without a terminal, `systemctl --user enable
   --now remote-control` (it does, 2026-11-14). The unit discards stdout,
   where server mode redraws its status screen every second; a lapsed login
   shows up in the auth check, and the status screen in a terminal run. If it will not, install `remote-control-tmux.service`
   under the name `remote-control.service` instead and enable that. Turn
   push notifications on in `/config`.
7. **Heartbeat.** An Uptime Kuma push monitor with a 2-day interval; its URL
   goes into `/etc/khe/agent-vm.heartbeat` as `HEARTBEAT_URL_AGENT_VM=...`.

## The factory

From 23:40 to 5 in the morning `khe-factory.timer` starts sessions with nobody in them, one
after another. Each takes one card marked `agent saab ise`, builds it, has it reviewed,
publishes it and closes the card
([estate ADR-059](https://github.com/khelias/khe-architecture/blob/main/decisions/059-the-factory-finishes-ready-cards-on-agent-vm.md)).
What it may take and how it ends is its prompt, [`factory.md`](agent-vm/factory.md); what
holds it is the unit, [`khe-factory.service`](agent-vm/khe-factory.service), explained in
[SECURITY.md](../SECURITY.md#automated-writers). It runs as a user of its own, `factory`, in
its own clones under `/home/factory/khe`, which
[`agent-vm-factory-start.sh`](../scripts/agent-vm-factory-start.sh) brings to `origin/main`
before each session; the repos it works in are listed there. The setup script installs all of
it, the timer switched off the first time and later left as it is, and a change here takes effect when the script is rerun, its copy
of Claude Code included.

- **Its two keys,** both its own, for a year, and both revoked to end it for good.
  GitHub: Settings, Developer settings, Fine-grained tokens, "Only select repositories" with
  the `REPOS` of `agent-vm-factory-start.sh` and never khe-workspace, whose rules hold it, nor
  khe-homelab: Contents, Issues and Pull requests read and write, Actions and Commit statuses
  read, nothing else. Claude: `claude setup-token`. Then on the VM, pasting each at its prompt:
  `read -rsp 'GitHub: ' G && read -rsp ' Claude: ' C && printf 'GH_TOKEN=%s\nCLAUDE_CODE_OAUTH_TOKEN=%s\n' "$G" "$C" | sudo tee /etc/khe/factory.env >/dev/null; unset G C`.
- **On and off.** `sudo systemctl enable --now khe-factory.timer`, `disable --now` to end it.
  From the phone, any session here: "peata tehas" makes `~/khe/.factory/off`, which skips the
  coming sessions and stops a running one before its next push; "käivita tehas" removes it.
- **One run by hand:** `sudo systemctl start --no-block khe-factory`; `journalctl -u khe-factory` follows it.
- **Its test browsers** are downloaded before the session starts, by `agent-vm-factory-start.sh`,
  Chromium and WebKit at each Playwright version the repos lock, so a version bump needs nothing
  here. The session's sandbox does not reach Chromium's download host and blocks Unix sockets,
  which Debian's `chromium` and a browser with a window need; Playwright's headless ones do not.
  If a new version asks for a system library, raise `PLAYWRIGHT_DEPS_VERSION` in the setup.
- **What a night did** is on the factory's card (`FACTORY_CARD` in the unit), with every
  night in `/home/factory/khe/.claude/state/factory.log`. A session stops at 10 dollars at API prices or 3 hours,
  and a card it left running goes back to the queue. The night ends when no card fits, after
  two dead sessions in a row, 8 sessions or 20 dollars (`more` in `agent-vm-factory-start.sh`,
  counted in `factory-night` beside the log; a run by hand counts too, delete the file to
  start afresh). Those limits end an honest night; what holds a misled one is the timer's
  hours, the unit and the switch.

## The morning note

At 8:30 `morning-note.timer`, a user unit, opens a session named "Hommik <date>" in the Claude
phone app: what the factory finished, what waits for a look, what is new for the operator. The
list is made by khe-workspace's `scripts/morning-note.py` from the cards, with no model; the
session's is told to push one line to the phone, show the list and wait for an answer
([estate ADR-027](https://github.com/khelias/khe-architecture/blob/main/decisions/027-attended-and-unattended-agent-tiers.md) point 1).
It runs in tmux (`tmux -L morning attach`) for two mornings, so work given to it ends within a
day, with an ordinary session's rights and limits here but for its mode: manual, not auto, until
the operator changes it in the app. No note by nine: `journalctl --user -u morning-note`.
Off: `systemctl --user disable --now morning-note.timer`; a rerun of the setup switches it on again.

## Day to day

- **Login renewal.** `auth-check.timer` runs daily and pushes the heartbeat
  only when Claude is logged in, Tailscale is up and `docker-vm` resolves, and
  `remote-control.service` is active. A missed beat is the alert. Renew with
  `claude auth login` in an ssh session; check `tailscale status` and the
  key expiry if Tailscale is the failure.
- **Upgrading Claude Code.** It is pinned (`CLAUDE_VERSION` in
  `setup-agent-vm.sh`) with the autoupdater off. Stay at v2.1.280 or newer:
  local Projects threads need it. Rerun the script with the new version, then
  `systemctl --user restart remote-control`: a running server loses its
  program file when the binary is replaced. The installer checks the binary
  against the checksum in the release's manifest; the installer script itself
  is fetched unpinned. Node, gitleaks, mcp-grafana and `uv` are pinned with
  checksums in the script, and the Python `uv` installs by its version; the
  tools venv's five packages, not their dependencies, in
  [`py-tools.txt`](agent-vm/py-tools.txt);
  OrcaSlicer and OpenSCAD with the repo that uses
  each: OrcaSlicer in khe-meta's
  `house/k2-printer/orcaslicer.json`, read from the installed copy, and
  OpenSCAD in khe-workshop's `ci.yml` on `origin/main`. A missing or
  malformed pin warns and skips that tool.
- **When the VM is down,** work from the laptop's personal Claude instance;
  the workspace and its gate are the same.
- **In a session here,** unlike the laptop: the config dir is `~/.claude`,
  bash is 5 with gawk, and there is no browser pane or Claude in Chrome, so
  Playwright stands in (Sandbox, below). Data and picture work uses
  `~/.local/share/khe/py-tools/bin/python` (pandas, numpy, Pillow,
  matplotlib, trimesh). `blender -b --python <script> -- <args>` runs a repo's
  Blender script (`BLENDER=blender art/render.sh ...` in khe-study), on the processor: a
  Lallipall raft took 67 s on 2 cores (2026-12-28) and looks as the Mac's, so
  stills fit here and films do not. It is the `bpy` package behind a small
  runner ([`blender.py`](agent-vm/blender.py)), so no window and no `.blend`
  file as an argument. `ffmpeg` is Debian's. ha-estfeed and khe-albums need a newer Python than
  Debian's and no `python3.14` is on `PATH`: a worktree's venv is built with
  `"$(uv --no-cache python find 3.14)" -m venv .venv`, since the sandbox
  cannot write uv's cache, then installed as the repo says (ha-estfeed with
  `--config-settings editable_mode=compat`).
- **Packages and test browsers.** A session start names each repo whose Node
  packages are older than its lock file; `scripts/workspace.sh deps [repo]...`
  installs them and the browsers its tests use, inside the sandbox, except a new Chromium:
  its download host is not allowed there, so a rerun of the setup brings it. npm's cache
  is `~/.cache/khe-npm` there, set by the template, so that root's `npx` in the
  setup never reads what a session wrote.
- **Artifacts.** The template sets `CLAUDE_CODE_ARTIFACT=1`: a session
  that `claude remote-control` spawns for the phone app otherwise has no
  Artifact tool, so no Claude Design canvas or artifact page
  ([anthropics/claude-code#93796](https://github.com/anthropics/claude-code/issues/93796),
  open 2026-12-16). Drop it once such a session has the Artifact tool without it.
- **Permissions.** `claude-settings.json` is the VM's floor and replaces the
  permission rules and the sandbox block on every run of the setup script:
  sessions start in auto mode, `/usr/local/bin/docker-vm-agent` runs without asking, `ssh`,
  `scp`, `sftp`, `ha-ws.py` and `ha-dashboard.py` ask on the phone, a push written as `git push ...` (after
  a `cd` into the repo, not `git -C`) does not, bypass mode is off
  ([SECURITY.md](../SECURITY.md#the-workspace-agent-agent-vm)), and the
  claude.ai connectors load as on the laptop, Claude Docs among them. The
  setup merges the template over the VM's settings, so the template sets
  `disableClaudeAiConnectors` to `false` rather than leaving it out. An "always
  allow" given in a session lasts until the next run.
- **Sandbox.** Bash runs in Claude Code's sandbox in strict mode
  (bubblewrap and socat from the setup script): no unsandboxed retry,
  outbound only to the template's `allowedDomains` (GitHub, npm, PyPI,
  Anthropic, Debian, Playwright's downloads, and the two Hinnavaatlus hosts for khe-deals'
  collector), and `~/.ssh`, `~/.config/khe` (the HA and Grafana tokens) and
  Claude's credentials unreadable to sandboxed commands and the Read tool.
  The gh token stays readable, because `gh` and git need it. Commands outside it
  match `excludedCommands` only when written alone, with no `cd`, pipe or
  redirect in the same call (so `print-put` and `print-get` take `file=<path>`
  instead): `/usr/local/bin/docker-vm-agent <verb>`, by
  that path because `~/.local/bin`, which a session can write, is first in
  PATH, and the HA scripts as
  `/home/khe/khe/repos/khe-home-assistant/.venv/bin/python scripts/ha-ws.py '<json>'`
  (or `scripts/ha-dashboard.py ...`) after a separate `cd` into the
  checkout or worktree. A sandboxed command's `localhost` is its own, so a
  screenshot starts the server and the browser in one call, from a repo
  that has Playwright:
  `python3 -m http.server 8765 --directory dist & pid=$!; sleep 2; npx playwright screenshot --viewport-size=375,812 http://localhost:8765/ "$TMPDIR/shot.png"; kill $pid`.
  The camera uses Debian's root-owned `chromium`, since the printer server
  that drives it runs outside the sandbox. If the camera saves no frames,
  the likely cause is ufw's default deny of incoming traffic: allow UDP from
  the printer's address.
  `orca-slicer`, `openscad` and khe-meta's `k2_slice.py` run inside the
  sandbox without a prompt; `k2_slice.py` fails a slice whose fan lines
  differ from the recipe that has printed well.
  A legitimate command the sandbox blocks gets its host or exclusion added
  to the template, not a session override.
  Model files from MakerWorld, Printables and Thingiverse are downloaded on
  the laptop, so their hosts are not listed. On 2026-12-16 Printables refused
  a download link without its browser check
  (`turnstile_verification_failed`) and Thingiverse's `/zip` answered with a
  Cloudflare challenge; MakerWorld sits behind Cloudflare too.
- **MCP servers.** Every MCP server runs outside the sandbox with khe's
  access, so the VM has only those in `/etc/claude-code/managed-mcp.json`
  (root, 644), which the setup script writes; its exclusive control stops
  user-scope servers loading and makes `claude mcp add` fail
  ([estate ADR-027](https://github.com/khelias/khe-architecture/blob/main/decisions/027-attended-and-unattended-agent-tiers.md) point 3).
  Each runs a root-owned copy: `grafana` from `/usr/local/lib/khe/mcp-grafana.sh`,
  copied from the setup's own checkout, and `k2` as
  `/usr/bin/python3 -I /usr/local/lib/khe/k2/k2_mcp.py`, listed only once that
  file is installed. The K2 files come from khe-meta's `origin/main`, never
  the working tree; the setup shows their diff against the installed copies
  and installs them only on the operator's yes. `k2` has seven tools: `status`,
  `files`, `light`, `camera` (1 to 3 frames, shown inline), `upload` and
  `history` (the printer's job history, saved to
  `~/.cache/k2-history/history.json` for khe-workshop-data's
  `sync_prints.py --from`) are allowed in the template and run without a tap; `print` carries the
  forced-confirmation flag in the server's code, so it asks on every call
  whatever the rules say. The guards are `k2.py`'s: `upload` and `print`
  take only an absolute path to a plain file under `~/khe` or the session's
  temp folder, opened without following a link, and refuse a file with a
  command that changes the printer; `light` and `print` refuse unless the
  printer is idle; `print` also refuses unless Klipper is ready, refuses a
  file whose side fan goes above the value the printer once capped it at,
  and fails unless the printer reports the print as started. A print starts
  only on the operator's go for that file in their latest message. Frames
  go to a new folder under `~/.cache/k2-camera/`,
  which sandboxed commands cannot write. A new device gets a server of its
  own the same way, not a script let out of the sandbox.
  Why it is built this way:
  - Only `print` asks, since a read, a light switch, a camera frame or an
    upload decides nothing; a tap on each of them carried no decision.
  - The server writes no printer configuration, restarts no Klipper and
    changes no firmware: a remote restart once shut the printer down with
    a motor fault.
  - No third-party printer server: its tools start prints with no forced
    prompt and write the printer's configuration, and its code would run
    with home-network reach. No MCP library either: the protocol is
    newline-delimited JSON-RPC, and the server needs only Python's
    standard library.
  - Not two scripts with narrower ask rules: the prompt would rest on
    settings and shell patterns a session's own changes could reach. Not a
    user-scope server: a session can rewrite that configuration and the
    code it points at.
  If the managed file fails to load under Remote Control, the agent loses
  both `grafana` and `k2` until it is fixed or removed. The laptop keeps the
  printer's command-line tool with the same commands and output.
  Undo: `sudo rm /etc/claude-code/managed-mcp.json`, revert the setup and
  template commits and rerun the setup; it then registers nothing, so add
  grafana back by hand with `claude mcp add grafana --scope user --
  /usr/local/lib/khe/mcp-grafana.sh`.
- **Session start.** The workspace's `SessionStart` hook
  (`.claude/hooks/session-start.sh` in khe-workspace) fast-forwards the repos
  that are on a clean `main`. Hooks run outside the Bash sandbox, so the hook
  and the scripts it runs do too, its git calls with repo hooks and fsmonitor
  turned off. It never fast-forwards the workspace root, so a push cannot
  change the hook that runs it; a `behind` line asks the operator to pull
  the root. That fits
  [estate ADR-027](https://github.com/khelias/khe-architecture/blob/main/decisions/027-attended-and-unattended-agent-tiers.md):
  its point 3 governs the session's Bash, no boundary inside the VM holds
  against a misused session, and the commit gate already runs each repo's
  `check:` outside the sandbox. The accepted risk is in
  [SECURITY.md](../SECURITY.md#the-workspace-agent-agent-vm).
- **Cloud sessions.** A cloud session or Projects thread skips the commit
  gate, so the Claude GitHub App stays uninstalled; Projects threads are
  sent with Work locally, to `~/khe` here.
