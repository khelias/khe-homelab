#!/usr/bin/env bash
# Sets up agent-vm, the VM that runs the operator's Claude Code agent
# (infrastructure/agent-vm.md). Run INSIDE the VM as the user khe (not root),
# with sudo available, on Debian 13. Safe to rerun: every step checks first.
#
# The script and infrastructure/agent-vm/ are copied to the VM together,
# keeping their relative layout, because the VM has no khe-homelab clone
# before the workspace is cloned.
#
# Two parts. The system part needs no sign-in. The workspace part needs
# `gh auth login -s workflow`, so a run before it stops with a note and a rerun after it
# finishes the job.
#
#   GIT_USER_NAME / GIT_USER_EMAIL   the commit identity (the GitHub noreply
#                                    address); needed on the first run only
#   CLAUDE_VERSION                   Claude Code to pin (default below)
#   LAN_CIDR                         where ssh may come from besides the tailnet
set -euo pipefail

CLAUDE_VERSION="${CLAUDE_VERSION:-2.1.345}"
NODE_VERSION=26.15.0
NODE_SHA256=8cca2e7a67e8e7d21ba7929638b18c5ad1c77a3229c1105b687dd1522b7c3fc6
GITLEAKS_VERSION=8.30.1
GITLEAKS_SHA256=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb
MCP_GRAFANA_VERSION=2.0.0
MCP_GRAFANA_SHA256=0a0dde2c882c24fedcce79a07d97b232f71730c744b84a09b6b0735c2ca3d024
UV_VERSION=0.13.16
UV_SHA256=26978cb79bfc8ce241cbe9d991003bd83a261c4e585d54c8a02901ee4783f806
# For the repos whose requires-python is newer than Debian's; uv verifies the
# download itself, and a new patch may need a newer UV_VERSION.
PYTHON_VERSION=3.14.11
# Matches the repos' @playwright/test range; only its install-deps is used here.
PLAYWRIGHT_DEPS_VERSION=1.66.1
# The Mac's and the desktop's minor version, so a picture comes out the same.
BLENDER_VERSION=5.3.1
# For khe-home-assistant's ha-ws.py and ha-dashboard.py; ruff comes from its ci.yml.
WEBSOCKETS_VERSION=17.4
LAN_CIDR="${LAN_CIDR:-192.168.0.0/24}"

HERE="$(cd "$(dirname "$0")" && pwd)"
INFRA="$HERE/../infrastructure/agent-vm"
WORKSPACE="$HOME/khe"
UNIT_DIR="$HOME/.config/systemd/user"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
step() { echo; echo "== $*"; }

[ "$(id -u)" -ne 0 ] || fail "run as khe, not root; the script uses sudo where it must"
[ "$(whoami)" = khe ] || fail "run as the user khe"
[ -d "$INFRA" ] || fail "$INFRA is missing; copy scripts/ and infrastructure/agent-vm/ together"
# Not `sudo -v`: with the sudo group's password rule also matching, -v asks
# for a password even though cloud-init gave khe NOPASSWD.
sudo -n true || fail "khe needs passwordless sudo (cloud-init sets it)"

# Downloads $1 to $3 and fails unless its sha256 is $2.
fetch_verified() {
  curl -fsSL --retry 3 -o "$3" "$1"
  echo "$2  $3" | sha256sum -c - >/dev/null || fail "checksum mismatch for $1"
}

# Fetches the AppImage at $2 (sha256 $3), unpacks it into /usr/local/lib/$1
# and puts /usr/local/bin/$4 in front of its AppRun, so no FUSE is needed. A
# rerun with the same $1 skips the fetch and the unpack. Each step returns on
# failure, since install_pinned calls it as a condition, where set -e is off.
install_appimage() {
  local dir="/usr/local/lib/$1"
  if [ ! -x "$dir/AppRun" ]; then
    fetch_verified "$2" "$3" "$TMP/$1.AppImage" || return 1
    chmod +x "$TMP/$1.AppImage" || return 1
    rm -rf "$TMP/squashfs-root"
    # --appimage-extract writes squashfs-root into the current folder.
    (cd "$TMP" && "./$1.AppImage" --appimage-extract >/dev/null) || return 1
    # The image's own modes can leave folders 700, and khe runs the tools.
    if ! { sudo rm -rf "$dir" && sudo mv "$TMP/squashfs-root" "$dir" &&
      sudo chown -R root:root "$dir" && sudo chmod -R a+rX "$dir"; }; then
      sudo rm -rf "$dir"
      return 1
    fi
  fi
  printf '#!/bin/sh\nexec %s/AppRun "$@"\n' "$dir" | sudo tee "/usr/local/bin/$4" >/dev/null &&
    sudo chmod 755 "/usr/local/bin/$4"
}

