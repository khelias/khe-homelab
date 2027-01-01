#!/usr/bin/env bash
# Rebuild rehearsal: bring the stacks up once on an empty VM, from git and the
# offsite backup alone. Runs only on a VM whose hostname is rebuild-vm, made
# with create-vm.sh and set up with setup-docker-host.sh.
#
#   sudo ./scripts/rehearse-rebuild.sh fetch   # network on: restore and pull
#   sudo ./scripts/rehearse-rebuild.sh start   # network off: run and check
#
# The restored stacks hold the live server's credentials, so a copy with a
# network would act as the real one. `start` therefore brings up nothing until
# the VM's network card is disconnected, then switches the card off itself until
# every container is gone, so reconnecting it early changes nothing. It leaves
# Docker disabled when it ends, however it ends.
#
# The log holds names, pass or fail and minutes. Command output, which can
# quote a setting, goes to root-only files under /root/rehearsal/detail.
#
# fetch never restores the crontab, the runners, ssh keys or Tailscale state:
# it asks restic for a list of files that does not include them.
set -euo pipefail
umask 022

# rehearse-rebuild-test.sh rewrites prefix, console and the waits in its copy.
prefix=
console=/dev/tty1
network_wait_tries=240 # x 5 s = 20 min to disconnect the card
health_wait_tries=60   # x 10 s = 10 min for the health checks
replug_wait_tries=1440 # x 10 s = 4 h of reminding to reconnect
settle_seconds=90      # no restart in this time, or the container is failing

SCRIPT="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
ROOT_DIR="$(dirname "$(dirname "$SCRIPT")")"
SERVICES_DIR="$ROOT_DIR/services"
VM_USER=khe

log_file=$prefix/var/log/rehearse-rebuild.log
state_dir=$prefix/root/rehearsal
detail_dir=$state_dir/detail
stage_dir=$state_dir/restore
keys_file=$prefix/run/rehearse-rebuild.env
fetched_mark=$state_dir/fetched
data_dir=$prefix/srv/data
net_dir=$prefix/sys/class/net

# shellcheck source=scripts/deploy-order.sh
source "$ROOT_DIR/scripts/deploy-order.sh"

usage() {
  echo "Usage: sudo $0 fetch|start" >&2
  exit 2
}

say() {
  local line
  line="$(date +%H:%M:%S) $*"
  printf '%s\n' "$line" >> "$log_file"
  printf '%s\n' "$line"
  if [ -w "$console" ]; then printf '%s\n' "$line" > "$console" || true; fi
}

die() {
  say "FAIL: $*"
  exit 1
}

# step <name> <command...>: logs pass or fail and the minutes. The command's
# output goes to a root-only file, never to the log. It always returns 0 and
# sets LAST to the command's status (FAILED=1 on a failure): bash drops set -e
# inside anything called as `x || y`, so a step is never called that way.
FAILED=0
LAST=0
step() {
  local name="$1" start=$SECONDS detail
  shift
  detail="$detail_dir/${name//[^A-Za-z0-9._-]/_}.log"
  set +e
  (
    set -e
    "$@"
  ) > "$detail" 2>&1
  LAST=$?
  set -e
  if [ "$LAST" -eq 0 ]; then
    say "pass: $name ($(((SECONDS - start + 59) / 60)) min)"
  else
    FAILED=1
    say "FAIL: $name ($(((SECONDS - start + 59) / 60)) min), details in $detail"
  fi
}

guard_host() {
  [ "$(hostname -s)" = rebuild-vm ] \
    || { echo "FAIL: this runs only on the host rebuild-vm, never on a live server" >&2; exit 1; }
  [ "$(id -u)" = 0 ] || { echo "FAIL: run with sudo" >&2; exit 1; }
  mkdir -p "$detail_dir" "$(dirname "$log_file")" "$(dirname "$keys_file")"
  chmod 700 "$state_dir" "$detail_dir"
  : >> "$log_file"
  chmod 644 "$log_file"
}

