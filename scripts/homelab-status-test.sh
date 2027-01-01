#!/usr/bin/env bash
# Tests the certificate part of scripts/homelab-status.sh with a stub curl that
# prints what curl's %{certs} does: the chain, the home certificate first.
#
#   scripts/homelab-status-test.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
failures=0
mkdir "$tmp/bin"
# shellcheck disable=SC2016 # expands when the stub runs
printf '#!/bin/sh\ncat "$T/certs"\n' > "$tmp/bin/curl"
chmod +x "$tmp/bin/curl"
# macOS's date does not read a date as Debian's does.
if ! date -d '@0' >/dev/null 2>&1; then
  cat > "$tmp/bin/date" <<'DATE'
#!/usr/bin/env python3
import calendar, os, sys, time
if sys.argv[1] != "-d":
    os.execv("/bin/date", ["date", *sys.argv[1:]])
print(calendar.timegm(time.strptime(sys.argv[2], "%b %d %H:%M:%S %Y GMT")))
DATE
  chmod +x "$tmp/bin/date"
fi

# <seconds from now>, as curl writes a date
at() { python3 -c 'import sys, time; print(time.strftime("%b %d %H:%M:%S %Y GMT", time.gmtime(time.time() + int(sys.argv[1]))))' "$1"; }

# <what it shows> <the line it must print>
expect() {
  local out
  out="$(T="$tmp" PATH="$tmp/bin:$PATH" HOMELAB_STATUS_ONLY=certificate bash "$here/homelab-status.sh" 2>&1)" || true
  if ! grep -qF -- "$2" <<< "$out"; then
    echo "FAIL: $1: '$2' is not in:" >&2
    echo "$out" >&2
    failures=$((failures + 1))
  fi
}

days() {
  printf 'Subject:CN = *.khe.ee\nExpire date:%s\nSubject:CN = YE1\nExpire date:%s\n' \
    "$(at $(($1 * 86400 + 60)))" "$(at 90000000)" > "$tmp/certs"
}

days 69
expect "a fresh certificate" "  OK    Certificate: the home names' certificate ends in 69 d"
days 25
expect "the last day before the warning" "  OK    Certificate: the home names' certificate ends in 25 d"
days 24
expect "a renewal that failed" "  WARN  Certificate: the home names' certificate ends in 24 d ("
days -1
expect "an ended certificate" "  WARN  Certificate: the home names' certificate has ended ("
: > "$tmp/certs"
expect "no answer" "  WARN  Certificate: its end date could not be read from NPM"

[ "$failures" -eq 0 ] || exit 1
echo "homelab-status-test: all passed"
