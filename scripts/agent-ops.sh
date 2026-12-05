#!/usr/bin/env bash
# The agent's only command on docker-vm: a fixed list of verbs, installed
# root-owned as /usr/local/lib/khe/agent-ops by setup-agent-user.sh and run
# as the forced command of user agent's keys (docs/service-choices.md).
#
#   ssh agent@docker-vm '<verb> [args]'    (through scripts/docker-vm-agent.sh)
#
# Stage one runs as agent, checks SSH_ORIGINAL_COMMAND, logs it and re-runs
# itself through sudo as `--root <verb> [args]`, where every check runs again
# on argv. The story audio store is written as its owner (`--store`), since
# /srv is NFS. Nothing is read from the ~/homelab checkout at run time.
set -euo pipefail
set -f

usage() {
  cat <<'EOF'
docker-vm-agent <verb> [args], arguments as key=value:
  help                     this list
  ps                       every container, its status and image
  logs <container> [since=<n>s|m|h|d] [tail=<n>]   default tail 200, max 5000
  inspect <container>      state, health, image, mounts, networks (no env)
  stats                    one sample of each container's use
  images | docker-df | networks | volumes
  host                     uptime, memory, disks, the /srv mounts
  du <dir>                 one level of a directory under /srv/data or /srv/backups
  backup-log backup|offsite [tail=<n>]
  journal <unit>|kernel [since=<n>s|m|h|d] [lines=<n>]   default 100, max 500
  updates                  packages with an upgrade waiting
  net                      IPv6 routes and neighbours, tailscale status
  firewall                 ufw status numbered
  homelab-git              ~/homelab status, last 10 commits, last deployed sha
  status                   the homelab status log
  restart <container>      docker restart of a compose container
  audio-list               the files in the story audio store
  audio-put <sha256>       stdin becomes <sha256>.m4a if its bytes hash to it
  audio-check              every file in the store hashes to its name
EOF
}

