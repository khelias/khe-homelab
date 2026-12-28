#!/usr/bin/env bash
# Tests scripts/agent-ops.sh with stub docker, sudo, runuser and logger and
# temporary stores, under bash 3.2 and 5, and the file= side of its client,
# scripts/docker-vm-agent.sh, with a stub ssh that runs the dispatcher.
#
#   scripts/agent-ops-test.sh
set -euo pipefail

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# A copy with every path under $tmp/root, PATH kept for the stubs and 4 KB
# caps; the installed script has no test mode.
script=$tmp/agent-ops
areas="disk-import:ro scratch:rw alias:rw backuplink:ro"
sed -e "s|^prefix=\$|prefix=$tmp/root|" -e "s|^self=.*|self=$script|" -e '/^PATH=/d' \
  -e 's|^audio_max=.*|audio_max=4096|' -e 's|^print_max=.*|print_max=4096|' \
  -e "s|^job_areas=.*|job_areas=\"$areas\"|" \
  "$(cd "$(dirname "$0")" && pwd)/agent-ops.sh" > "$script"
chmod +x "$script"
[ "$(grep -cE "^(prefix=$tmp/root|self=$script|audio_max=4096|print_max=4096|job_areas=\"$areas\")\$" "$script")" -eq 5 ] ||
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
# id: khe exists only on docker-vm.
stub flock '[ "$1" = -n ] && [ "$2" = 9 ] && [ ! -e "'"$tmp"'/flock-busy" ] || exit 1'
real_id=$(command -v id)
stub id '
case "$*" in
  "-u khe") echo 1000 ;;
  "-g khe") echo 1001 ;;
  *) exec '"$real_id"' "$@" ;;
esac'
# docker: two compose containers and one without a project label.
stub docker '
echo "docker $*" >> "'"$calls"'"
case "$1 $2" in
  "ps -a") if [ "$4" = "{{.Names}}" ]; then printf "homepage\nloki\nplain\nagent-job-running\nagent-job-stopped\nagent-job-fake\n"; else echo "table"; fi ;;
  "inspect --format")
    case "$3" in
      *compose.project*) [ "$5" = plain ] || echo homelab ;;
      *khe.agent-job*)
        case "$5" in
          agent-job-fake) echo "false " ;;
          agent-job-running) echo "true running" ;;
          *) echo "false ${5#agent-job-}" ;;
        esac ;;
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
prints="$root/srv/data/prints"
mkdir -p "$store" "$prints" "$root/srv/data/immich" "$root/srv/backups/2026-12-05" \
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
root_refused print-delete ../../etc/passwd "$(printf '%064d' 0)"
root_refused print-put egg/slices/a abc
root_refused restart plain
: > "$calls"
"$script" --root ps > /dev/null 2>&1 < /dev/null || fail "root stage refused ps"
rc=0
"$script" --store nope > /dev/null 2>&1 < /dev/null || rc=$?
[ "$rc" -eq 2 ] || fail "store stage accepted an unknown verb"

# --- the print store ------------------------------------------------------------

accepted print-list
[ ! -s "$tmp/out" ] || fail "print-list of an empty store: $(cat "$tmp/out")"
# Every byte value, so a get that changes one shows.
perl -e 'print map { chr } 0..255' > "$tmp/slice"
slice=$(sha_of "$tmp/slice")
key=egg/slices/egg_1.gcode
ssh_cmd "print-put $key $slice" < "$tmp/slice" || fail "print-put refused: $(cat "$tmp/err")"
cmp -s "$tmp/slice" "$prints/$key" || fail "print-put did not store the bytes"
[ "$(ls -l "$prints/$key" | cut -c1-10)" = "-rw-r--r--" ] || fail "print-put mode"
called "runuser -u $(id -un) -- $script --store print-put $key $slice"
accepted print-list
[ "$(cat "$tmp/out")" = "$key" ] || fail "print-list: $(cat "$tmp/out")"
ssh_cmd "print-put $key $slice" < "$tmp/slice" || fail "the same file again was refused"
grep -q "already stored" "$tmp/out" || fail "the same file again: $(cat "$tmp/out")"
[ -z "$(find "$prints" -name '.put.*')" ] || fail "a temp file was left by a repeated put"