# Installs the AppImage tool $1 at version $2 (sha256 $3) from the URL $4
# names with @V@ for the version, and checks it starts with the flag $5. A missing or malformed pin, or a failed
# fetch, warns and skips the tool: the pins live in the repos that use them
# (infrastructure/agent-vm.md) and a session can push to those.
install_pinned() {
  if ! [[ "$2" =~ ^[0-9][0-9A-Za-z.]*$ && "$3" =~ ^[0-9a-f]{64}$ ]]; then
    echo "WARN: no valid pin for $1; it was not installed"
  elif (install_appimage "$1-$2" "${4//@V@/$2}" "$3" "$1"); then
    # By its full path: ~/.local/bin, which a session can write, is first in PATH by now.
    "/usr/local/bin/$1" "$5" >/dev/null || echo "WARN: $1 does not start here"
  else
    echo "WARN: $1 $2 was not installed"
  fi
}

# --- System -----------------------------------------------------------------

step "Packages"
sudo apt-get update
sudo apt-get install -y git jq gawk curl ca-certificates gnupg xz-utils unzip \
  python3 python3-venv python3-pip python3-dev build-essential libffi-dev libssl-dev \
  gh tmux ufw unattended-upgrades bubblewrap socat \
  libopengl0 libgl1 libegl1 libwebkit2gtk-4.1-0 chromium ffmpeg

step "Node $NODE_VERSION"
if [ "$(node --version 2>/dev/null || true)" != "v$NODE_VERSION" ]; then
  fetch_verified "https://nodejs.org/dist/v$NODE_VERSION/node-v$NODE_VERSION-linux-x64.tar.xz" \
    "$NODE_SHA256" "$TMP/node.tar.xz"
  # Clear the old npm tree so removed files do not linger across major bumps.
  sudo rm -rf /usr/local/lib/node_modules/npm
  sudo tar -xJf "$TMP/node.tar.xz" -C /usr/local --strip-components=1 --no-same-owner \
    --exclude='*/CHANGELOG.md' --exclude='*/LICENSE' --exclude='*/README.md'
fi
node --version

step "gitleaks $GITLEAKS_VERSION"
if [ "$(gitleaks version 2>/dev/null || true)" != "$GITLEAKS_VERSION" ]; then
  fetch_verified "https://github.com/gitleaks/gitleaks/releases/download/v$GITLEAKS_VERSION/gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz" \
    "$GITLEAKS_SHA256" "$TMP/gitleaks.tar.gz"
  tar -xzf "$TMP/gitleaks.tar.gz" -C "$TMP" gitleaks
  sudo install -m 755 "$TMP/gitleaks" /usr/local/bin/gitleaks
fi
gitleaks version

step "mcp-grafana v$MCP_GRAFANA_VERSION"
if ! mcp-grafana --version 2>/dev/null | grep -q "$MCP_GRAFANA_VERSION"; then
  fetch_verified "https://github.com/grafana/mcp-grafana/releases/download/v$MCP_GRAFANA_VERSION/mcp-grafana_Linux_x86_64.tar.gz" \
    "$MCP_GRAFANA_SHA256" "$TMP/mcp-grafana.tar.gz"
  tar -xzf "$TMP/mcp-grafana.tar.gz" -C "$TMP" mcp-grafana
  sudo install -m 755 "$TMP/mcp-grafana" /usr/local/bin/mcp-grafana
fi

step "uv $UV_VERSION"
if [ "$(/usr/local/bin/uv --version 2>/dev/null | awk '{print $2}')" != "$UV_VERSION" ]; then
  fetch_verified "https://github.com/astral-sh/uv/releases/download/$UV_VERSION/uv-x86_64-unknown-linux-gnu.tar.gz" \
    "$UV_SHA256" "$TMP/uv.tar.gz"
  tar -xzf "$TMP/uv.tar.gz" -C "$TMP" --strip-components=1 uv-x86_64-unknown-linux-gnu/uv
  sudo install -m 755 "$TMP/uv" /usr/local/bin/uv