refuse() {
  [ $# -eq 0 ] || echo "agent-ops: $*" >&2
  usage >&2
  exit 2
}

# A well-formed call the store turns down.
reject() {
  echo "agent-ops: $*" >&2
  exit 3
}

# The test rewrites prefix, self, PATH and audio_max in its copy
# (agent-ops-test.sh).
prefix=
self=/usr/local/lib/khe/agent-ops
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH
data_root=$prefix/srv/data
backups_root=$prefix/srv/backups
store=$data_root/stories/audio
homelab=$prefix/home/khe/homelab
status_log=$prefix/var/lib/khe-status/status.log
audio_max=$((200 * 1024 * 1024))

re_name='^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$'
re_unit='^[A-Za-z0-9][A-Za-z0-9@_.:-]{0,127}$'
re_since='^[1-9][0-9]{0,3}[smhd]$'
re_count='^[1-9][0-9]{0,3}$'
re_sha='^[0-9a-f]{64}$'
re_audio='^[0-9a-f]{64}\.m4a$'
re_dir='^/srv/(data|backups)(/[A-Za-z0-9_.-]+)*$'

# Parsed options of the current verb.
since=
count=

# key=value options; $1 lists the keys a verb takes, as `since` and
# `<count key>:<cap>`.
parse_opts() {
  local spec=$1 arg key value allowed cap
  shift
  for arg in "$@"; do
    key=${arg%%=*}
    value=${arg#*=}
    [ "$key" != "$arg" ] || refuse "unknown argument: $arg"
    allowed=
    for allowed in $spec ""; do
      [ "${allowed%%:*}" != "$key" ] || break
    done
    [ -n "$allowed" ] || refuse "unknown argument: $arg"
    if [ "$key" = since ]; then
      [ -z "$since" ] || refuse "since given twice"
      [[ $value =~ $re_since ]] || refuse "bad since: $value"
      since=$value
    else
      cap=${allowed#*:}
      [ -z "$count" ] || refuse "$key given twice"
      [[ $value =~ $re_count ]] || refuse "bad $key: $value"
      [ "$value" -le "$cap" ] || refuse "$key over $cap"
      count=$value
    fi
  done
}

# docker's --since takes no days.
since_span() {
  case $since in
    *d) echo "$((${since%d} * 24))h" ;;
    *) echo "$since" ;;
  esac
}

# Checks a verb and its arguments; exits 2 on anything off the list.
check() {
  [ $# -gt 0 ] || refuse "no command"
  local verb=$1
  shift
  case $verb in
    help | ps | stats | images | docker-df | networks | volumes | host | \
      updates | net | firewall | homelab-git | status | audio-list | audio-check)
      [ $# -eq 0 ] || refuse "$verb takes no arguments"
      ;;
    logs)
      [ $# -ge 1 ] || refuse "logs needs a container"
      [[ $1 =~ $re_name ]] || refuse "bad container: $1"
      shift
      parse_opts "since tail:5000" "$@"
      ;;
    inspect | restart)
      [ $# -eq 1 ] || refuse "$verb takes one container"
      [[ $1 =~ $re_name ]] || refuse "bad container: $1"
      ;;
    du)
      [ $# -eq 1 ] || refuse "du takes one directory"
      [[ $1 =~ $re_dir ]] || refuse "du is for /srv/data and /srv/backups: $1"
      case /$1/ in */./* | */../*) refuse "no . or .. in a path" ;; esac
      ;;
    backup-log)
      [ $# -ge 1 ] || refuse "backup-log needs backup or offsite"
      case $1 in backup | offsite) ;; *) refuse "no such backup log: $1" ;; esac
      shift
      parse_opts "tail:5000" "$@"
      ;;
    journal)
      [ $# -ge 1 ] || refuse "journal needs a unit or kernel"
      [[ $1 =~ $re_unit ]] || refuse "bad unit: $1"
      shift
      parse_opts "since lines:500" "$@"
      ;;
    audio-put)
      [ $# -eq 1 ] || refuse "audio-put takes one sha256"
      [[ $1 =~ $re_sha ]] || refuse "not a sha256: $1"
      ;;
    *) refuse "unknown verb: $verb" ;;
  esac
}

# The container must exist; docker's own name filter is a regex, so match
# the list exactly instead.
container() {
  local names
  names=$(docker ps -a --format '{{.Names}}')
  grep -qxF -- "$1" <<< "$names" || refuse "no such container: $1"
}

# Files that khe, or code from the checkout running as khe, writes are read
# as khe: as root, a symlink put there would read any file.
as_khe() {
  runuser -u khe -- "$@"
}

sha256() {
  sha256sum -- "$1" | awk '{print $1}'
}

# The real path of a directory under one of the two roots, or a refusal.
real_dir() {
  local path=$prefix$1 real root
  [ -d "$path" ] || refuse "no such directory: $1"
  real=$(realpath -- "$path") || refuse "cannot resolve: $1"
  for root in "$data_root" "$backups_root"; do
    root=$(realpath -- "$root")
    case $real/ in "$root"/*) echo "$real"; return 0 ;; esac
  done
  refuse "outside /srv/data and /srv/backups: $1"
}

store_owner() {
  local owner
  owner=$(ls -ld -- "$store" | awk '{print $3}')
  [ -n "$owner" ] && [ "$owner" != root ] || refuse "the audio store has no owner to write as"
  echo "$owner"
}

# Runs as the store's owner, after check.
store_stage() {
  local file name bad=0 n=0 sum size
  case $1 in
    audio-list) ls -1 -- "$store" ;;
    audio-check)
      set +f
      for file in "$store"/*; do
        [ -e "$file" ] || continue
        name=${file##*/}
        n=$((n + 1))
        if [[ ! $name =~ $re_audio ]]; then
          echo "not a <sha256>.m4a name: $name" >&2
          bad=1
        elif [ "$(sha256 "$file")" != "${name%.m4a}" ]; then
          echo "does not hash to its name: $name" >&2
          bad=1
        fi
      done
      set -f
      echo "$n files checked"
      return $bad
      ;;
    audio-put)
      # Checked before 200 MB of stdin is read; the link below decides.
      [ ! -e "$store/$2.m4a" ] || reject "$2.m4a is already in the store"
      put_tmp=$(mktemp "$store/.put.XXXXXX")
      trap 'rm -f "$put_tmp"' EXIT
      # One pass over stdin: the store is on NFS.
      sum=$(head -c $((audio_max + 1)) | tee "$put_tmp" | sha256sum | awk '{print $1}')
      size=$(ls -ln -- "$put_tmp" | awk '{print $5}')
      [ "$size" -gt 0 ] || reject "empty file"
      [ "$size" -le "$audio_max" ] || reject "over $audio_max bytes"
      [ "$sum" = "$2" ] || reject "the bytes hash to $sum, not $2"
      chmod 644 "$put_tmp"
      # A hard link never replaces a file another put has just written.
      ln -- "$put_tmp" "$store/$2.m4a" 2> /dev/null || reject "$2.m4a is already in the store"
      echo "added $2.m4a"
      ;;
    *) refuse "not a store verb: $1" ;;
  esac
}