# Turned down with exit 3: the call is well formed.
rejected() {
  local rc=0
  ssh_cmd "$1" < "${2:-/dev/null}" || rc=$?
  [ "$rc" -eq 3 ] || fail "not rejected with 3 ($rc): $1 ($(head -1 "$tmp/err"))"
}

# Never replaced, whatever hash the caller names.
printf 'other slice' > "$tmp/other-slice"
# The stored file's hash does not pass other bytes off as stored.
rejected "print-put $key $slice" "$tmp/other-slice"
rejected "print-put $key $(sha_of "$tmp/other-slice")" "$tmp/other-slice"
cmp -s "$tmp/slice" "$prints/$key" || fail "print-put replaced a file"
# Wrong hash, over the cap, empty: nothing stored, and the hash is not told.
rejected "print-put egg/slices/b.gcode $slice" "$tmp/other-slice"
grep -q "$(sha_of "$tmp/other-slice")" "$tmp/err" "$tmp/out" && fail "print-put told the bytes' hash"
rejected "print-put egg/slices/b.gcode $(sha_of "$tmp/big")" "$tmp/big"
grep -q "over 4096 bytes" "$tmp/err" || fail "the print cap did not refuse"
rejected "print-put egg/slices/b.gcode $slice"
[ ! -e "$prints/egg/slices/b.gcode" ] || fail "a refused put was stored"
[ -z "$(find "$prints" -name '.put.*')" ] || fail "a temp file was left in the print store"

accepted "print-get $key $slice"
cmp -s "$tmp/slice" "$tmp/out" || fail "print-get changed the bytes"
rejected "print-get $key $(sha_of "$tmp/other-slice")"
[ ! -s "$tmp/out" ] || fail "print-get sent bytes for a wrong hash"
rejected "print-get egg/slices/none.gcode $slice"
rejected "print-delete $key $(sha_of "$tmp/other-slice")"
[ -f "$prints/$key" ] || fail "print-delete with a wrong hash deleted"
rejected "print-delete egg/slices/none.gcode $slice"

for bad in ../egg/slices/a egg/slices/../a egg/slices/.a egg/slices/-a egg/other/a egg/models/a egg/slices \
  /egg/slices/a egg//a Egg/slices/a egg/slices/a/b .egg/slices/a -egg/slices/a \
  egg/slices/a..b/.. "$(printf 'e%.0s' {1..65})/slices/a"; do
  refused "print-put $bad $slice"
  refused "print-get $bad $slice"
  refused "print-delete $bad $slice"
done
refused "print-put $key"
refused "print-put $key ${slice}0"
refused "print-get $key $slice extra"
refused "print-delete $key"
refused "print-delete"
refused "print-list extra"

# Every folder a key may name.
for folder in source model plates proof; do
  k=egg/$folder/a.3mf
  ssh_cmd "print-put $k $slice" < "$tmp/slice" || fail "print-put refused $k: $(cat "$tmp/err")"
  accepted print-list
  grep -qxF "$k" "$tmp/out" || fail "print-list left out $k"
  rm -r "$prints/egg/$folder"
done

# A symlink anywhere on a key's path leads nowhere.
mkdir -p "$tmp/outside/slices" "$prints/egg/source"
cp "$tmp/slice" "$tmp/outside/slices/a.gcode"
ln -s "$tmp/outside" "$prints/away"
ln -s "$tmp/outside/slices" "$prints/egg/linked"
ln -s "$tmp/outside/slices/a.gcode" "$prints/egg/source/a.gcode"
for bad in away/slices/a.gcode egg/source/a.gcode; do
  rejected "print-get $bad $slice"
  [ ! -s "$tmp/out" ] || fail "print-get read through a symlink: $bad"
  rejected "print-delete $bad $slice"
  rejected "print-put $bad $slice" "$tmp/slice"
done
rm -r "$prints/egg/source"
ln -s "$tmp/outside/slices" "$prints/egg/source"
rejected "print-put egg/source/new.gcode $slice" "$tmp/slice"
[ -f "$tmp/outside/slices/a.gcode" ] && [ ! -e "$tmp/outside/slices/new.gcode" ] ||
  fail "a symlink led out of the store"
