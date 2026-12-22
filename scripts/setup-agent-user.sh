#!/usr/bin/env bash
# Sets up user agent on docker-vm: no password, no groups, keys that run only
# /usr/local/lib/khe/agent-ops, and one sudoers entry for its root stage
# (docs/service-choices.md). The operator runs it, from this checkout:
#
#   sudo scripts/setup-agent-user.sh [--yes] [<authorized_keys file>]
#
# Without a keys file the installed keys stay. The dispatcher is installed
# from scripts/agent-ops.sh after its diff is shown and the operator says yes
# (or with --yes). Idempotent.
set -euo pipefail

dest=/usr/local/lib/khe/agent-ops
home=/home/agent
sshd_conf=/etc/ssh/sshd_config.d/20-agent.conf
sudoers=/etc/sudoers.d/khe-agent
src="$(cd "$(dirname "$0")" && pwd)/agent-ops.sh"

die() {
  echo "setup-agent-user: $*" >&2
  exit 1
}

[ "$(id -u)" -eq 0 ] || die "run it with sudo"
yes=0
if [ "${1:-}" = --yes ]; then
  yes=1
  shift
fi
[ $# -le 1 ] || die "usage: sudo $0 [--yes] [<authorized_keys file>]"
keys=${1:-}

# Every key line is exactly restrict, a from= list and the forced command.
key_re="^restrict,from=\"[0-9A-Fa-f.:/,]+\",command=\"${dest//./\\.}\" ssh-ed25519 [A-Za-z0-9+/=]+( [^\"]*)?\$"
if [ -n "$keys" ]; then
  [ -f "$keys" ] || die "no such file: $keys"
  n=0
  while IFS= read -r line || [ -n "$line" ]; do
    case $line in '' | '#'*) continue ;; esac
    printf '%s\n' "$line" | grep -Eq "$key_re" ||
      die "a key line is not restrict,from=\"...\",command=\"$dest\" ssh-ed25519 ...: ${line:0:60}"
    n=$((n + 1))
  done < "$keys"
  [ "$n" -gt 0 ] || die "no keys in $keys"
elif [ ! -f "$home/.ssh/authorized_keys" ]; then
  die "no keys installed yet: give an authorized_keys file"
fi

# The user: no password, no groups, a home and .ssh it cannot write. sshd
# runs the forced command through the login shell, and bash reads ~/.bashrc
# when sshd starts it, so the home holds no dotfiles of agent's.
if ! id agent > /dev/null 2>&1; then
  useradd --no-create-home --home-dir "$home" --shell /bin/bash --user-group agent
fi
usermod -L -G '' agent
[ "$(id -nG agent)" = agent ] || die "agent is in groups: $(id -nG agent)"
install -d -o root -g root -m 755 "$home" "$home/.ssh"
if [ -n "$keys" ]; then
  install -o root -g root -m 644 "$keys" "$home/.ssh/authorized_keys"
  echo "installed $n key(s) for agent"
fi

# The dispatcher, and the root-only folder its jobs' scripts are copied to.
install -d -o root -g root -m 755 /usr/local/lib/khe
install -d -o root -g root -m 700 /var/lib/khe/agent-jobs
# The print store (estate ADR-055), which the dispatcher writes as khe.
mountpoint -q /srv/data || die "/srv/data is not mounted"
install -d -o khe -g khe -m 755 /srv/data/prints
if cmp -s "$src" "$dest"; then
  echo "$dest is current"
else
  diff -uN "$dest" "$src" || true
  if [ "$yes" -eq 0 ]; then
    read -r -p "Install this as $dest? [y/N] " answer < /dev/tty ||
      die "no terminal to ask on: run it in ssh -t, or with --yes"
    [ "$answer" = y ] || die "not installed"
  fi
  install -o root -g root -m 755 "$src" "$dest.new"
  mv "$dest.new" "$dest"
  echo "installed $dest"
fi

# One sudoers entry: the dispatcher's root stage, which checks argv again.
# No pty, so a put's and a get's bytes pass unchanged.
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
printf '%s\n' "Defaults:agent !use_pty" "agent ALL=(root) NOPASSWD: $dest --root *" > "$tmp"
visudo -cqf "$tmp" || die "sudoers entry does not parse"
install -o root -g root -m 440 "$tmp" "$sudoers"

# sshd: the forced command again, no TTY, no forwarding. Reloaded only when
# the config parses and khe's login is untouched by the Match block.
cat > "$tmp" <<EOF
Match User agent
    ForceCommand $dest
    PermitTTY no
    AllowTcpForwarding no
    AllowStreamLocalForwarding no
    AllowAgentForwarding no
    X11Forwarding no
    PermitTunnel no
    PermitUserRC no
EOF
rm -f "$tmp.old"
[ ! -f "$sshd_conf" ] || cp -p "$sshd_conf" "$tmp.old"
trap 'rm -f "$tmp" "$tmp.old"' EXIT
install -o root -g root -m 644 "$tmp" "$sshd_conf"
restore() {
  if [ -f "$tmp.old" ]; then mv "$tmp.old" "$sshd_conf"; else rm -f "$sshd_conf"; fi
  die "$1; $sshd_conf put back, ssh not reloaded"
}
sshd -t || restore "sshd -t failed"
addr=$(who -m 2> /dev/null | sed -n 's/.*(\([0-9a-fA-F.:]*\))$/\1/p')
for a in 127.0.0.1 ${addr:+"$addr"}; do
  khe=$(sshd -T -C "user=khe,host=x,addr=$a")
  ! grep -qi '^forcecommand /' <<< "$khe" || restore "khe would get the forced command"
  grep -qix 'passwordauthentication no' <<< "$khe" || restore "khe would get password auth"
  grep -qix 'permitrootlogin no' <<< "$khe" || restore "root login would open"
  agent=$(sshd -T -C "user=agent,host=x,addr=$a")
  grep -qix "forcecommand $dest" <<< "$agent" || restore "agent has no forced command"
  grep -qix 'permittty no' <<< "$agent" || restore "agent would get a TTY"
  grep -qix 'allowtcpforwarding no' <<< "$agent" || restore "agent could forward"
done
systemctl reload ssh
echo "agent is set up: sudo -l -U agent, and docker-vm-agent help from a client"
