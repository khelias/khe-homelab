#!/usr/bin/env bash
# Runs agent-digest-renovate.sh with a stub gh that answers as GitHub does and
# applies the script's own --jq. Needs jq. validate.yml runs it.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
failures=0
mkdir "$tmp/bin"
cat > "$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
echo x >> "$T/asked"
[ "$(wc -l < "$T/asked")" -gt "${BUSY:-0}" ] && [ -s "$T/answer" ] || { echo "gh: HTTP 502" >&2; exit 1; }
while [ "$1" != --jq ]; do shift; done
jq -r "$2" < "$T/answer"
GH
chmod +x "$tmp/bin/gh"

# <title> <days since the last edit>
dashboard() {
  jq -n --arg title "$1" --argjson days "$2" '{data: {repository: {issues: {nodes: [
    {title: "Another issue", createdAt: (now | todateiso8601), lastEditedAt: null},
    {title: $title, createdAt: "2026-01-01T00:00:00Z", lastEditedAt: (now - $days * 86400 - 60 | todateiso8601)}]}}}}' > "$tmp/answer"
}

# <what it shows> <the first line of the digest afterwards> <text it must hold>
expect() {
  printf '## Held updates\n\n- #1\n' > "$tmp/digest.md"
  : > "$tmp/asked"
  T="$tmp" RETRY_SECONDS=0 PATH="$tmp/bin:$PATH" GITHUB_REPOSITORY=khelias/khe-homelab \
    bash "$here/agent-digest-renovate.sh" "$tmp/digest.md" > /dev/null 2>&1 || { echo "FAIL: $1: it failed" >&2; failures=$((failures + 1)); }
  if [ "$(head -n 1 "$tmp/digest.md")" != "$2" ] || ! grep -qF -- "$3" "$tmp/digest.md" || ! grep -qF -- '- #1' "$tmp/digest.md"; then
    echo "FAIL: $1:" >&2
    cat "$tmp/digest.md" >&2
    failures=$((failures + 1))
  fi
}

dashboard "Dependency Dashboard" -1
expect "an edit by a clock ahead of ours" "## Held updates" "- #1"
dashboard "Dependency Dashboard" 9
expect "nine days" "## Held updates" "- #1"
BUSY=2 expect "GitHub answers at the third try" "## Held updates" "- #1"
dashboard "Dependency Dashboard" 10
expect "ten days" "## Updates may have stopped" "for 10 days"
dashboard "Renamed" 0
expect "no dashboard" "## Updates may have stopped" "could not be read"
: > "$tmp/answer"
expect "GitHub does not answer" "## Updates may have stopped" "could not be read"

[ "$failures" -eq 0 ] || exit 1
echo "agent-digest-renovate-test: all passed"