accepted print-list
[ "$(cat "$tmp/out")" = "$key" ] || fail "print-list followed a symlink: $(cat "$tmp/out")"

mv "$prints" "$tmp/prints-away"
refused "print-list"
grep -q "no store at /srv/data/prints" "$tmp/err" || fail "a missing store: $(cat "$tmp/err")"
mv "$tmp/prints-away" "$prints"

accepted "print-delete $key $slice"
[ ! -e "$prints/$key" ] || fail "print-delete left the file"

# --- the client's file= -----------------------------------------------------------

# The client with its home and PATH the test's, and an ssh that hands the
# command to the dispatcher as sshd would.
client=$tmp/docker-vm-agent
home=$(cd -P "$tmp" && pwd -P)/home
sed -e '/^PATH=/d' -e "s|^home=\$(eval.*|home=$home|" "$(cd "$(dirname "$0")" && pwd)/docker-vm-agent.sh" > "$client"
grep -qx "home=$home" "$client" || { echo "agent-ops-test: the client's home was not rewritten" >&2; exit 1; }
stub ssh '
while [ "$1" != docker-vm ]; do shift; done
shift
echo "ssh $*" >> "'"$tmp"'/ssh-calls"
SSH_ORIGINAL_COMMAND="$*" SSH_CLIENT="10.0.0.1 5000 22" exec "'"$script"'"'
data=$home/khe/repos/khe-workshop-data
mkdir -p "$data/projects/egg/slices" "$home/.ssh"
cp "$tmp/slice" "$data/projects/egg/slices/egg_1.gcode"
cp "$tmp/slice" "$tmp/secret"

# agent <args...>: the client run from the workshop data's checkout.
agent() {
  : > "$tmp/ssh-calls"
  (cd "$data" && HOME=$home bash "$client" "$@") > "$tmp/out" 2> "$tmp/err"
}
client_refused() {
  local rc=0
  agent "$@" || rc=$?
  [ "$rc" -eq 2 ] || fail "client did not refuse ($rc): $* ($(head -1 "$tmp/err"))"
  [ ! -s "$tmp/ssh-calls" ] || fail "client called ssh for: $*"
}

agent print-put "$key" "$slice" file=projects/egg/slices/egg_1.gcode || fail "client put: $(cat "$tmp/err")"
cmp -s "$tmp/slice" "$prints/$key" || fail "client put did not store the bytes"
grep -q "file=" "$tmp/ssh-calls" && fail "file= was sent to the dispatcher"
agent print-get "$key" "$slice" file=projects/egg/slices/back.gcode || fail "client get: $(cat "$tmp/err")"
cmp -s "$tmp/slice" "$data/projects/egg/slices/back.gcode" || fail "client get changed the bytes"
agent print-get "$key" "$slice" "file=$data/projects/egg/slices/back.gcode" || fail "client get again"
grep -q "already there" "$tmp/out" || fail "client get of a file that is there: $(cat "$tmp/out")"
echo mine > "$data/projects/egg/slices/mine.gcode"
client_refused print-get "$key" "$slice" file=projects/egg/slices/mine.gcode
[ "$(cat "$data/projects/egg/slices/mine.gcode")" = mine ] || fail "a get replaced a file"
rc=0
agent print-get egg/slices/none.gcode "$slice" file=projects/egg/slices/none.gcode || rc=$?
[ "$rc" -eq 3 ] || fail "the dispatcher's refusal was not passed on ($rc)"
[ ! -e "$data/projects/egg/slices/none.gcode" ] || fail "a refused get left a file"
[ -z "$(find "$data" -name '.get.*')" ] || fail "a temp file was left by a get"
# The redirect form is unchanged.
: > "$tmp/ssh-calls"
HOME=$home bash "$client" print-get "$key" "$slice" > "$tmp/out" 2> "$tmp/err" || fail "client get to stdout"
cmp -s "$tmp/slice" "$tmp/out" || fail "client get to stdout changed the bytes"

