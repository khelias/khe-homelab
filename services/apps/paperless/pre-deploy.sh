#!/usr/bin/env bash
# Makes .env on the first deploy. Both values are random and only have to stay
# the same, so nobody types or sees them; the deploy's log is public, and this
# prints neither. An .env that is there is left alone.
set -euo pipefail

cd "$(dirname "$0")"
[ ! -e .env ] || exit 0

umask 077
new="$(mktemp .env.XXXXXX)"
trap 'rm -f "$new"' EXIT
secret="$(openssl rand -hex 48)"
password="$(openssl rand -hex 24)"
printf 'PAPERLESS_SECRET_KEY=%s\nPAPERLESS_ADMIN_PASSWORD=%s\n' "$secret" "$password" > "$new"
mv "$new" .env
echo "made .env"
