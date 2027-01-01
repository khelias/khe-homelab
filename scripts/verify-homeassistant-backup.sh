#!/usr/bin/env bash
# Checks one day's Home Assistant copies (verify-homeassistant-backup.py says
# what). restore-verify.sh runs it weekly on the offsite ones:
#
#   verify-homeassistant-backup.sh /srv/backups/<date>
#
# It runs in the image Home Assistant runs, already local.
set -euo pipefail

DIR="${1:?usage: $0 <backup dir>}"

fail() {
  echo "FAIL: Home Assistant $1"
  exit 1
}

for file in homeassistant-recorder.db homeassistant-config.tar.gz; do
  [ -s "$DIR/$file" ] || fail "copy is missing: $file"
done

IMAGE="$(docker inspect -f '{{.Image}}' homeassistant 2>/dev/null)" \
  || fail "container is not here to take the image from"
docker run --rm -i --network none --read-only --user "$(id -u):$(id -g)" \
  --entrypoint python3 -v "$DIR/homeassistant-recorder.db":/recorder.db:ro \
  -v "$DIR/homeassistant-config.tar.gz":/config.tar.gz:ro "$IMAGE" \
  - /recorder.db /config.tar.gz \
  < "$(dirname "$0")/verify-homeassistant-backup.py" 2>&1