# Nothing outside projects/, by the real path.
client_refused print-put "$key" "$slice" "file=$tmp/secret"
client_refused print-put "$key" "$slice" file=../../../../secret
client_refused print-get "$key" "$slice" "file=$tmp/new-file"
client_refused print-get "$key" "$slice" file=projects/../new-file
client_refused print-get "$key" "$slice" file=projects/egg/slices/.hidden
client_refused print-get "$key" "$slice" file=projects/egg/slices/
ln -s "$tmp/secret" "$data/projects/egg/slices/link.gcode"
client_refused print-put "$key" "$slice" file=projects/egg/slices/link.gcode
client_refused print-get "$key" "$slice" file=projects/egg/slices/link.gcode
ln -s "$tmp/nowhere" "$data/projects/egg/slices/dangling.gcode"
client_refused print-get "$key" "$slice" file=projects/egg/slices/dangling.gcode
[ ! -e "$tmp/nowhere" ] || fail "a get wrote through a dangling link"
ln -s "$tmp/outside" "$data/projects/egg/out"
client_refused print-put "$key" "$slice" file=projects/egg/out/slices/a.gcode
client_refused print-get "$key" "$slice" file=projects/egg/out/new.gcode
mkdir -p "$tmp/elsewhere/egg"
cp "$tmp/slice" "$tmp/elsewhere/egg/a.gcode"
mv "$data/projects" "$data/projects.real"
ln -s "$tmp/elsewhere" "$data/projects"
client_refused print-put "$key" "$slice" file=projects/egg/a.gcode
client_refused print-get "$key" "$slice" file=projects/egg/new.gcode
rm "$data/projects"
mv "$data/projects.real" "$data/projects"
client_refused print-put "$key" "$slice" file=projects/egg/slices/egg_1.gcode file=projects/egg/slices/egg_1.gcode
client_refused print-put "$key" "$slice" file=
client_refused print-put "$key" file=projects/egg/slices/egg_1.gcode
client_refused print-get "$key" abc file=projects/egg/slices/x.gcode
client_refused print-put "$key" "$slice" -o file=projects/egg/slices/egg_1.gcode

# --- one-off jobs ---------------------------------------------------------------

co=$root/home/khe/homelab
mkdir -p "$co/scripts/jobs" "$root/srv/data/disk-import/passport" "$root/srv/data/scratch" "$root/srv/backups/x"
ln -s "$root/srv/data/disk-import" "$root/srv/data/alias"
ln -s "$root/srv/backups/x" "$root/srv/data/backuplink"
jobconf() { printf '%s\n' "${@:2}" > "$co/scripts/jobs/$1.conf"; echo "print('$1')" > "$co/scripts/jobs/$1.py"; }
jobconf census area=disk-import mount=ro "env=DIR MODE"
jobconf running area=disk-import mount=ro
jobconf stopped area=disk-import mount=ro
jobconf fake area=disk-import mount=ro
jobconf rwjob area=disk-import mount=rw
jobconf scratch area=scratch mount=rw
jobconf unlisted area=immich mount=ro
jobconf nested area=disk-import/passport mount=ro
jobconf extra area=disk-import mount=ro other=1
jobconf twice area=disk-import area=disk-import mount=ro
jobconf nomount area=disk-import
jobconf aliased area=alias mount=ro
jobconf backups area=backuplink mount=ro
jobconf big area=disk-import mount=ro "# $(head -c 1100 /dev/zero | tr '\0' x)"
jobconf linked area=disk-import mount=ro
ln -sf census.py "$co/scripts/jobs/linked.py"
git -C "$co" add -A scripts
git -C "$co" -c user.name=t -c user.email=t@t commit -q -m jobs
git -C "$co" update-ref refs/remotes/origin/main HEAD
# A working-tree edit after the commit, and a job only in the tree.
echo "print('edited')" > "$co/scripts/jobs/census.py"
jobconf uncommitted area=disk-import mount=ro

job_rejected() {
  rejected "$1"
  grep -qE '^docker (run|rm)' "$calls" && fail "ran docker for: $1: $(cat "$calls")"
  return 0
}

