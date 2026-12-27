#!/usr/bin/env bash
# Checks one day's Paperless export (verify-paperless-backup.py says what).
# backup.sh runs it on the tar it has just made, restore-verify.sh weekly on the
# offsite one:
#
#   verify-paperless-backup.sh /srv/backups/<date>
#
# It runs in the image Paperless runs, already local.
set -euo pipefail

DIR="${1:?usage: $0 <backup dir>}"
TAR="$DIR/paperless-export.tar"

fail() {
  echo "FAIL: Paperless $1"
  exit 1
}

[ -s "$TAR" ] || fail "export is missing"

IMAGE="$(docker inspect -f '{{.Image}}' paperless 2>/dev/null)" \
  || fail "container is not here to take the image from"
docker run --rm -i --network none --read-only --user "$(id -u):$(id -g)" \
  --entrypoint python3 -v "$TAR":/export.tar:ro "$IMAGE" - /export.tar \
  < "$(dirname "$0")/verify-paperless-backup.py" 2>&1