# True while anything could still reach the internet or the LAN. A physical
# card counts until it reports no carrier, and an unreadable one counts too.
network_present() {
  local card carrier gateway
  [ -d "$net_dir" ] || return 0
  for card in "$net_dir"/*; do
    [ -e "$card/device" ] || continue
    carrier="$(cat "$card/carrier" 2>/dev/null)" || return 0
    [ "$carrier" = 0 ] || return 0
  done
  gateway="$(ip -4 route show default 2>/dev/null | awk '{print $3; exit}')"
  if [ -n "$gateway" ] && ping -c1 -W2 "$gateway" >/dev/null 2>&1; then return 0; fi
  if ping -c1 -W2 1.1.1.1 >/dev/null 2>&1; then return 0; fi
  if timeout 3 bash -c 'exec 3<>/dev/tcp/1.1.1.1/443' >/dev/null 2>&1; then return 0; fi
  return 1
}

docker_off() {
  systemctl disable docker.service docker.socket >/dev/null 2>&1 || true
  systemctl stop docker.socket docker.service >/dev/null 2>&1 || true
  # Containers can outlive a dockerd that crashed or gave up (KillMode=process),
  # so their shims must be gone too.
  ! systemctl is-active --quiet docker.service \
    && ! systemctl is-active --quiet docker.socket \
    && ! pgrep -f containerd-shim >/dev/null 2>&1
}

cards() {
  local card
  for card in "$net_dir"/*; do
    [ ! -e "$card/device" ] || echo "${card##*/}"
  done
}

cards_down() {
  local card
  for card in $(cards); do
    ip link set dev "$card" down
  done
}

cards_up() {
  local card
  for card in $(cards); do
    ip link set dev "$card" up || true
    networkctl reconfigure "$card" >/dev/null 2>&1 || true
  done
}

any_card_up() {
  local card flags
  for card in $(cards); do
    flags="$(cat "$net_dir/$card/flags" 2>/dev/null)" || return 0
    [ $((flags & 1)) -eq 0 ] || return 0
  done
  return 1
}

# Disabled, so a reboot in the middle of a run brings nothing up.
docker_on() {
  systemctl disable docker.service docker.socket >/dev/null 2>&1 || true
  systemctl start docker.service
}

# Removes what is left of any container while dockerd is stopped, so none can
# start again with it. `compose down` normally leaves nothing here.
wipe_containers() {
  rm -rf "$prefix/var/lib/docker/containers/"*
}

compose() {
  local stack="$1"
  shift
  docker compose -f "$SERVICES_DIR/$stack/docker-compose.yml" "$@"
}

# --- fetch ---------------------------------------------------------------

ask_keys() {
  local account password key_id secret
  [ -f "$keys_file" ] && return 0
  [ -t 0 ] || die "no terminal to ask for the backup's keys (use ssh -t)"
  echo "The backup's keys. Nothing you type is shown." >&2
  read -rsp "Cloudflare account ID: " account && echo >&2
  read -rsp "Backup password: " password && echo >&2
  read -rsp "R2 Access Key ID: " key_id && echo >&2
  read -rsp "R2 Secret Access Key: " secret && echo >&2
  [ -n "$account" ] && [ -n "$password" ] && [ -n "$key_id" ] && [ -n "$secret" ] \
    || die "a key was left empty"
  (
    umask 077
    {
    printf 'export RESTIC_REPOSITORY=%q\n' \
      "s3:https://$account.eu.r2.cloudflarestorage.com/khe-homelab-backup"
    printf 'export RESTIC_PASSWORD=%q\n' "$password"
    printf 'export AWS_ACCESS_KEY_ID=%q\n' "$key_id"
    printf 'export AWS_SECRET_ACCESS_KEY=%q\n' "$secret"
    printf 'export AWS_DEFAULT_REGION=auto\n'
    } > "$keys_file"
  )
}

add_swap() {
  local swap=$prefix/swapfile
  if ! swapon --show=NAME --noheadings | grep -qxF "$swap"; then
    [ -f "$swap" ] || fallocate -l 8G "$swap"
    chmod 600 "$swap"
    mkswap "$swap"
    swapon "$swap"
  fi
  grep -q "^$swap " "$prefix/etc/fstab" \
    || echo "$swap none swap sw 0 0" >> "$prefix/etc/fstab"
}

