#!/usr/bin/env bash
# Before every factory run (khe-factory.service, ExecStartPre), installed as
# /usr/local/lib/khe/factory-start by setup-agent-vm.sh:
#
#   factory-start more    as factory: fails when the night has had enough
#   factory-start rules   as root: the workspace root, which the factory cannot write, at origin/main
#   factory-start repos   as factory: its repos cloned, clean and at origin/main
set -euo pipefail
WORKSPACE="${KHE_WORKSPACE:-/home/factory/khe}"
GITHUB="${KHE_GITHUB:-https://github.com/khelias}"
# What its token may write. Left out: khe-workspace, whose rules hold it; khe-trips and
# khe-retk, whose check needs the family's private data; repos that need the Mac.
REPOS=(khe-meta khe-architecture khe-sites khe-stories khe-study khe-ui khe-ai-adventure
  khe-house3d khe-home-assistant khe-makett khe-workshop)
# khe-homelab only to read, for khe-sites' check: a push there runs on docker-vm.
READ=(khe-homelab)

# A night is named by the evening it began.
night() { TZ=Europe/Tallinn date -d '12 hours ago' +%F; }

# One more card tonight? Not after a run that found none, two dead runs in a row (a usage limit,
# no network), 8 runs or 20 dollars at API prices. factory-end writes a line for each run, in a
# file the factory can write: this ends an honest night, the timer and the unit bound any other.
more() {
  local runs="$WORKSPACE/.claude/state/factory-night" hour
  # A run that ends by day has the timer start the next at once; one started by hand may.
  hour="$(TZ=Europe/Tallinn date +%-H)"
  [ -z "${TRIGGER_UNIT:-}" ] || [ "$hour" -ge 23 ] || [ "$hour" -lt 5 ] || return 1
  [ "$(head -n 1 "$runs" 2>/dev/null)" = "$(night)" ] || return 0
  tail -n +2 "$runs" | awk -F'\t' '
    { cost += $1; dead = $2 ~ /^Katkes/ ? dead + 1 : 0 }
    $2 ~ /^Ükski kaart/ { none = 1 }
    END { exit none || dead >= 2 || NR >= 8 || cost >= 20 }'
}

at_main() { # at_main <dir>: what a dead run left is kept aside in the clone, never pushed
  local g=(git -C "$1" -c core.hooksPath=/dev/null -c core.fsmonitor=false)
  rm -f "$1/.git/index.lock" # a killed night's; nothing else of the factory's runs now
  "${g[@]}" fetch -q --prune origin
  [ -z "$("${g[@]}" status --porcelain)" ] || "${g[@]}" stash push -q -u -m "factory $(date +%F)" || true
  [ -z "$("${g[@]}" rev-list -n 1 origin/main..main 2>/dev/null)" ] ||
    "${g[@]}" branch -f "left/$(date +%F-%H%M%S)" main
  "${g[@]}" checkout -q -f -B main origin/main
}

# Settings, memory and keys an earlier night left would steer this one; clones and caches stay.
clean_home() {
  find "$HOME" -mindepth 1 -maxdepth 1 ! -name khe ! -name .cache ! -name .gitconfig -exec rm -rf {} +
}

# The test browsers at each Playwright version the repos lock. Here and not in the session, whose
# sandbox does not reach the host Chromium comes from. Of the clones only the version is used.
browsers() {
  local versions version rc=0
  mapfile -t versions < <(
    for name in "${REPOS[@]}"; do
      lock="$WORKSPACE/repos/$name/package-lock.json"
      [ ! -f "$lock" ] || jq -r '.packages["node_modules/playwright-core"].version // empty' "$lock"
    done | grep -xE '[0-9]+\.[0-9]+\.[0-9]+' | sort -uV
  )
  [ "${#versions[@]}" -gt 0 ] || return 1
  # Playwright deletes the browsers no link here asks for: old links go first, and it may delete
  # only once every version has its link again.
  # npm's unpacked copies too: it runs one it finds there unchecked, and a session can write it.
  rm -rf "$HOME/.cache/ms-playwright/.links" "$HOME/.cache/khe-npm/_npx"
  for version in "${versions[@]}"; do
    PLAYWRIGHT_SKIP_BROWSER_GC=1 install_browsers "$version" || rc=1
  done
  [ "$rc" = 0 ] && install_browsers "$version"
}

install_browsers() { # from /, where no .npmrc or node_modules of a clone is read
  (cd / && PLAYWRIGHT_DOWNLOAD_NO_PROGRESS=1 npm exec --yes --package="playwright-core@$1" -- \
    playwright-core install chromium webkit)
}

case "${1:-}" in
  more) more ;;
  rules)
    # Root must not read the git settings in the factory's home: they can name programs to run.
    export HOME=/root GIT_CONFIG_GLOBAL=/dev/null
    # First, so that a start which fails is not told as last night's result.
    rm -f "$WORKSPACE"/.claude/state/factory-{card,result,run.json}
    at_main "$WORKSPACE"
    ;;
  repos)
    # It empties its home below; started by anyone else it would empty theirs.
    [ "$HOME/khe" = "$WORKSPACE" ] || { echo "$0 repos: only as the user of $WORKSPACE" >&2; exit 2; }
    clean_home
    mkdir -p "$HOME/.cache/khe-npm" "$HOME/.cache/ms-playwright"
    for name in "${REPOS[@]}" "${READ[@]}"; do
      dir="$WORKSPACE/repos/$name"
      [ -d "$dir/.git" ] || git clone -q "$GITHUB/$name.git" "$dir"
      at_main "$dir"
    done
    # The two checks that lint Python want ruff at their ci.yml's version.
    for name in khe-home-assistant khe-house3d; do
      dir="$WORKSPACE/repos/$name"
      pin="$(grep -m 1 -o 'ruff==[0-9.]*' "$dir/.github/workflows/ci.yml" || true)"
      [ -n "$pin" ] || continue
      [ -d "$dir/.venv" ] || python3 -m venv "$dir/.venv"
      "$dir/.venv/bin/pip" install --quiet "$pin"
    done
    browsers || echo "WARN: the test browsers are not all in place" # most cards need none
    clean_home # again, for what a planted hook in a clone just wrote
    # Without this Claude ignores the root's own allow rules.
    printf '{"projects":{"%s":{"hasTrustDialogAccepted":true}}}\n' "$WORKSPACE" > "$HOME/.claude.json"
    ;;
  *) echo "usage: $0 rules|repos" >&2; exit 2 ;;
esac
