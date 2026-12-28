#!/usr/bin/env bash
# The agent's only command on docker-vm: a fixed list of verbs, installed
# root-owned as /usr/local/lib/khe/agent-ops by setup-agent-user.sh and run
# as the forced command of user agent's keys (docs/service-choices.md).
#
#   ssh agent@docker-vm '<verb> [args]'    (through scripts/docker-vm-agent.sh)
#
# Stage one runs as agent, checks SSH_ORIGINAL_COMMAND, logs it and re-runs
# itself through sudo as `--root <verb> [args]`, where every check runs again
# on argv. The story audio and print stores are read and written as their
# owner (`--store`), since /srv is NFS. From the ~/homelab checkout only git is read, as khe: the
# homelab-git verb, and the jobs' scripts and confs at its HEAD commit.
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
  print-list               the files in the print store, as keys
  print-put <key> <sha256> stdin becomes <key> if its bytes hash to sha256
  print-get <key> <sha256> the file at <key>, if it hashes to sha256
  print-delete <key> <sha256>  deletes <key>, if it hashes to sha256
                           a key is <project>/<folder>/<file>, the folder one of
                           slices, source, model, plates, proof
  job-list                 the jobs in scripts/jobs/ at the checkout's HEAD, and their containers
  job-run <job> [KEY=value ...]   start scripts/jobs/<job>.py in container agent-job-<job>
  job-stop <job>           remove container agent-job-<job>
EOF
}