make_dirs() {
  local dir
  mkdir -p "$data_dir" "$prefix/srv/backups" "$prefix/var/lib/khe-status"
  chown "$VM_USER:$VM_USER" "$data_dir" "$prefix/srv/backups"
  # Loki runs as its own user; git-sync and the pages editor run as 1000.
  mkdir -p "$data_dir/loki" "$data_dir/pages/app" "$data_dir/vaultwarden"
  chown 10001:10001 "$data_dir/loki"
  mkdir -p "$data_dir/stories"
  chown "$VM_USER:$VM_USER" "$data_dir/stories"
  # Photos are not in the offsite backup. Immich refuses to start on a
  # restored database without these markers.
  for dir in thumbs upload backups library profile encoded-video; do
    mkdir -p "$data_dir/immich/upload/$dir"
    touch "$data_dir/immich/upload/$dir/.immich"
  done
}

install_restic() {
  command -v restic >/dev/null || apt-get -o DPkg::Lock::Timeout=300 install -y restic
}

# Writes the newest snapshot's ID and its newest dated directory. --no-lock
# writes nothing to the repository, so a read-only key is enough.
find_snapshot() {
  local snapshot date
  snapshot="$(restic snapshots --no-lock --tag cron-daily --json \
    | jq -r 'sort_by(.time) | last | .short_id // empty')"
  [ -n "$snapshot" ] || { echo "no snapshot in the repository"; return 1; }
  restic ls --no-lock "$snapshot" > "$state_dir/snapshot.ls"
  date="$(grep -oE '^/srv/backups/[0-9]{4}-[0-9]{2}-[0-9]{2}' "$state_dir/snapshot.ls" \
    | sort -u | tail -1)"
  [ -n "$date" ]
  echo "$snapshot" > "$state_dir/snapshot.id"
  echo "${date##*/}" > "$state_dir/backup.date"
}

# The files of one day's backup that are restored. The same list is what the
# rehearsal checks are complete; ssh keys, Tailscale, runners and the crontab
# are deliberately absent.
BACKUP_FILES=(
  immich-postgres.dump
  umami-postgres.dump
  npm-data.tar.gz
  npm-letsencrypt.tar.gz
  uptime-kuma-data.tar.gz
  matter-server-data.tar.gz
  adguard-work.tar.gz
  adguard-config.tar.gz
  mosquitto-config.tar.gz
  pai-config.tar.gz
  pages-files.tar.gz
  vaultwarden-db.sqlite3.gz
  vaultwarden-data.tar.gz
  trek-db.sqlite3.gz
  trek-data.tar.gz
  trek-uploads.tar
  paperless-export.tar
  homeassistant-recorder.db
  homeassistant-config.tar.gz
)

restore_snapshot() {
  local file includes=()
  for file in "${BACKUP_FILES[@]}"; do
    includes+=(--include "/srv/backups/$BACKUP_DATE/$file")
  done
  includes+=(
    --include '/home/khe/homelab/services/*/*/.env'
    --include /srv/data/stories/audio
  )
  rm -rf "$stage_dir"
  restic restore --no-lock "$SNAPSHOT" --target "$stage_dir" "${includes[@]}"
}

# What backup.sh writes and the rehearsal leaves alone, on purpose.
NOT_RESTORED='^(homepage-config\.tar\.gz|ssh-khe\.tar\.gz|tailscale-state\.tar\.gz|crontab\.khe\.txt|actions-runner.*\.tar\.gz|.*\.err|\.finished)$'

# Also names a file backup.sh has gained that no list here knows, so a new
# volume cannot be left out silently.
check_complete() {
  local file missing=0
  for file in "${BACKUP_FILES[@]}"; do
    [ -s "$stage_dir/srv/backups/$BACKUP_DATE/$file" ] \
      || { echo "not in the snapshot: $file"; say "FAIL: not in the backup: $file"; missing=1; }
  done
  while IFS= read -r file; do
    [[ " ${BACKUP_FILES[*]} " == *" $file "* ]] && continue
    [[ "$file" =~ $NOT_RESTORED ]] && continue
    echo "in the snapshot, unknown to this script: $file"
    say "FAIL: the backup has a file the rehearsal does not restore: $file"
    missing=1
  done < <(sed -n "s|^/srv/backups/$BACKUP_DATE/\([^/]*\)$|\1|p" "$state_dir/snapshot.ls")
  return "$missing"
}

