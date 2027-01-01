#!/usr/bin/env bash
# Says on top of the weekly digest that Renovate has stopped: without it no update
# comes, a security fix included, and the digest's empty sections read as good news.
# Renovate edits its Dependency Dashboard several times a day. The issue's own date
# is no proof, since a stranger's comment moves it too.
#
#   scripts/agent-digest-renovate.sh <digest.md>
#
# weekly-digest.yml runs it before the post, so no model decides whether to say it.
# Env: GH_TOKEN, GITHUB_REPOSITORY (owner/name).
set -euo pipefail

LIMIT_DAYS=10
digest="${1:?usage: $0 <digest.md>}"
repo="${GITHUB_REPOSITORY:-khelias/khe-homelab}"

# The days since the last edit, -1 when GitHub's clock is ahead of this one.
days_since_edit() {
  # shellcheck disable=SC2016 # GraphQL's variables, not the shell's
  gh api graphql -F owner="${repo%%/*}" -F name="${repo#*/}" -f query='
    query($owner: String!, $name: String!) {
      repository(owner: $owner, name: $name) {
        issues(first: 20, states: OPEN, filterBy: {createdBy: "renovate[bot]"}) {
          nodes { title createdAt lastEditedAt }
        }
      }
    }' --jq '[.data.repository.issues.nodes[] | select(.title == "Dependency Dashboard")][0]
      | (.lastEditedAt // .createdAt) | (now - fromdateiso8601) / 86400 | floor'
}

# Stays empty when GitHub gives no date in three tries.
days=''
for pause in 0 "${RETRY_SECONDS:-10}" "${RETRY_SECONDS:-60}"; do
  sleep "$pause"
  if days="$(days_since_edit)"; then break; fi
  days=''
done

if [[ "$days" =~ ^-?[0-9]+$ ]] && [ "$days" -lt "$LIMIT_DAYS" ]; then
  echo "Renovate edited its Dashboard $days day(s) ago"
  exit 0
fi

if [[ "$days" =~ ^-?[0-9]+$ ]]; then
  why="Renovate has not touched its Dependency Dashboard for $days days"
else
  why="Renovate's Dependency Dashboard could not be read"
fi
echo "$why"
{
  printf '## Updates may have stopped\n\n'
  printf '%s, so security updates may not be coming. Look at its log at https://developer.mend.io/github/%s.\n\n' "$why" "$repo"
  cat "$digest"
} > "$digest.new"
mv "$digest.new" "$digest"