refuse() {
  [ $# -eq 0 ] || echo "agent-ops: $*" >&2
  usage >&2
  exit 2
}

# A well-formed call the store turns down.
reject() {
  echo "${reject_prefix:-agent-ops}: $*" >&2
  exit 3
}

# The test rewrites prefix, self, PATH, audio_max, print_max and job_areas in
# its copy (agent-ops-test.sh).
prefix=
self=/usr/local/lib/khe/agent-ops
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH
data_root=$prefix/srv/data
backups_root=$prefix/srv/backups
store=$data_root/stories/audio
# The workshop's large files (estate ADR-055): never served, and copied
# offsite each night by offsite-backup.sh.
prints=$data_root/prints
homelab=$prefix/home/khe/homelab
status_log=$prefix/var/lib/khe-status/status.log
audio_max=$((200 * 1024 * 1024))
print_max=$((500 * 1024 * 1024))
# One-off data jobs (docs/service-choices.md): the image, the time cap and
# the areas a job may mount, each with the strongest mount it allows. A new
# area is a change here, which the operator installs.
job_image=python:3.15.3-alpine@sha256:13776e2caf0d34b5e76aedb7cec8682d4912b694e2cfda15ec7391124c1d211b
job_dir=$prefix/var/lib/khe/agent-jobs
job_timeout=7200
job_areas="disk-import:ro"

re_name='^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$'
re_unit='^[A-Za-z0-9][A-Za-z0-9@_.:-]{0,127}$'
re_since='^[1-9][0-9]{0,3}[smhd]$'
re_count='^[1-9][0-9]{0,3}$'
re_sha='^[0-9a-f]{64}$'
re_audio='^[0-9a-f]{64}\.m4a$'
re_print='^[a-z0-9][a-z0-9._-]{0,63}/(slices|source|model|plates|proof)/[a-z0-9][a-z0-9._-]{0,95}$'
re_dir='^/srv/(data|backups)(/[A-Za-z0-9_.-]+)*$'
re_job='^[a-z0-9][a-z0-9-]{0,47}$'
re_area='^[a-z0-9][a-z0-9-]{0,63}$'
re_env_key='^[A-Z][A-Z0-9_]{0,31}$'
re_env_value='^[A-Za-z0-9_.-]{1,64}$'
re_commit='^[0-9a-f]{40}$'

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
      updates | net | firewall | homelab-git | status | audio-list | audio-check | print-list | job-list)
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
    print-put | print-get | print-delete)
      [ $# -eq 2 ] || refuse "$verb takes a key and a sha256"
      [[ $1 =~ $re_print ]] || refuse "bad key: $1"
      [[ $2 =~ $re_sha ]] || refuse "not a sha256: $2"
      ;;
    job-stop)
      [ $# -eq 1 ] || refuse "job-stop takes one job"
      [[ $1 =~ $re_job ]] || refuse "bad job: $1"
      ;;
    job-run)
      [ $# -ge 1 ] || refuse "job-run needs a job"
      [[ $1 =~ $re_job ]] || refuse "bad job: $1"
      shift
      [ $# -le 8 ] || refuse "job-run takes at most 8 KEY=value"
      local arg key seen=" "
      for arg in "$@"; do
        key=${arg%%=*}
        [ "$key" != "$arg" ] && [[ $key =~ $re_env_key ]] && [[ ${arg#*=} =~ $re_env_value ]] ||
          refuse "not KEY=value: $arg"
        case $seen in *" $key "*) refuse "$key given twice" ;; esac
        seen="$seen$key "
      done
      ;;
    *) refuse "unknown verb: $verb" ;;
  esac
}

# The container must exist; docker's own name filter is a regex, so match
# the list exactly instead.
has_container() {
  local names
  names=$(docker ps -a --format '{{.Names}}')
  grep -qxF -- "$1" <<< "$names"
}

container() {
  has_container "$1" || refuse "no such container: $1"
}

# Git in khe's checkout, as khe, taking no lock there.
khe_git() {
  as_khe git --no-optional-locks -C "$homelab" "$@"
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

# --- one-off data jobs ----------------------------------------------------------
# A job is scripts/jobs/<job>.py and .conf, read from the checkout's HEAD
# commit through git as khe, never from the working tree: a symlink, a
# skip-worktree bit or an edit after the pull changes nothing that runs.

# The commit the runner last pulled.
job_commit() {
  local commit
  commit=$(khe_git rev-parse --verify -q 'HEAD^{commit}') ||
    reject "the checkout has no HEAD commit"
  [[ $commit =~ $re_commit ]] || reject "not a commit: $commit"
  khe_git merge-base --is-ancestor "$commit" refs/remotes/origin/main ||
    reject "the checkout's HEAD is not on origin/main"
  echo "$commit"
}

# Prints a regular file of scripts/jobs/ at a commit, at most $3 bytes.
job_blob() {
  local commit=$1 file=scripts/jobs/$2 cap=$3 entry mode type object size
  entry=$(khe_git ls-tree -l "$commit" -- "$file")
  [ -n "$entry" ] || reject "no $file at ${commit:0:12}"
  read -r mode type object size _ <<< "$entry"
  [ "$mode" = 100644 ] && [ "$type" = blob ] && [ "${entry#*$'\t'}" = "$file" ] ||
    reject "$file is not a plain file at ${commit:0:12}"
  [[ $object =~ $re_commit ]] && [[ $size =~ ^[0-9]+$ ]] || reject "bad tree entry for $file"
  [ "$size" -le "$cap" ] || reject "$file is over $cap bytes"
  khe_git cat-file blob "$object"
}

job_tmp=

# Parses a job's conf into conf_area, conf_mount and conf_env.
job_conf() {
  local line key value seen=" " k
  conf_area=
  conf_mount=
  conf_env=
  while IFS= read -r line || [ -n "$line" ]; do
    case $line in '' | '#'*) continue ;; esac
    key=${line%%=*}
    value=${line#*=}
    [ "$key" != "$line" ] || reject "a conf line without =: ${line:0:40}"
    case $seen in *" $key "*) reject "$key twice in the conf" ;; esac
    seen="$seen$key "
    case $key in
      area) [[ $value =~ $re_area ]] || reject "bad area: $value"; conf_area=$value ;;
      mount) case $value in ro | rw) conf_mount=$value ;; *) reject "bad mount: $value" ;; esac ;;
      env)
        for k in $value; do [[ $k =~ $re_env_key ]] || reject "bad env key: $k"; done
        conf_env=$value
        ;;
      *) reject "unknown conf key: $key" ;;
    esac
  done <<< "$1"
  [ -n "$conf_area" ] && [ -n "$conf_mount" ] || reject "the conf needs area= and mount="
}