# .env files are copied by name into the checkout; a stack with a .env.example
# and no .env in the backup is named.
restore_env_files() {
  local example stack from
  for example in "$SERVICES_DIR"/*/*/.env.example; do
    stack="${example%/.env.example}"
    stack="${stack#"$SERVICES_DIR/"}"
    from="$stage_dir/home/khe/homelab/services/$stack/.env"
    if [ -f "$from" ]; then
      install -o "$VM_USER" -g "$VM_USER" -m 600 "$from" "$SERVICES_DIR/$stack/.env"
      say "pass: .env of $stack"
    else
      say "FAIL: no .env in the backup for $stack"
      FAILED=1
    fi
  done
}

# fill_volume <project> <volume> <archive>: an empty volume, labelled as
# Compose would label it, filled from the archive with its owners kept.
fill_volume() {
  local project="$1" volume="$2" archive="$3" name="$1_$2" mode=xzf
  case "$archive" in *.tar) mode=xf ;; esac
  docker volume rm -f "$name" >/dev/null
  docker volume create --label "com.docker.compose.project=$project" \
    --label "com.docker.compose.volume=$volume" "$name" >/dev/null
  docker run --rm --network none -v "$name":/data \
    -v "$stage_dir/srv/backups/$BACKUP_DATE":/backup:ro \
    alpine:3 tar "$mode" "/backup/$archive" -C /data
}

restore_volumes() {
  local from="$stage_dir/srv/backups/$BACKUP_DATE"
  docker pull -q alpine:3
  fill_volume nginx-proxy-manager npm_data npm-data.tar.gz
  fill_volume nginx-proxy-manager npm_letsencrypt npm-letsencrypt.tar.gz
  fill_volume uptime-kuma uptime_kuma_data uptime-kuma-data.tar.gz
  fill_volume matter-server matter_data matter-server-data.tar.gz
  fill_volume adguard adguard_work adguard-work.tar.gz
  fill_volume trek data trek-data.tar.gz
  fill_volume trek uploads trek-uploads.tar
  fill_volume paperless export paperless-export.tar
  fill_volume homeassistant ha_config homeassistant-config.tar.gz
  gunzip -c "$from/trek-db.sqlite3.gz" | docker run -i --rm --network none -v trek_data:/data \
    alpine:3 sh -c 'cat > /data/travel.db && chown 1000:1000 /data/travel.db'
  docker run --rm --network none -v homeassistant_ha_config:/data -v "$from":/backup:ro \
    alpine:3 cp /backup/homeassistant-recorder.db /data/home-assistant_v2.db
}

restore_files() {
  local from="$stage_dir/srv/backups/$BACKUP_DATE" core="$SERVICES_DIR/core" home="$SERVICES_DIR/home"
  tar xzf "$from/vaultwarden-data.tar.gz" -C "$data_dir/vaultwarden"
  gunzip -c "$from/vaultwarden-db.sqlite3.gz" > "$data_dir/vaultwarden/db.sqlite3"
  rm -f "$data_dir/vaultwarden/db.sqlite3-wal" "$data_dir/vaultwarden/db.sqlite3-shm"
  tar xzf "$from/pages-files.tar.gz" -C "$data_dir/pages"
  chown -R 1000:1000 "$data_dir/pages"

  # Only the untracked files: the rest of each directory comes from git.
  tar xzf "$from/adguard-config.tar.gz" -C "$core/adguard/config" ./AdGuardHome.yaml
  mkdir -p "$home/mosquitto/config" "$home/mosquitto/data" "$home/pai/config"
  tar xzf "$from/mosquitto-config.tar.gz" -C "$home/mosquitto/config" ./passwd
  tar xzf "$from/pai-config.tar.gz" -C "$home/pai/config" ./pai.conf
  chown 1883:1883 "$home/mosquitto/config/passwd" "$home/mosquitto/data"
  chown "$VM_USER:$VM_USER" "$home/mosquitto/config"

  if [ -d "$stage_dir/srv/data/stories/audio" ]; then
    rm -rf "${data_dir:?}/stories/audio"
    mv "$stage_dir/srv/data/stories/audio" "$data_dir/stories/audio"
  else
    echo "no story audio in the snapshot"
    return 1
  fi
}

