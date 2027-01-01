#!/usr/bin/env bash
# Makes .env on the first deploy, as services/apps/paperless/pre-deploy.sh does:
# random values that only have to stay the same. The log is public and shows none.
set -euo pipefail

cd "$(dirname "$0")"
[ ! -e .env ] || exit 0

umask 077
new="$(mktemp .env.XXXXXX)"
trap 'rm -f "$new"' EXIT
for name in POSTGRES_PASSWORD APP_SECRET TWO_FACTOR_ENCRYPTION_KEY UMAMI_ADMIN_PASSWORD; do
  value="$(openssl rand -hex 32)"
  printf '%s=%s\n' "$name" "$value"
done > "$new"
mv "$new" .env
echo "made .env"
