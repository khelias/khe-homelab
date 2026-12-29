#!/usr/bin/env bash
# After every factory run, also one that was killed (khe-factory.service, ExecStopPost): gives
# back the card a dead run left running and writes the night's result on the factory's own card,
# where the morning list reads it. Installed as /usr/local/lib/khe/factory-end by
# setup-agent-vm.sh.
set -uo pipefail
WORKSPACE="${KHE_WORKSPACE:-/home/factory/khe}"
STATE="$WORKSPACE/.claude/state"
PAUSE="${KHE_RETRY_PAUSE:-20}"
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

line="Tehas $(TZ=Europe/Tallinn date +%F): $said${cost:+ Kulu $cost \$.}"
printf '%s\n' "$line" | tee -a "$STATE/factory.log"
cards note "${FACTORY_CARD:?}" "$line"
