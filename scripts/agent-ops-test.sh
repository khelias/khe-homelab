#!/usr/bin/env bash
# Tests scripts/agent-ops.sh with stub docker, sudo, runuser and logger and
# a temporary store, under bash 3.2 and 5.
#
#   scripts/agent-ops-test.sh
set -euo pipefail

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# A copy with every path under $tmp/root, PATH kept for the stubs and a 4 KB
# audio cap; the installed script has no test mode.
script=$tmp/agent-ops
sed -e "s|^prefix=\$|prefix=$tmp/root|" -e "s|^self=.*|self=$script|" -e '/^PATH=/d' \
  -e 's|^audio_max=.*|audio_max=4096|' "$(cd "$(dirname "$0")" && pwd)/agent-ops.sh" > "$script"
chmod +x "$script"
[ "$(grep -cE "^(prefix=$tmp/root|self=$script|audio_max=4096)\$" "$script")" -eq 3 ] ||
  { echo "agent-ops-test: the copy's constants were not rewritten" >&2; exit 1; }
calls=$tmp/calls
failures=0

fail() {
  echo "FAIL: $*" >&2
  failures=$((failures + 1))
}

# --- stubs ------------------------------------------------------------------

mkdir -p "$tmp/bin"
stub() {
  printf '#!/bin/bash\n%s\n' "$2" > "$tmp/bin/$1"
  chmod +x "$tmp/bin/$1"
}
for name in journalctl ufw apt ip tailscale uptime free df findmnt du; do
  stub "$name" "echo \"$name \$*\" >> \"$calls\"; echo \"$name out\""
done
stub logger "echo \"logger \$*\" >> \"$calls\""
# docker: two compose containers and one without a project label.
stub docker '
echo "docker $*" >> "'"$calls"'"
case "$1 $2" in
  "ps -a") if [ "$4" = "{{.Names}}" ]; then printf "homepage\nloki\nplain\n"; else echo "table"; fi ;;
  "inspect --format")
    case "$3" in
      *compose.project*) [ "$5" = plain ] || echo homelab ;;
      *) echo "inspected $5" ;;
    esac ;;
  *) echo "docker out" ;;
esac'
# sudo: only `-n <the script> --root ...`, run as the same user.
stub sudo '
echo "sudo $*" >> "'"$calls"'"
[ "$1" = -n ] && [ "$2" = "'"$script"'" ] && [ "$3" = --root ] || { echo "sudo: refused $*" >&2; exit 1; }
shift
exec "$@"'
stub runuser '
echo "runuser $*" >> "'"$calls"'"
[ "$1" = -u ] && [ "$3" = -- ] || exit 1
shift 3
exec "$@"'
if ! command -v sha256sum > /dev/null 2>&1; then
  stub sha256sum '[ "$1" != -- ] || shift; shasum -a 256 "$@"'
fi
export PATH="$tmp/bin:$PATH"
root=$tmp/root
store="$root/srv/data/stories/audio"
mkdir -p "$store" "$root/srv/data/immich" "$root/srv/backups/2026-12-05" \
  "$root/var/lib/khe-status" "$root/home/khe/homelab/.deploy" "$tmp/outside" "$tmp/etc"
echo "backup line" > "$root/srv/backups/backup.log"
echo "offsite line" > "$root/srv/backups/offsite-backup.log"
echo "status line" > "$root/var/lib/khe-status/status.log"
echo "secret" > "$tmp/etc/passwd"
ln -s "$tmp/outside" "$root/srv/data/link"
git -C "$root/home/khe/homelab" init -q
git -C "$root/home/khe/homelab" -c user.name=t -c user.email=t@t commit -q --allow-empty -m first
echo abc > "$root/home/khe/homelab/.deploy/last-successful-sha"

sha_of() {
  sha256sum "$1" | awk '{print $1}'
}
printf 'old audio' > "$tmp/old.m4a"
old=$(sha_of "$tmp/old.m4a")
cp "$tmp/old.m4a" "$store/$old.m4a"
printf 'new audio' > "$tmp/new.m4a"
new=$(sha_of "$tmp/new.m4a")

# Runs a command line as sshd would hand it over; the output lands in $tmp/out.
ssh_cmd() {
  : > "$calls"
  SSH_ORIGINAL_COMMAND="$1" SSH_CLIENT="10.0.0.1 5000 22" "$script" > "$tmp/out" 2> "$tmp/err"
}

accepted() {
  ssh_cmd "$1" < /dev/null || fail "refused: $1 ($(head -1 "$tmp/err"))"
}