area_real=$(realpath "$root/srv/data/disk-import")
jobs=$root/var/lib/khe/agent-jobs
# Git for Windows cannot give a new folder the mode agent-ops.sh asks for.
case $(uname -s) in MINGW*) mkdir -p "$jobs" ;; esac
accepted "job-run census DIR=passport MODE=a.b-c_1"
called "docker run -d --init --name agent-job-census --label khe.agent-job=census --restart no --network none --user 1000:1001 --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges --pids-limit 128 --cpus 1 --memory 512m --workdir /w --mount type=bind,source=$jobs/census.py,target=/job/run.py,readonly --mount type=bind,source=$area_real,target=/w,readonly -e DIR=passport -e MODE=a.b-c_1 --entrypoint timeout python:3.15.3-alpine@sha256:"
called " 7200 python3 -I -u /job/run.py"
grep -q "docker rm" "$calls" && fail "job-run removed a container that was not there"
[ "$(cat "$jobs/census.py")" = "print('census')" ] || fail "the job ran the working tree, not the commit"
[ "$(ls -l "$jobs/census.py" | cut -c1-10)" = "-rw-r--r--" ] || fail "the job copy's mode"
[ -z "$(find "$jobs" -name '.*' ! -name '*.lock')" ] || fail "a temp file was left in the jobs folder"
accepted "job-run scratch"
called "--mount type=bind,source=$(realpath "$root/srv/data/scratch"),target=/w --entrypoint"
accepted "job-run stopped"
called "docker rm -- agent-job-stopped"
called "docker run -d --init --name agent-job-stopped"
accepted "job-stop running"
called "docker rm -f -- agent-job-running"
accepted "job-list"
grep -q "^census area=disk-import mount=ro env=DIR MODE container=none" "$tmp/out" || fail "job-list: $(cat "$tmp/out")"
grep -q "^fake refused: agent-job-fake is not a job container" "$tmp/out" || fail "job-list: fake not refused"
grep -q "^fake area" "$tmp/out" && fail "job-list printed a line after a refusal"
[ "$(grep -c "^big " "$tmp/out")" -eq 1 ] || fail "job-list: big has more than one line"
grep -q "^running .* container=running" "$tmp/out" || fail "job-list shows no running container"
grep -q "uncommitted" "$tmp/out" && fail "job-list shows a job only in the tree"
grep -q "^big refused: scripts/jobs/big.conf is over 1024 bytes" "$tmp/out" || fail "job-list hides a bad conf"

job_rejected "job-run nosuch"
touch "$tmp/flock-busy"
job_rejected "job-run census"
grep -q "another job-run of census is starting" "$tmp/err" || fail "a held lock did not refuse"
rm "$tmp/flock-busy"
git -C "$co" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "off main"
job_rejected "job-run census"
grep -q "not on origin/main" "$tmp/err" || fail "a HEAD off origin/main was not the refusal"
git -C "$co" reset -q --hard refs/remotes/origin/main
echo "print('edited')" > "$co/scripts/jobs/census.py"
job_rejected "job-run uncommitted"
job_rejected "job-run linked"
job_rejected "job-run unlisted"
job_rejected "job-run rwjob"
job_rejected "job-run nested"
job_rejected "job-run extra"
job_rejected "job-run twice"
job_rejected "job-run nomount"
job_rejected "job-run aliased"
job_rejected "job-run backups"
job_rejected "job-run big"
job_rejected "job-run census OTHER=1"
job_rejected "job-run running"
job_rejected "job-run fake"
job_rejected "job-stop fake"
job_rejected "job-stop census"
refused "job-run"
refused "job-run Census"
refused "job-run ../census"
refused "job-run census DIR"
refused "job-run census dir=x"
refused "job-run census DIR=a b"
refused "job-run census DIR=a/b"
refused "job-run census DIR=x DIR=y"
refused "job-run census DIR=\$HOME"
refused "job-run census --network=host"
refused "job-run census A=1 B=1 C=1 D=1 E=1 F=1 G=1 H=1 I=1"
refused "job-stop"
refused "job-stop running extra"
refused "job-list extra"
root_refused job-run "census; id"
root_refused job-run census "DIR=a b"

# backup-log never reads past its two files.
grep -rq secret "$tmp/out" && fail "a file outside was read"

if [ "$failures" -gt 0 ]; then
  echo "agent-ops-test: $failures failure(s)" >&2
  exit 1
fi
echo "agent-ops-test: ok"
