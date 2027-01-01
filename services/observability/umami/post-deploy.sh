#!/usr/bin/env bash
# Run by deploy-stacks.sh after up -d: takes Umami's well-known first password
# away and makes the sites of sites.json. Both are left alone once done. The
# containers start again to run the mounted scripts that this deploy brought.
set -euo pipefail
cd "$(dirname "$0")"
if [ -n "$(find app -type f -newermt "$(docker inspect -f '{{.State.StartedAt}}' umami)")" ]; then
  docker restart umami >/dev/null
fi
for _ in $(seq 40); do
  if docker exec umami curl -fsS -o /dev/null --max-time 4 http://127.0.0.1:3000/api/heartbeat 2>/dev/null; then
    docker exec -i -e SITES="$(cat sites.json)" umami node --input-type=module - < setup.mjs
    docker restart umami-daily >/dev/null
    exit
  fi
  sleep 3
done
echo "umami did not start" >&2
exit 1