fi
/usr/local/bin/uv --version

# --no-bin: nothing of uv's goes into ~/.local/bin, which is first in PATH.
# --no-config: a session can write the folder the setup is run from, and a
# uv.toml there could point the download somewhere else.
step "Python $PYTHON_VERSION"
/usr/local/bin/uv --no-config python install --no-bin "$PYTHON_VERSION"
py="$(/usr/local/bin/uv --no-config python find --system --managed-python --no-project "$PYTHON_VERSION")"
"$py" -V

# Data and picture work, outside every repo (infrastructure/agent-vm.md, "Day to day").
step "Python tools venv"
tools="$HOME/.local/share/khe/py-tools"
[ -x "$tools/bin/pip" ] || /usr/bin/python3 -m venv "$tools"
"$tools/bin/pip" install --quiet -r "$INFRA/py-tools.txt" ||
  echo "WARN: the data and picture tools were not installed"

# bpy is the Blender Foundation's own package and needs Debian's Python, 3.13.
step "Blender $BLENDER_VERSION, on the processor"
blender="$HOME/.local/share/khe/blender"
[ -x "$blender/bin/pip" ] || /usr/bin/python3 -m venv "$blender"
if "$blender/bin/pip" install --quiet "bpy==$BLENDER_VERSION"; then
  sudo install -D -m 644 "$INFRA/blender.py" /usr/local/lib/khe/blender.py
  printf '#!/bin/sh\nexec %s/bin/python /usr/local/lib/khe/blender.py "$@"\n' "$blender" |
    sudo tee /usr/local/bin/blender >/dev/null
  sudo chmod 755 /usr/local/bin/blender
  /usr/local/bin/blender --version || echo "WARN: Blender does not start here"
else
  echo "WARN: Blender was not installed"
fi

step "Playwright system libraries"
# From /: npx runs a node_modules and reads an .npmrc of its folder, and a session can write this one.
(cd / && sudo env "PATH=/usr/local/bin:/usr/bin:/bin" npx --yes "playwright@$PLAYWRIGHT_DEPS_VERSION" install-deps chromium webkit)

step "sshd: keys only"
sudo tee /etc/ssh/sshd_config.d/10-agent-vm.conf >/dev/null <<'EOF'
# Managed by scripts/setup-agent-vm.sh
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
# Nobody else: a login over loopback would take the factory out of its unit's limits.
AllowUsers khe
EOF
sudo sshd -t
sudo systemctl reload ssh

step "Firewall: ssh from the LAN and the tailnet only"
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow from "$LAN_CIDR" to any port 22 proto tcp
sudo ufw allow in on tailscale0 to any port 22 proto tcp
sudo ufw --force enable

step "Security updates install themselves, no automatic reboot"
sudo tee /etc/apt/apt.conf.d/20auto-upgrades >/dev/null <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
echo 'Unattended-Upgrade::Automatic-Reboot "false";' | sudo tee /etc/apt/apt.conf.d/51auto-reboot >/dev/null
# Not `| grep -q`: under pipefail, grep closing the pipe early can fail the
# pipeline with SIGPIPE although the line is there.
apt-config dump | grep '^Unattended-Upgrade::Origins-Pattern:: ".*-security' >/dev/null ||
  fail "unattended-upgrades allows no security origin"

step "Tailscale (plain node, no routes; MagicDNS resolves docker-vm)"
if ! command -v tailscale >/dev/null; then
  curl -fsSL https://pkgs.tailscale.com/stable/debian/trixie.noarmor.gpg \
    | sudo tee /usr/share/keyrings/tailscale-archive-keyring.gpg >/dev/null
  curl -fsSL https://pkgs.tailscale.com/stable/debian/trixie.tailscale-keyring.list \
    | sudo tee /etc/apt/sources.list.d/tailscale.list >/dev/null
  sudo apt-get update
  sudo apt-get install -y tailscale
fi
if ! tailscale status >/dev/null 2>&1; then
  echo "Open the login link below. The operator then disables this node's key expiry in the admin console."
  sudo tailscale up --netfilter-mode=nodivert --timeout=10m || fail "tailscale is not logged in; rerun this script"
fi
# nodivert: tailscaled's own chain would accept every tailnet packet before
# ufw, so a port a session opens would be open to the whole tailnet. Its
# WireGuard port then needs its own ufw rule for direct, unrelayed paths.
sudo tailscale set --netfilter-mode=nodivert
sudo ufw allow 41641/udp comment 'tailscale direct' >/dev/null
tailscale status | sed -n '1,3p'