env_value() {
  local value
  value="$(sed -n "s/^$1=//p" "$SERVICES_DIR/media/immich/.env" | tail -1)"
  value="${value#[\"\']}"
  value="${value%[\"\']}"
  printf '%s' "${value:-$2}"
}

restore_immich() {
  local user db
  user="$(env_value DB_USERNAME postgres)"
  db="$(env_value DB_DATABASE_NAME immich)"
  compose media/immich down
  docker volume rm -f immich_immich_pgdata >/dev/null
  compose media/immich up -d immich-postgres
  # Over TCP: the first start's temporary server listens on the socket only.
  for _ in $(seq 60); do
    docker exec immich-postgres pg_isready -h 127.0.0.1 -U "$user" >/dev/null 2>&1 && break
    sleep 2
  done
  docker exec immich-postgres dropdb -h 127.0.0.1 -U "$user" --if-exists "$db"
  docker exec immich-postgres createdb -h 127.0.0.1 -U "$user" "$db"
  docker exec -i immich-postgres pg_restore -h 127.0.0.1 -U "$user" -d "$db" --no-owner --no-acl \
    < "$stage_dir/srv/backups/$BACKUP_DATE/immich-postgres.dump"
  compose media/immich down
}

restore_umami() {
  compose observability/umami down
  docker volume rm -f umami_pgdata >/dev/null
  compose observability/umami up -d umami-postgres
  for _ in $(seq 60); do
    docker exec umami-postgres pg_isready -h 127.0.0.1 -U umami >/dev/null 2>&1 && break
    sleep 2
  done
  docker exec -i umami-postgres pg_restore -h 127.0.0.1 -U umami -d umami --no-owner --no-acl \
    < "$stage_dir/srv/backups/$BACKUP_DATE/umami-postgres.dump"
  # Here, since the deploy's post-deploy.sh makes the sites in an empty database.
  [ "$(docker exec umami-postgres psql -U umami -d umami -Atc 'SELECT count(*) FROM website')" -ge 1 ] || return 1
  compose observability/umami down
}

pull_images() {
  local stack
  for stack in "${DEPLOY_ORDER[@]}"; do
    step "images $stack" compose "$stack" pull
  done
}

# Before Home Assistant first starts: it moves a corrupt database aside and
# begins a new one, which would then pass.
check_recorder_db() {
  docker run --rm --network none -v homeassistant_ha_config:/config --entrypoint python3 \
    "$(compose home/homeassistant config --images)" -c '
import sqlite3, sys
db = sqlite3.connect("file:/config/home-assistant_v2.db?mode=ro", uri=True)
sys.exit(0 if db.execute("PRAGMA quick_check(1)").fetchone()[0] == "ok" else 1)'
}

# Grafana downloads this plugin when it first starts, which an offline copy
# cannot: put it into its volume now.
install_grafana_plugin() {
  local plugin image
  plugin="$(sed -n 's/.*GF_PLUGINS_PREINSTALL_SYNC=//p' "$SERVICES_DIR/observability/grafana/docker-compose.yml")"
  [ -n "$plugin" ] || return 0
  image="$(compose observability/grafana config --images)"
  docker volume create --label com.docker.compose.project=grafana \
    --label com.docker.compose.volume=grafana_data grafana_grafana_data >/dev/null
  docker run --rm -v grafana_grafana_data:/var/lib/grafana --entrypoint grafana "$image" \
    cli --pluginsDir /var/lib/grafana/plugins plugins install "${plugin%@*}" "${plugin#*@}"
}

# A container left behind would start again with Docker.
remove_containers() {
  local ids
  ids="$(docker ps -aq)"
  # shellcheck disable=SC2086
  [ -z "$ids" ] || docker rm -f $ids >/dev/null
}

