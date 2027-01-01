#!/usr/bin/env bash
# Tests the deploy step of .github/workflows/deploy.yml with a stub
# deploy-stacks.sh in a temporary checkout: which runs move the marker that
# the next `changed` deploy counts from.
#
#   scripts/deploy-marker-test.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
failures=0

fail() {
  echo "FAIL: $*" >&2
  failures=$((failures + 1))
}

vm="$tmp/homelab"
step="$tmp/step.sh"
# The step's own script, with its indentation taken off and its checkout moved.
# macOS' bash 3.2 calls an empty array unbound, so its use is spelled out.
# shellcheck disable=SC2016 # matched as written
awk '/^      - name: / { on = ($0 ~ /Deploy from VM checkout/); body = 0; next }
  on && /^        run: \|/ { body = 1; next }
  on && body { sub(/^          /, ""); print }' "$here/../.github/workflows/deploy.yml" |
  sed -e "s|/home/khe/homelab|$vm|" -e 's/"${flags\[@\]}"/${flags[@]+&}/' > "$step"
if ! grep -qF "cd $vm" "$step" || ! grep -q deploy-stacks "$step"; then
  echo "the deploy step was not found in deploy.yml" >&2
  exit 1
fi

git_q() { git -c user.name=test -c user.email=test -c core.hooksPath=/dev/null "$@" >/dev/null 2>&1; }
git_q init -b main "$tmp/origin"
mkdir "$tmp/origin/scripts"
# shellcheck disable=SC2016 # expands when the stub runs
printf '#!/bin/sh\necho "$*" >> "$CALLS"\nexit "${DEPLOY_EXIT:-0}"\n' > "$tmp/origin/scripts/deploy-stacks.sh"
chmod +x "$tmp/origin/scripts/deploy-stacks.sh"
git_q -C "$tmp/origin" add .
git_q -C "$tmp/origin" commit -m first
git_q clone "$tmp/origin" "$vm"
first="$(git -C "$vm" rev-parse HEAD)"
git_q -C "$tmp/origin" commit --allow-empty -m second
second="$(git -C "$tmp/origin" rev-parse HEAD)"
marker="$vm/.deploy/last-successful-sha"
export CALLS="$tmp/calls"

# deploy <marker before> [NAME=value...]
deploy() {
  mkdir -p "$vm/.deploy"
  if [ -n "$1" ]; then echo "$1" > "$marker"; else rm -f "$marker"; fi
  shift
  : > "$CALLS"
  env MODE=changed STACK= FORCE_RECREATE=false DRY_RUN=false "$@" bash "$step" >/dev/null 2>&1
}
marker_is() { [ "$(cat "$marker" 2>/dev/null)" = "$1" ] || fail "$2"; }

deploy "$first" STACK=services/core/adguard FORCE_RECREATE=true || fail "one stack: the step failed"
[ "$(cat "$CALLS")" = "stack services/core/adguard --force-recreate" ] || fail "one stack: $(cat "$CALLS")"
marker_is "$first" "one named stack moved the marker past the other stacks' changes"

deploy "" STACK=services/core/adguard || fail "one stack, no marker: the step failed"
[ ! -e "$marker" ] || fail "one named stack made a first marker"

deploy "$first" || fail "changed: the step failed"
[ "$(cat "$CALLS")" = "changed $first $second" ] || fail "changed: $(cat "$CALLS")"
marker_is "$second" "a deploy of the changed stacks left the marker behind"

deploy "$first" MODE=all || fail "all: the step failed"
marker_is "$second" "a deploy of all stacks left the marker behind"

# A push has no inputs, so every one of them is empty.
deploy "$first" MODE= FORCE_RECREATE= DRY_RUN= || fail "push: the step failed"
marker_is "$second" "a push left the marker behind"

deploy "$first" DRY_RUN=true || fail "dry run: the step failed"
marker_is "$first" "a dry run moved the marker"

if deploy "$first" DEPLOY_EXIT=1; then fail "a failed deploy passed"; fi
marker_is "$first" "a failed deploy moved the marker"

if [ "$failures" -ne 0 ]; then
  echo "deploy-marker-test: $failures failed" >&2
  exit 1
fi
echo "deploy-marker-test: ok"