step "Linger, so the user units run without a login"
sudo loginctl enable-linger khe

# --- Claude Code --------------------------------------------------------------

step "Claude Code $CLAUDE_VERSION"
export PATH="$HOME/.local/bin:$PATH"
if [ "$(claude --version 2>/dev/null | awk '{print $1}')" != "$CLAUDE_VERSION" ]; then
  curl -fsSL -o "$TMP/claude-install.sh" https://claude.ai/install.sh
  bash "$TMP/claude-install.sh" "$CLAUDE_VERSION"
fi
claude --version

# The template owns the permission rules and the sandbox: a rule dropped from
# it is dropped here too, and an "always allow" given in a session does not
# survive a rerun.
step "Claude settings from the template"
# The sandbox drops an allowWrite path that does not exist.
mkdir -p "$HOME/.claude" "$HOME/.cache/ms-playwright" "$HOME/.cache/khe-npm"
[ -f "$HOME/.claude/settings.json" ] && cp "$HOME/.claude/settings.json" "$TMP/current.json" || echo '{}' > "$TMP/current.json"
jq -s '.[1] as $t | (.[0] * $t) | .permissions = $t.permissions | .sandbox = $t.sandbox' \
  "$TMP/current.json" "$INFRA/claude-settings.json" > "$TMP/settings.json"
install -m 600 "$TMP/settings.json" "$HOME/.claude/settings.json"

step "Git identity"
install -d "$HOME/.config/git"
git_name="${GIT_USER_NAME:-$(git config --global user.name || true)}"
git_email="${GIT_USER_EMAIL:-$(git config --file "$HOME/.config/git/khe.gitconfig" user.email || true)}"
[ -n "$git_name" ] && [ -n "$git_email" ] ||
  fail "set GIT_USER_NAME and GIT_USER_EMAIL (the GitHub noreply address) on the first run"
git config --global user.name "$git_name"
# shellcheck disable=SC2088 # git expands the tilde in include paths itself
git config --global "includeIf.gitdir:~/khe/.path" "~/.config/git/khe.gitconfig"
git config --file "$HOME/.config/git/khe.gitconfig" user.email "$git_email"

step "docker-vm-agent and its key"
install -d -m 700 "$HOME/.ssh"
DOCKER_KEY="$HOME/.ssh/id_ed25519_docker_vm"
# No passphrase: the key is used under systemd, which has no ssh-agent.
[ -f "$DOCKER_KEY" ] || ssh-keygen -q -t ed25519 -N '' -C "agent-vm to docker-vm" -f "$DOCKER_KEY"
# Root-owned, so a session cannot change a command that runs without a tap.
sudo install -o root -g root -m 755 "$HERE/docker-vm-agent.sh" /usr/local/bin/docker-vm-agent
# The agent reaches docker-vm only as agent: drop the Host block with User khe
# that an earlier run wrote.
if grep -q '^Host docker-vm$' "$HOME/.ssh/config" 2>/dev/null; then
  awk '/^Host docker-vm$/ { skip = 1; next } /^Host / { skip = 0 } !skip' "$HOME/.ssh/config" > "$TMP/ssh-config"
  install -m 600 "$TMP/ssh-config" "$HOME/.ssh/config"
fi
lan="$(ip -4 -o route get 1.1.1.1 | awk '{ for (i = 1; i < NF; i++) if ($i == "src") { print $(i + 1); exit } }')"
[ -n "$lan" ] || fail "no LAN address for the docker-vm-agent key line"
tailnet="$(tailscale ip -4 2>/dev/null || true)"
echo "The operator adds this line to agent's keys on docker-vm (scripts/setup-agent-user.sh):"
echo "restrict,from=\"$lan${tailnet:+,$tailnet}\",command=\"/usr/local/lib/khe/agent-ops\" $(cat "$DOCKER_KEY.pub")"
ssh-keygen -l -f "$DOCKER_KEY.pub"