fetch_cleanup() {
  local code=$?
  remove_containers >/dev/null 2>&1 || true
  if docker_off; then
    wipe_containers
  else
    say "FAIL: Docker did not stop"
  fi
  if [ "$code" -eq 0 ]; then
    say "fetch: PASS ($(((SECONDS + 59) / 60)) min). Docker is off. Next: start"
  else
    say "fetch: FAIL ($(((SECONDS + 59) / 60)) min). Docker is off. It can be run again."
  fi
}

run_fetch() {
  trap fetch_cleanup EXIT
  trap 'exit 1' HUP INT TERM
  rm -f "$fetched_mark"
  # shellcheck source=/dev/null
  . "$keys_file"
  # Here the network is on: nothing left from an earlier run may come up.
  docker_off || die "Docker did not stop"
  wipe_containers
  docker_on
  step "swap" add_swap
  step "folders" make_dirs
  step "restic" install_restic
  [ "$LAST" -eq 0 ] || die "restic did not install; run fetch again"
  step "newest snapshot" find_snapshot
  if [ "$LAST" -ne 0 ]; then
    # Keys are thrown away only when they are what was refused.
    if grep -qiE 'wrong password|access ?denied|InvalidAccessKeyId|SignatureDoesNotMatch|unable to open config' \
      "$detail_dir/newest_snapshot.log"; then
      rm -f "$keys_file"
      die "the backup did not open; run fetch again and retype the keys"
    fi
    die "the backup did not open; check the network and run fetch again"
  fi
  SNAPSHOT="$(cat "$state_dir/snapshot.id")"
  BACKUP_DATE="$(cat "$state_dir/backup.date")"
  say "snapshot $SNAPSHOT, backup of $BACKUP_DATE"
  step "restore from the backup" restore_snapshot
  [ "$LAST" -eq 0 ] || exit 1
  step "every expected file" check_complete
  restore_env_files
  step "volumes" restore_volumes
  step "files" restore_files
  step "immich database" restore_immich
  step "umami database" restore_umami
  pull_images
  step "home assistant database" check_recorder_db
  step "grafana plugin" install_grafana_plugin
  rm -rf "${stage_dir:?}/srv/data" "${stage_dir:?}/home"
  [ "$FAILED" -eq 0 ] || exit 1
  : > "$fetched_mark"
}

# --- start ---------------------------------------------------------------

wait_offline() {
  local try offline=0
  say ">>> DISCONNECT THE NETWORK CARD NOW (Proxmox: Hardware, net0, Disconnect)"
  for ((try = 0; try < network_wait_tries; try++)); do
    if network_present; then
      offline=0
      [ $((try % 12)) -ne 11 ] || say "still a network, waiting; nothing is running"
    else
      offline=$((offline + 1))
      [ "$offline" -lt 3 ] || return 0
    fi
    sleep 5
  done
  return 1
}

# The card is off while the copy runs. If something switches it on again, it is
# cut first and Docker stopped after.
network_guard() {
  local main=$1
  while sleep 2; do
    if any_card_up; then
      cards_down || true
      say "FAIL: THE NETWORK CARD WAS SWITCHED ON while the copy was running. Stopping Docker."
      docker_off || say ">>> DISCONNECT THE CARD OR SHUT THE VM DOWN NOW"
      kill -TERM "$main" 2>/dev/null || true
      return
    fi
  done
}

# Containers of a stack, one per line: name, state, health.
stack_state() {
  local ids
  ids="$(compose "$1" ps -aq)"
  [ -n "$ids" ] || return 0
  # shellcheck disable=SC2086
  docker inspect -f '{{.Name}} {{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}} {{.RestartCount}}' $ids \
    | sed 's#^/##'
}

# cloudflared is unhealthy without the internet, which is the point here.
offline_by_design() {
  [ "$1" = cloudflare-tunnel ]
}

# What git and the backup are known not to bring back: named, not failed.
known_gap() {
  case "$1" in
    nginx-proxy-manager) echo "it installs its certificate plugin from the internet when it starts" ;;
    trips-reader) echo "its program comes from the khe-trips deploy, not from git or the backup" ;;
    matter-server) echo "it listens on a fixed address of a network Docker numbers anew" ;;
    *) return 1 ;;
  esac
}

