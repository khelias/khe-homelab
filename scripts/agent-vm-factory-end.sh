#!/usr/bin/env bash
# After every factory run, also one that was killed (khe-factory.service, ExecStopPost): gives
# back the card a dead run left running and writes the night's result on the factory's own card,
# where the morning list reads it. Installed as /usr/local/lib/khe/factory-end by
# setup-agent-vm.sh.
set -uo pipefail
WORKSPACE="${KHE_WORKSPACE:-/home/factory/khe}"
STATE="$WORKSPACE/.claude/state"
PAUSE="${KHE_RETRY_PAUSE:-20}"
# A start that `factory-start more` refused: nothing ran, so there is nothing to tell.
[ "${SERVICE_RESULT:-}" != exec-condition ] || exit 0
# A dropped network is a likely reason for the run's death, so each call is tried again.
cards() {
  local try
  for try in 1 2 3; do
    python3 "$WORKSPACE/scripts/cards.py" "$@" && return
    [ "$try" = 3 ] || sleep "$PAUSE"
  done
  return 1
}
seis() { gh issue view "$1" -R khelias/khe-meta --json body -q .body | sed -n '/<!-- seis -->/,$p'; }

taken="$(head -c 20 "$STATE/factory-card" 2>/dev/null | tr -dc '0-9')"
said="$(head -n 1 "$STATE/factory-result" 2>/dev/null | head -c 400)"
cost="$(jq -r '.total_cost_usd // empty | . * 100 | round / 100' "$STATE/factory-run.json" 2>/dev/null)"

[ -n "$said" ] || said="Katkes (${SERVICE_RESULT:-teadmata})${taken:+, kaart $taken}."
if [ -n "$taken" ]; then
  if ! running="$(cards running)"; then
    said="$said Kaardi $taken seis jäi kontrollimata."
  elif grep -q "^#$taken\b.*agent-vm" <<<"$running"; then
    # The session's own reason says more than this one.
    seis "$taken" | grep -q '^Tehas:' ||
      cards note "$taken" "Tehas: öine töö katkes, kaart on tagasi järjekorras."
    cards stop "$taken" || said="$said Kaart $taken jäi märgitud töös olevaks."
  fi
fi

printf 'Tehas %s: %s%s\n' "$(TZ=Europe/Tallinn date +%F)" "$said" "${cost:+ Kulu $cost \$.}" |
  tee -a "$STATE/factory.log"

# The card tells the whole night in one line: `note` replaces what an earlier run wrote there.
night="$(TZ=Europe/Tallinn date -d '12 hours ago' +%F)"
[ "$(head -n 1 "$STATE/factory-night" 2>/dev/null)" = "$night" ] || printf '%s\n' "$night" > "$STATE/factory-night"
# A session that was killed told no cost: it counts as the most it may spend (the unit).
[ -n "$cost" ] || [ ! -e "$STATE/factory-run.json" ] || cost='10?'
printf '%s\t%s\n' "${cost:-0}" "${said//$'\t'/ }" >> "$STATE/factory-night"
cards note "${FACTORY_CARD:?}" "$(LC_ALL=C awk -F'\t' '
  NR == 1 { line = "Tehas " $1 ":"; next }
  { line = line " " $2; cost += $1 }
  $1 ~ /[?]/ { most = "kuni " }
  END { printf "%s Kulu kokku %s%.2f $.", line, most, cost }' "$STATE/factory-night")"