# Refused with exit 2, nothing run past the check, the list on stderr.
refused() {
  local rc=0
  ssh_cmd "$1" < /dev/null || rc=$?
  [ "$rc" -eq 2 ] || fail "not refused with 2 ($rc): $(printf '%q' "$1")"
  grep -q '^docker-vm-agent <verb>' "$tmp/err" || fail "no help on refusal: $1"
  if grep -qvE "^(docker ps -a --format \{\{\.Names\}\}|docker inspect --format \{\{index \.Config\.Labels .*|logger -t agent-ops .*|runuser .*|sudo .*)\$" "$calls"; then
    fail "ran something for: $1: $(cat "$calls")"
  fi
}

called() {
  grep -qF -- "$1" "$calls" || fail "expected call '$1', got: $(cat "$calls")"
}

# --- every verb's good form ---------------------------------------------------

accepted help
grep -q '^  audio-put' "$tmp/out" || fail "help lists the verbs on stdout"
grep -qvE '^(logger|sudo) ' "$calls" && fail "help ran something"
accepted ps
called "docker ps -a --format table"
grep -q 'logger -t agent-ops -- user=.* from=10.0.0.1 cmd=ps' "$calls" || fail "call not logged"
grep -qF "sudo -n $script --root ps" "$calls" || fail "not re-run through sudo"
accepted "logs homepage"
called "docker logs --tail 200 -- homepage"
accepted "logs loki since=2d tail=5000"
called "docker logs --tail 5000 --since 48h -- loki"
accepted "logs loki since=30m"
called "--since 30m"
accepted "inspect homepage"
called "docker inspect --format"
grep -q 'Config.Env' "$calls" && fail "inspect shows env"
accepted stats
called "docker stats --no-stream"
accepted images
accepted docker-df
called "docker system df"
accepted networks
accepted volumes
accepted host
called "df -hT -x tmpfs -x devtmpfs -x overlay"
called "findmnt"
accepted "du /srv/data/immich"
called "du -h -d 1 -- "
accepted "du /srv/backups"
accepted "backup-log backup"
grep -q "backup line" "$tmp/out" || fail "backup log not read"
accepted "backup-log offsite tail=10"
grep -q "offsite line" "$tmp/out" || fail "offsite log not read"
accepted "journal docker.service since=1h lines=500"
called "journalctl --no-pager -n 500 -u docker.service --since -1h"
accepted "journal kernel"
called "journalctl --no-pager -n 100 -k"
accepted "journal actions.runner.khelias-khe-homelab.homelab-runner.service"
accepted updates
called "apt list --upgradable"
accepted net
called "tailscale status"
accepted firewall
called "ufw status numbered"
accepted homelab-git
grep -q first "$tmp/out" || fail "homelab-git shows no log"
grep -q "last deployed: abc" "$tmp/out" || fail "homelab-git shows no deployed sha"
called "runuser -u khe -- git"
called "runuser -u khe -- cat"
accepted status
grep -q "status line" "$tmp/out" || fail "status log not read"
called "runuser -u khe -- tail -n 400"
accepted "restart homepage"
called "docker restart -- homepage"
accepted audio-list
grep -qx "$old.m4a" "$tmp/out" || fail "audio-list"
accepted audio-check
grep -q "1 files checked" "$tmp/out" || fail "audio-check count"

# audio-put: a new file goes in, mode 644, through the store's owner.
ssh_cmd "audio-put $new" < "$tmp/new.m4a" || fail "audio-put refused a good file: $(cat "$tmp/err")"
cmp -s "$tmp/new.m4a" "$store/$new.m4a" || fail "audio-put did not store the bytes"
[ "$(ls -l "$store/$new.m4a" | cut -c1-10)" = "-rw-r--r--" ] || fail "audio-put mode"
called "runuser -u $(id -un) -- $script --store audio-put $new"
accepted audio-check
grep -q "2 files checked" "$tmp/out" || fail "audio-check after put"

# --- audio-put refusals -------------------------------------------------------

put_refused() {
  local rc=0
  ssh_cmd "$1" < "$2" || rc=$?
  [ "$rc" -ne 0 ] || fail "audio-put accepted: $1"
}
put_refused "audio-put $(printf '%064d' 0)" "$tmp/new.m4a"
[ ! -e "$store/$(printf '%064d' 0).m4a" ] || fail "wrong hash stored"
cp "$store/$new.m4a" "$tmp/before"
printf 'other' > "$tmp/other"
put_refused "audio-put $new" "$tmp/other"
cmp -s "$tmp/before" "$store/$new.m4a" || fail "an existing file was replaced"
refused "audio-put ABCDEF"
refused "audio-put ${new}0"
refused "audio-put $new.m4a"
refused "audio-put ../$new"
# Over the cap (4 KB in the copy).
head -c 5000 /dev/zero > "$tmp/big"
put_refused "audio-put $(sha_of "$tmp/big")" "$tmp/big"
grep -q "over 4096 bytes" "$tmp/err" || fail "the cap did not refuse"
[ -z "$(find "$store" -name '.put.*')" ] || fail "a temp file was left in the store"
put_refused "audio-put $new" /dev/null