# Every stack's containers, one per line: stack, name, state, health, restarts.
all_states() {
  local stack name state health restarts
  for stack in "${DEPLOY_ORDER[@]}"; do
    while read -r name state health restarts; do
      [ -z "$name" ] || echo "$stack $name $state $health $restarts"
    done < <(stack_state "$stack" 2>/dev/null)
  done
}

wait_healthy() {
  local try stack name state health restarts pending
  for ((try = 0; try < health_wait_tries; try++)); do
    pending=0
    while read -r stack name state health restarts; do
      if offline_by_design "$name" || known_gap "$name" >/dev/null; then continue; fi
      if [ "$state" != running ] || { [ "$health" != healthy ] && [ "$health" != none ]; }; then
        pending=1
      fi
    done < <(all_states)
    [ "$pending" -eq 1 ] || return 0
    sleep 10
  done
  return 1
}

# One look can catch a crash loop between two restarts, so two looks, apart.
check_stacks() {
  local stack name state health restarts before states reason failed=0
  before="$(all_states)"
  sleep "$settle_seconds"
  states="$(all_states)"
  while read -r stack name state health restarts; do
    [ -n "$name" ] || continue
    if offline_by_design "$name"; then
      say "expected: $stack $name is $state/$health without a network"
    elif [ "$state" = running ] && { [ "$health" = healthy ] || [ "$health" = none ]; } \
      && grep -qxF "$stack $name $state $health $restarts" <<< "$before"; then
      say "pass: $stack $name ($state/$health)"
    else
      if reason="$(known_gap "$name")"; then
        say "known gap: $stack $name ($state/$health): $reason"
      else
        say "FAIL: $stack $name ($state/$health, $restarts restarts)"
        failed=1
      fi
      docker logs --tail 100 "$name" > "$detail_dir/container-$name.log" 2>&1 || true
    fi
  done <<< "$states"
  # Healthy without them, so no state shows it.
  say "known gap: observability/alertmanager: its secrets are in no backup, so it can send no alert"
  for stack in "${DEPLOY_ORDER[@]}"; do
    if ! grep -q "^$stack " <<< "$states"; then
      say "FAIL: $stack has no container"
      failed=1
    fi
  done
  return "$failed"
}

check_immich_db() {
  local user db tables
  user="$(env_value DB_USERNAME postgres)"
  db="$(env_value DB_DATABASE_NAME immich)"
  tables="$(docker exec immich-postgres psql -U "$user" -d "$db" -At \
    -c "SELECT count(*) FROM information_schema.tables WHERE table_schema='public'")"
  [ "$tables" -ge 20 ]
}

check_umami_db() {
  [ "$(docker exec umami-postgres psql -U umami -d umami -Atc 'SELECT count(*) FROM website_event')" -ge 1 ]
}

check_vaultwarden_db() {
  python3 - "$data_dir/vaultwarden/db.sqlite3" <<'PY'
import sqlite3, sys
db = sqlite3.connect("file:%s?mode=ro" % sys.argv[1], uri=True)
ok = db.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
ok = ok and all(db.execute("SELECT 1 FROM %s LIMIT 1" % t).fetchone() for t in ("users", "ciphers"))
sys.exit(0 if ok else 1)
PY
  [ -s "$data_dir/vaultwarden/rsa_key.pem" ]
}

check_ha_config() {
  docker exec homeassistant python3 -m homeassistant --script check_config -c /config
}