# The real path of a job's area: on the list, its mount within the list's,
# and directly under /srv/data by its own name.
job_area() {
  local entry allowed= real parent
  for entry in $job_areas; do
    [ "${entry%%:*}" != "$conf_area" ] || allowed=${entry#*:}
  done
  [ -n "$allowed" ] || reject "area not on the dispatcher's list: $conf_area"
  [ "$conf_mount" = ro ] || [ "$allowed" = rw ] || reject "$conf_area allows only $allowed"
  [ -d "$data_root/$conf_area" ] || reject "no such area: $conf_area"
  real=$(realpath -- "$data_root/$conf_area") || reject "cannot resolve: $conf_area"
  parent=$(realpath -- "$data_root")
  [ "$real" = "$parent/$conf_area" ] || reject "$conf_area does not resolve to itself"
  echo "$real"
}

# A job's container, if any: refused unless it carries the job's label.
# Prints running, stopped or none.
job_container() {
  local name=agent-job-$1 label running
  has_container "$name" || { echo none; return 0; }
  # Running first: a missing label prints nothing.
  read -r running label <<< "$(docker inspect --format '{{.State.Running}} {{index .Config.Labels "khe.agent-job"}}' -- "$name")"
  [ "$label" = "$1" ] || reject "$name is not a job container"
  if [ "$running" = true ]; then echo running; else echo stopped; fi
}

job_run() {
  local job=$1 commit conf area arg key state script uid gid ro=
  shift
  commit=$(job_commit)
  conf=$(job_blob "$commit" "$job.conf" 1024)
  job_conf "$conf"
  area=$(job_area)
  for arg in "$@"; do
    key=${arg%%=*}
    case " $conf_env " in *" $key "*) ;; *) reject "$job takes no $key" ;; esac
  done
  uid=$(id -u khe) && gid=$(id -g khe) || reject "no user khe"
  mkdir -p -m 700 -- "$job_dir"
  # One job-run of a job at a time, from the state check to the start.
  exec 9> "$job_dir/.$job.lock"
  flock -n 9 || reject "another job-run of $job is starting"
  state=$(job_container "$job")
  [ "$state" != running ] || reject "agent-job-$job is running"
  # A new file each run: a container still holding the old one keeps it.
  script=$job_dir/$job.py
  job_tmp=$(mktemp "$job_dir/.$job.XXXXXX")
  trap 'rm -f "$job_tmp"' EXIT
  job_blob "$commit" "$job.py" 65536 > "$job_tmp"
  chmod 644 "$job_tmp"
  mv -f -- "$job_tmp" "$script"
  [ "$state" = none ] || docker rm -- "agent-job-$job" > /dev/null
  # --init: busybox timeout execs python as PID 1, which ignores its SIGTERM.
  local args=(run -d --init --name "agent-job-$job" --label "khe.agent-job=$job" --restart no
    --network none --user "$uid:$gid" --read-only --tmpfs /tmp
    --cap-drop ALL --security-opt no-new-privileges --pids-limit 128 --cpus 1 --memory 512m
    --workdir /w --mount "type=bind,source=$script,target=/job/run.py,readonly")
  [ "$conf_mount" = rw ] || ro=,readonly
  args+=(--mount "type=bind,source=$area,target=/w$ro")
  for arg in "$@"; do args+=(-e "$arg"); done
  args+=(--entrypoint timeout "$job_image" "$job_timeout" python3 -I -u /job/run.py)
  docker "${args[@]}"
  echo "started agent-job-$job from ${commit:0:12}: docker-vm-agent logs agent-job-$job"
}

