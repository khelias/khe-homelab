# shellcheck shell=bash
# Sourced by deploy.sh and deploy-stacks.sh.
# A stack that owns a shared network comes before every stack that joins it
# as external: nginx-proxy-manager owns `proxy`, loki owns `observability`,
# cloudflare-tunnel owns `draft-tunnel`, mosquitto owns `home-internal`, trek owns
# `trek_inner`, immich owns `immich_photos`.
# shellcheck disable=SC2034
DEPLOY_ORDER=(
  "core/nginx-proxy-manager"
  "core/adguard"
  "core/cloudflare-tunnel"
  "core/vaultwarden"
  "observability/loki"
  "observability/prometheus"
  "core/uptime-kuma"
  "core/homepage"
  "core/autoheal"
  "media/immich"
  "home/mosquitto"
  "home/matter-server"
  "home/homeassistant"
  "home/pai"
  "apps/landing"
  "apps/games"
  "apps/pages"
  "apps/stories"
  "apps/workshop"
  "apps/trek"
  "apps/trips"
  "apps/paperless"
  "observability/alertmanager"
  "observability/grafana"
  "observability/alloy"
  "observability/umami"
)