# Runs however start ends: everything down, Docker disabled, then the console
# says whether it is safe to connect the card again.
start_cleanup() {
  local code=$? i stack
  trap '' HUP INT TERM
  trap - EXIT
  # The guard stays until every container is gone.
  if systemctl is-active --quiet docker.service; then
    say "taking the stacks down"
    for ((i = ${#DEPLOY_ORDER[@]} - 1; i >= 0; i--)); do
      stack="${DEPLOY_ORDER[$i]}"
      compose "$stack" down --timeout 30 >/dev/null 2>&1 || say "FAIL: $stack did not come down"
    done
    remove_containers >/dev/null 2>&1 || true
  fi
  if ! docker_off; then
    say ">>> DOCKER DID NOT STOP. Do NOT connect the card. Shut the VM down."
    exit 1
  fi
  [ -z "${GUARD_PID:-}" ] || kill "$GUARD_PID" 2>/dev/null || true
  wipe_containers
  [ -z "${CARDS_OFF:-}" ] || cards_up
  if [ "$code" -eq 0 ]; then
    say "start: PASS ($(((SECONDS + 59) / 60)) min). Docker is off and disabled."
  else
    say "start: FAIL ($(((SECONDS + 59) / 60)) min). Docker is off and disabled."
  fi
  for ((i = 0; i < replug_wait_tries; i++)); do
    if network_present; then
      say "network is back, Docker stays off. Log: $log_file"
      say "This VM holds every secret: copy the log off, then destroy the VM."
      break
    fi
    [ $((i % 6)) -ne 0 ] || say ">>> SAFE: CONNECT THE NETWORK CARD AGAIN (untick Disconnect)"
    sleep 10
  done
  exit "$code"
}

run_start() {
  local stack
  BACKUP_DATE="$(cat "$state_dir/backup.date")"
  trap start_cleanup EXIT
  trap 'exit 1' HUP INT TERM
  wait_offline || die "the network is still there, nothing was started"
  say "no network. Switching the card off and starting the copy."
  CARDS_OFF=1
  cards_down
  docker_on
  network_guard $$ &
  GUARD_PID=$!
  # One stack at a time, so one failure does not hide the rest.
  for stack in "${DEPLOY_ORDER[@]}"; do
    step "up $stack" runuser -u "$VM_USER" -- "$ROOT_DIR/scripts/deploy-stacks.sh" stack "$stack"
  done
  step "waiting for the health checks" wait_healthy
  check_stacks || FAILED=1
  step "immich database" check_immich_db
  step "umami database" check_umami_db
  step "vaultwarden database" check_vaultwarden_db
  step "trek database" "$ROOT_DIR/scripts/verify-trek-backup.sh" \
    "$stage_dir/srv/backups/$BACKUP_DATE"
  step "paperless export" "$ROOT_DIR/scripts/verify-paperless-backup.sh" \
    "$stage_dir/srv/backups/$BACKUP_DATE"
  # Its database is made by the first start, so the import comes after it.
  step "paperless documents" docker exec paperless document_importer ../export --no-progress-bar
  step "home assistant config" check_ha_config
  return "$FAILED"
}

# --- entry ---------------------------------------------------------------

# Runs `__<command>` as a transient systemd unit, so a dropped ssh session
# does not end it, and follows the log while the session lasts.
detach() {
  local command="$1" unit="rehearse-$1" from
  systemctl reset-failed "$unit.service" >/dev/null 2>&1 || true
  from=$(($(wc -l < "$log_file") + 1))
  # ExecStopPost stops Docker even if the script is killed outright.
  systemd-run --unit="$unit" --collect --quiet \
    --property=OOMScoreAdjust=-900 \
    --setenv=HOME=/root \
    --property="ExecStopPost=$(command -v systemctl) stop docker.socket docker.service" \
    /bin/bash "$SCRIPT" "__$command"
  echo "Running as $unit. It goes on if this window closes; the log: $log_file"
  follow "$unit" "$from"
}

follow() {
  local tail_pid
  tail -n "+$2" -f "$log_file" &
  tail_pid=$!
  while systemctl is-active --quiet "$1.service"; do sleep 5; done
  sleep 1
  kill "$tail_pid" 2>/dev/null || true
}

main() {
  [ "$#" -eq 1 ] || usage
  case "$1" in
    fetch | start | __fetch | __start) ;;
    *) usage ;;
  esac
  guard_host
  # Before anything is asked or stopped: a second call must not touch a run.
  case "$1" in
    fetch | start)
      if systemctl is-active --quiet rehearse-fetch.service \
        || systemctl is-active --quiet rehearse-start.service; then
        die "a rehearsal run is already going; follow it: tail -f $log_file"
      fi
      ;;
  esac
  case "$1" in
    fetch)
      ask_keys
      detach fetch
      ;;
    start)
      [ -f "$fetched_mark" ] || die "run fetch first: it has not finished"
      docker_off || die "Docker did not stop"
      rm -f "$keys_file"
      detach start
      ;;
    __fetch) run_fetch ;;
    __start) run_start ;;
  esac
}

main "$@"