# Runs as root, after check.
run() {
  local verb=$1 owner
  shift
  [ "$verb" = audio-put ] || exec < /dev/null
  case $verb in
    help) usage ;;
    ps) docker ps -a --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}' ;;
    logs)
      container "$1"
      local args=(logs --tail "${count:-200}")
      [ -z "$since" ] || args+=(--since "$(since_span)")
      docker "${args[@]}" -- "$1" 2>&1
      ;;
    inspect)
      container "$1"
      docker inspect --format '{{.Name}}
state={{.State.Status}} health={{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}} started={{.State.StartedAt}} restarts={{.RestartCount}}
image={{.Config.Image}} {{.Image}}
mounts={{range .Mounts}}{{.Source}}:{{.Destination}}:{{if .RW}}rw{{else}}ro{{end}} {{end}}
networks={{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' -- "$1"
      ;;
    stats) docker stats --no-stream ;;
    images) docker images ;;
    docker-df) docker system df ;;
    networks) docker network ls ;;
    volumes) docker volume ls ;;
    host)
      uptime
      free -h
      df -hT -x tmpfs -x devtmpfs -x overlay
      findmnt -lo TARGET,SOURCE,FSTYPE,OPTIONS | awk 'NR == 1 || $1 ~ /^\/srv/'
      ;;
    du)
      local dir
      dir=$(real_dir "$1")
      du -h -d 1 -- "$dir" 2>&1
      ;;
    backup-log)
      local log=$backups_root/backup.log
      [ "$1" = backup ] || log=$backups_root/offsite-backup.log
      as_khe tail -n "${count:-200}" -- "$log"
      ;;
    journal)
      local args=(--no-pager -n "${count:-100}")
      if [ "$1" = kernel ]; then args+=(-k); else args+=(-u "$1"); fi
      [ -z "$since" ] || args+=(--since "-$(since_span)")
      journalctl "${args[@]}"
      ;;
    updates) apt list --upgradable 2>/dev/null ;;
    net)
      ip -6 route
      ip -6 neigh
      tailscale status
      ;;
    firewall) ufw status numbered ;;
    homelab-git)
      as_khe git --no-optional-locks -C "$homelab" status --short --branch
      as_khe git --no-optional-locks -C "$homelab" log --oneline -10
      echo "last deployed: $(as_khe cat -- "$homelab/.deploy/last-successful-sha")"
      ;;
    status) as_khe tail -n 400 -- "$status_log" ;;
    restart)
      container "$1"
      local project
      project=$(docker inspect --format '{{index .Config.Labels "com.docker.compose.project"}}' -- "$1")
      [ -n "$project" ] && [ "$project" != "<no value>" ] || refuse "not a compose container: $1"
      docker restart -- "$1"
      ;;
    audio-list | audio-check | audio-put)
      owner=$(store_owner)
      exec runuser -u "$owner" -- "$self" --store "$verb" "$@"
      ;;
    *) refuse "unknown verb: $verb" ;;
  esac
}

case ${1:-} in
  --root)
    shift
    check "$@"
    run "$@"
    ;;
  --store)
    shift
    check "$@"
    store_stage "$@"
    ;;
  "")
    cmd=${SSH_ORIGINAL_COMMAND:-}
    client=${SSH_CLIENT:-}
    # Every call is logged, refused ones too, with anything off the list as ?.
    shown=${cmd:0:256}
    logger -t agent-ops -- "user=$(id -un) from=${client%% *} cmd=${shown//[^A-Za-z0-9_.=:\/@ -]/?}" || true
    [ ${#cmd} -le 256 ] || refuse "command too long"
    case $cmd in *[!A-Za-z0-9_.=:/@\ -]*) refuse "a character off the list" ;; esac
    read -r -a words <<< "$cmd"
    [ ${#words[@]} -gt 0 ] || refuse "no command"
    check "${words[@]}"
    exec sudo -n "$self" --root "${words[@]}"
    ;;
  *) refuse "called with arguments" ;;
esac