# A bad name in the store fails audio-check.
echo x > "$store/stray.txt"
ssh_cmd audio-check < /dev/null && fail "audio-check passed a stray file"
mv "$store/stray.txt" "$tmp/"

# --- refusals -------------------------------------------------------------------

refused nope
refused ""
refused "   "
refused "ps extra"
refused "help me"
refused "logs"
refused "logs nobody"
refused "logs homepage follow"
refused "logs homepage follow=1"
refused "logs homepage tail=5001"
refused "logs homepage tail=0"
refused "logs homepage tail=-1"
refused "logs homepage since=5x"
refused "logs homepage since=0h"
refused "logs homepage since=1h since=2h"
refused "logs -f"
refused "logs --tail=1 homepage"
refused "inspect"
refused "inspect homepage loki"
refused "inspect -f{{.Config.Env}}"
refused "restart nobody"
refused "restart plain"
refused "restart homepage loki"
refused "du"
refused "du /srv"
refused "du /etc"
refused "du /srv/data/../../etc"
refused "du /srv/data/."
refused "du /srv/datax"
refused "du /srv/data/link"
refused "du /srv/data/link/x"
refused "du /srv/data/nonexistent"
refused "backup-log"
refused "backup-log nope"
refused "backup-log ../../etc/passwd"
refused "backup-log /etc/passwd"
refused "backup-log backup since=1h"
refused "journal"
refused "journal -u ssh"
refused "journal ssh lines=501"
refused "journal ssh tail=5"
refused "journal ssh extra"
for bad in ';' '|' '&' '$(' '`' '>' '<' $'\n' "'" '"' '\' '*' '?' '~' '{' $'\t'; do
  refused "logs homepage${bad}id"
done
refused "ps; id"
grep -qF 'cmd=ps? id' "$calls" || fail "a refused call is not logged with ? for the off-list character"
refused "bash"
refused "sh -c id"
refused "scp -t /tmp"
refused "scp -f /etc/passwd"
refused "internal-sftp"
refused "/usr/lib/openssh/sftp-server"
refused "rsync --server . /tmp"
refused "git-upload-pack /home/khe/homelab"
refused "$(printf 'ps%.0s' {1..100})"

# No command at all (a login), and the script called with its own arguments.
: > "$calls"
rc=0
env -u SSH_ORIGINAL_COMMAND "$script" > /dev/null 2>&1 < /dev/null || rc=$?
[ "$rc" -eq 2 ] || fail "a login without a command was not refused"
rc=0
SSH_ORIGINAL_COMMAND="ps" "$script" ps > /dev/null 2>&1 < /dev/null || rc=$?
[ "$rc" -eq 2 ] || fail "arguments beside the forced command were accepted"

# The root stage on its own checks argv again.
root_refused() {
  local rc=0
  : > "$calls"
  "$script" --root "$@" > /dev/null 2>&1 < /dev/null || rc=$?
  [ "$rc" -eq 2 ] || fail "root stage accepted: $*"
  if grep -qvE '^docker (ps -a --format \{\{\.Names\}\}|inspect --format \{\{index \.Config\.Labels .*)$' "$calls"; then
    fail "root stage ran: $*"
  fi
}
root_refused nope
root_refused
root_refused bash -c id
root_refused "ps; id"
root_refused logs "homepage; id"
root_refused logs homepage --follow
root_refused du /srv/data/link
root_refused du ../etc
root_refused backup-log ../../etc/passwd
root_refused audio-put "$old.m4a"
root_refused restart plain
: > "$calls"
"$script" --root ps > /dev/null 2>&1 < /dev/null || fail "root stage refused ps"
rc=0
"$script" --store nope > /dev/null 2>&1 < /dev/null || rc=$?
[ "$rc" -eq 2 ] || fail "store stage accepted an unknown verb"

# backup-log never reads past its two files.
grep -rq secret "$tmp/out" && fail "a file outside was read"

if [ "$failures" -gt 0 ]; then
  echo "agent-ops-test: $failures failure(s)" >&2
  exit 1
fi
echo "agent-ops-test: ok"