job_list() {
  local commit file job
  commit=$(job_commit)
  echo "jobs at ${commit:0:12}:"
  while IFS= read -r file; do
    case $file in scripts/jobs/*.conf) ;; *) continue ;; esac
    job=${file#scripts/jobs/}
    job=${job%.conf}
    [[ $job =~ $re_job ]] || continue
    # A bad conf is listed with its refusal, and the list goes on.
    (
      reject_prefix="$job refused"
      conf=$(job_blob "$commit" "$job.conf" 1024) || exit 3
      job_conf "$conf"
      state=$(job_container "$job") || exit 3
      echo "$job area=$conf_area mount=$conf_mount env=$conf_env container=$state"
    ) 2>&1 || true
  done < <(khe_git ls-tree --name-only "$commit" -- scripts/jobs/)
}

store_owner() {
  local owner
  [ -d "$1" ] || refuse "no store at ${1#"$prefix"}"
  owner=$(ls -ld -- "$1" | awk '{print $3}')
  [ -n "$owner" ] && [ "$owner" != root ] || refuse "${1#"$prefix"} has no owner to write as"
  echo "$owner"
}

# No part of a key's path in the print store may be a symlink: it would lead
# a write, a read or a removal out of the store.
no_links() {
  local path=$prints part
  [ ! -L "$path" ] || reject "the print store is a symlink"
  for part in ${1//\// }; do
    path=$path/$part
    [ ! -L "$path" ] || reject "a symlink in the store: $1"
  done
}

# A stored file that is what its caller says it is, or a refusal.
stored() {
  no_links "$1"
  [ -f "$prints/$1" ] || reject "no $1 in the store"
  [ "$(sha256 "$prints/$1")" = "$2" ] || reject "$1 does not hash to $2"
}

# Reads stdin, at most $2 bytes, into a temp file in the store folder $1; sets
# put_tmp and sum. One pass: the store is on NFS. Not for $(...), whose
# subshell would remove the file.
take_stdin() {
  local size
  put_tmp=$(mktemp "$1/.put.XXXXXX")
  trap 'rm -f "${put_tmp:?}"' EXIT
  sum=$(head -c $(($2 + 1)) | tee "$put_tmp" | sha256sum | awk '{print $1}')
  size=$(ls -ln -- "$put_tmp" | awk '{print $5}')
  [ "$size" -gt 0 ] || reject "empty file"
  [ "$size" -le "$2" ] || reject "over $2 bytes"
}

# Runs as the store's owner, after check.
store_stage() {
  local file name bad=0 n=0 sum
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
      take_stdin "$store" "$audio_max"
      [ "$sum" = "$2" ] || reject "the bytes hash to $sum, not $2"
      chmod 644 "$put_tmp"
      # A hard link never replaces a file another put has just written.
      ln -- "$put_tmp" "$store/$2.m4a" 2> /dev/null || reject "$2.m4a is already in the store"
      echo "added $2.m4a"
      ;;
    print-list)
      # find follows no symlink, so this lists what no_links would let through.
      find "$prints" -mindepth 3 -maxdepth 3 -type f | sort | while IFS= read -r file; do
        name=${file#"$prints"/}
        if [[ $name =~ $re_print ]]; then echo "$name"; fi
      done
      ;;
    print-put)
      no_links "$2"
      file=$prints/$2
      mkdir -p -- "${file%/*}"
      take_stdin "${file%/*}" "$print_max"
      # The actual hash is not named: the client sends a file's bytes without
      # having read them, and only one who knows the hash may store them.
      [ "$sum" = "$3" ] || reject "the bytes do not hash to $3"
      chmod 644 "$put_tmp"
      # A hard link never replaces a file. The same one already there is done.
      if [ -e "$file" ] || ! ln -- "$put_tmp" "$file" 2> /dev/null; then
        [ -f "$file" ] && [ "$(sha256 "$file")" = "$3" ] || reject "another file is at $2"
        echo "already stored $2"
        return 0
      fi
      echo "added $2"
      ;;
    print-get)
      stored "$2" "$3"
      cat -- "$prints/$2"
      ;;
    print-delete)
      stored "$2" "$3"
      rm -- "${prints:?}/${2:?}"
      echo "deleted $2"
      ;;
    *) refuse "not a store verb: $1" ;;
  esac
}

# Runs as root, after check.
run() {
  local verb=$1 owner
  shift
  case $verb in audio-put | print-put) ;; *) exec < /dev/null ;; esac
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
      khe_git status --short --branch
      khe_git log --oneline -10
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
    job-run) job_run "$@" ;;
    job-stop)
      local state
      state=$(job_container "$1")
      [ "$state" != none ] || reject "no container agent-job-$1"
      docker rm -f -- "agent-job-$1"
      ;;
    job-list) job_list ;;
    audio-list | audio-check | audio-put)
      owner=$(store_owner "$store")
      exec runuser -u "$owner" -- "$self" --store "$verb" "$@"
      ;;
    print-list | print-put | print-get | print-delete)
      owner=$(store_owner "$prints")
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
