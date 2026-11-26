#!/usr/bin/env bash
# Run by deploy-stacks.sh after up -d: Alertmanager rereads its config only
# at start or on a reload.
set -euo pipefail
# A container the deploy just recreated may not listen yet.
for _ in 1 2 3 4 5 6 7 8 9 10; do
  docker exec alertmanager wget -q -O /dev/null --post-data= http://localhost:9093/-/reload && exit 0
  sleep 3
done
echo "alertmanager did not accept a reload" >&2
exit 1