step "Units, the auth check and its heartbeat file"
# A rerun refreshes these copies of lib.sh and the check.
sudo install -d -m 755 /usr/local/lib/khe
sudo install -m 644 "$HERE/lib.sh" /usr/local/lib/khe/lib.sh
sudo install -m 755 "$HERE/agent-vm-auth-check.sh" /usr/local/sbin/khe-agent-auth-check
sudo install -d -m 755 /etc/khe
# The URL is the monitor's push token: readable by khe only, filled in by hand.
[ -f /etc/khe/agent-vm.heartbeat ] ||
  echo '# HEARTBEAT_URL_AGENT_VM=<Uptime Kuma push URL>' | sudo tee /etc/khe/agent-vm.heartbeat >/dev/null
sudo chown root:khe /etc/khe/agent-vm.heartbeat
sudo chmod 640 /etc/khe/agent-vm.heartbeat
install -d "$UNIT_DIR"
# remote-control.service is installed but not enabled: the first run needs the
# operator's go-ahead at its prompts (infrastructure/agent-vm.md). An existing
# one is kept, because the tmux form may have been installed in its place.
[ -f "$UNIT_DIR/remote-control.service" ] || install -m 644 "$INFRA/remote-control.service" "$UNIT_DIR/"
install -m 644 "$INFRA/auth-check.service" "$INFRA/auth-check.timer" \
  "$INFRA/morning-note.service" "$INFRA/morning-note.timer" "$UNIT_DIR/"
XDG_RUNTIME_DIR="/run/user/$(id -u)"
export XDG_RUNTIME_DIR
systemctl --user daemon-reload
systemctl --user enable --now auth-check.timer morning-note.timer

step "The factory (installed, not switched on)"
# A user of its own, so that nothing of khe's is in its reach: no sudo, no login shell, no ssh.
# It owns its clones; the workspace root, the unit and its programs are root's. The home is
# root's and sticky too: it makes its own files there, but cannot put others in root's place.
id factory >/dev/null 2>&1 || sudo useradd --create-home --shell /usr/sbin/nologin factory
FACTORY=/home/factory/khe
sudo chown root:factory /home/factory
sudo chmod 1770 /home/factory
sudo test -d "$FACTORY/.git" || sudo git clone -q https://github.com/khelias/khe-workspace.git "$FACTORY"
sudo install -d -o factory -g factory "$FACTORY/.claude/state"
# Sticky for the same reason: its clones go beside root's repos.yaml, which holds each repo's check.
sudo chown root:factory "$FACTORY/repos"
sudo chmod 1775 "$FACTORY/repos"
sudo tee /home/factory/.gitconfig >/dev/null <<EOF
[user]
	name = $git_name
	email = $git_email
[safe]
	directory = $FACTORY
[credential "https://github.com"]
	helper = !gh auth git-credential
EOF
sudo install -m 755 "$HERE/agent-vm-factory-start.sh" /usr/local/lib/khe/factory-start
sudo install -m 755 "$HERE/agent-vm-factory-end.sh" /usr/local/lib/khe/factory-end
sudo install -m 644 "$INFRA/factory.md" /usr/local/lib/khe/factory.md
# khe's sandbox without the commands let out of it.
jq -s '.[1] * {sandbox: (.[0].sandbox | del(.excludedCommands))}' \
  "$INFRA/claude-settings.json" "$INFRA/factory-settings.json" > "$TMP/factory-settings.json"
sudo install -m 644 "$TMP/factory-settings.json" /usr/local/lib/khe/factory-settings.json
# Its Claude Code is a root-owned copy: khe's is in a folder it cannot see.
sudo install -d -m 755 /usr/local/lib/khe/factory-bin
sudo install -m 755 "$(readlink -f "$HOME/.local/bin/claude")" /usr/local/lib/khe/factory-bin/claude
sudo test -f /etc/khe/factory.env ||
  echo '# GH_TOKEN and CLAUDE_CODE_OAUTH_TOKEN: infrastructure/agent-vm.md "The factory"' | sudo tee /etc/khe/factory.env >/dev/null
sudo chown root:root /etc/khe/factory.env
sudo chmod 600 /etc/khe/factory.env
sudo install -m 644 "$INFRA/khe-factory.service" "$INFRA/khe-factory.timer" /etc/systemd/system/
sudo systemctl daemon-reload
# A timer that is on takes its new times only when restarted; one that is off stays off.
sudo systemctl try-restart khe-factory.timer

# --- Workspace ---------------------------------------------------------------

step "Workspace"
if ! gh auth status >/dev/null 2>&1; then
  echo "gh is not logged in. Run 'gh auth login -s workflow' (the operator opens the link),"
  echo "then rerun this script to clone the workspace and install each repo."
  exit 0
fi
gh auth setup-git
[ -d "$WORKSPACE/.git" ] || git clone https://github.com/khelias/khe-workspace.git "$WORKSPACE"
(cd "$WORKSPACE" && bash scripts/workspace.sh clone)
# Where "peata tehas" leaves its file; the factory's unit does not start without the folder.
mkdir -p "$WORKSPACE/.factory"

(cd "$WORKSPACE" && bash scripts/workspace.sh deps) ||
  echo "WARN: not every repo's packages were installed; pull $WORKSPACE and rerun its scripts/workspace.sh deps"

# These need a newer Python than Debian's, so their .venv is on uv's; one on
# another interpreter is rebuilt. A failed install warns and the setup goes on;
# a venv this run made is removed, an older working one is kept.
for name in ha-estfeed khe-albums; do
  dir="$WORKSPACE/repos/$name"
  [ -f "$dir/pyproject.toml" ] || continue
  echo "-- $name: .venv"
  venv="$dir/.venv"
  made=''
  if [ "$("$venv/bin/python" -V 2>/dev/null)" != "Python $PYTHON_VERSION" ]; then
    rm -rf "$venv"
    "$py" -m venv "$venv"
    made=1
  fi
  # As in ha-estfeed's validate.yml: the default editable install's path hook
  # fails Home Assistant's tests.
  editable=()
  [ "$name" != ha-estfeed ] || editable=(--config-settings editable_mode=compat)
  if ! "$venv/bin/pip" install --quiet -e "${dir}[dev]" "${editable[@]}"; then
    [ -z "$made" ] || rm -rf "$venv"
    echo "WARN: pip install for $name failed; rerun the setup before committing there"
  fi
done

tales="$WORKSPACE/repos/khe-bunny-tales"
if [ -f "$tales/requirements.txt" ]; then
  echo "-- khe-bunny-tales: .venv"
  [ -d "$tales/.venv" ] || /usr/bin/python3 -m venv "$tales/.venv"
  "$tales/.venv/bin/pip" install --quiet -r "$tales/requirements.txt"
  # The stories app as khe-stories built it, in .kit/, so the commit gate's
  # check runs the leak check's build test instead of skipping it.
  echo "-- khe-bunny-tales: the stories app"
  (cd "$tales" && scripts/build_app.sh output) ||
    echo "WARN: the stories app did not build; rerun the setup, or khe-bunny-tales' check may skip its build test"
fi

ha="$WORKSPACE/repos/khe-home-assistant"
if [ -f "$ha/.github/workflows/ci.yml" ]; then
  echo "-- khe-home-assistant: .venv"
  # One venv for the check's ruff and the HA scripts' websockets. The sandbox
  # template runs the HA scripts outside the sandbox only through this path.
  ruff_pin="$(grep -m 1 -o 'ruff==[0-9.]*' "$ha/.github/workflows/ci.yml" || true)"
  [ -n "$ruff_pin" ] || fail "no ruff pin in khe-home-assistant's ci.yml"
  [ -d "$ha/.venv" ] || /usr/bin/python3 -m venv "$ha/.venv"
  "$ha/.venv/bin/pip" install --quiet "$ruff_pin" "websockets==$WEBSOCKETS_VERSION"
fi

# The printer's MCP server runs outside the sandbox (estate ADR-027 point 3), so it
# runs from root-owned copies a session cannot change. They come from
# khe-meta's origin/main, never the working tree a session can edit, and a
# change is shown and installed only on the operator's yes.
# git in a session-writable checkout $1: its own hooks and fsmonitor stay off,
# as in workspace.sh, and replace refs, which a session can write, are ignored.
# No pager: core.pager is a command too, and less stops a run with no terminal.
checkout_git() {
  git --no-pager -C "$1" -c core.hooksPath=/dev/null -c core.fsmonitor=false --no-replace-objects "${@:2}"
}

meta="$WORKSPACE/repos/khe-meta"
K2_LIB=/usr/local/lib/khe/k2
K2_FILES=(k2.py k2_camera.py k2_gcode.py k2_snapshot.py k2_mcp.py orcaslicer.json)
if [ -d "$meta/.git" ]; then
  echo "-- K2 printer server"
  checkout_git "$meta" fetch -q origin main
  sudo install -d -m 755 "$K2_LIB"
  mkdir "$TMP/k2"
  for f in "${K2_FILES[@]}"; do
    checkout_git "$meta" show "origin/main:house/k2-printer/$f" > "$TMP/k2/$f"
  done
  # A control character could hide a line from the diff on the terminal.
  if LC_ALL=C grep -q $'[\x01-\x08\x0b-\x1f\x7f]' "$TMP"/k2/*; then
    echo "   not installed: a file holds a control character"
  elif diff -ruN "$K2_LIB" "$TMP/k2"; then
    echo "   unchanged"
  else
    checkout_git "$meta" log --format='   %h %an %ad %s' --date=short -10 origin/main -- house/k2-printer/
    answer=n
    [ ! -t 0 ] || read -r -p "Install these K2 printer files from khe-meta $(checkout_git "$meta" rev-parse --short origin/main)? [y/N] " answer
    if [ "$answer" = y ]; then
      sudo install -m 644 "$TMP"/k2/* "$K2_LIB/"
    else
      echo "   not installed; the copies in $K2_LIB stay as they were"
    fi
  fi
fi

step "OrcaSlicer, pinned beside its profiles in khe-meta"
orca_version='' orca_sha256=''
read -r orca_version orca_sha256 < <(jq -r '"\(.version) \(.sha256)"' "$K2_LIB/orcaslicer.json" 2>/dev/null) || true
install_pinned orca-slicer "$orca_version" "$orca_sha256" \
  "https://github.com/OrcaSlicer/OrcaSlicer/releases/download/v@V@/OrcaSlicer_Linux_AppImage_Ubuntu2404_V@V@.AppImage" --help

step "OpenSCAD, pinned in khe-workshop's ci.yml"
workshop="$WORKSPACE/repos/khe-workshop"
: > "$TMP/workshop-ci.yml"
if [ -d "$workshop/.git" ]; then
  checkout_git "$workshop" fetch -q origin main &&
    checkout_git "$workshop" show origin/main:.github/workflows/ci.yml > "$TMP/workshop-ci.yml" || true
fi
openscad_version="$(sed -n '/^ *OPENSCAD_VERSION: */{s///p;q;}' "$TMP/workshop-ci.yml")"
openscad_sha256="$(sed -n '/^ *OPENSCAD_SHA256: */{s///p;q;}' "$TMP/workshop-ci.yml")"
# Snapshots are pruned in time: a failed fetch warns and the setup goes on.
install_pinned openscad "$openscad_version" "$openscad_sha256" \
  "https://files.openscad.org/snapshots/OpenSCAD-@V@-x86_64.AppImage" --version

# Every MCP server runs outside the sandbox, so the managed file lists only
# root-owned copies, and its exclusive control keeps a session from adding
# one of its own (estate ADR-027 point 3). The setup's own checkout runs as root
# already, so mcp-grafana.sh is copied from it.
step "MCP servers in /etc/claude-code/managed-mcp.json"
sudo install -m 755 "$HERE/mcp-grafana.sh" /usr/local/lib/khe/mcp-grafana.sh
if claude mcp get grafana >/dev/null 2>&1 && [ ! -f /etc/claude-code/managed-mcp.json ]; then
  claude mcp remove grafana --scope user
fi
jq -n --arg k2 "$K2_LIB/k2_mcp.py" --argjson with_k2 "$([ -f "$K2_LIB/k2_mcp.py" ] && echo true || echo false)" '
  {mcpServers: ({grafana: {type: "stdio", command: "/usr/local/lib/khe/mcp-grafana.sh", args: []}}
    + if $with_k2 then {k2: {type: "stdio", command: "/usr/bin/python3", args: ["-I", $k2]}} else {} end)}' \
  > "$TMP/managed-mcp.json"
sudo install -d -m 755 /etc/claude-code
sudo install -m 644 -o root -g root "$TMP/managed-mcp.json" /etc/claude-code/managed-mcp.json
jq -r '.mcpServers | keys | join(", ")' /etc/claude-code/managed-mcp.json

echo
echo "=== agent-vm is set up ==="
echo "Still the operator's: claude auth login, a Grafana Viewer token in ~/.config/khe/grafana-token,"
echo "the printer's address in ~/.config/khe/k2-printer.json,"
echo "adding the docker-vm-agent key line above on docker-vm, and the first remote-control run"
echo "(infrastructure/agent-vm.md)."
