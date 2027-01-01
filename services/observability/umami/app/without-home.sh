#!/bin/sh
# Starts Umami so that it leaves out the house's own openings: they come from the
# address this server has too. Umami reads IGNORE_IP once, and the provider may
# change the address, so a new one stops it and Docker starts it again with that.
# IPv4 only, since the house has no IPv6. The address is never logged.
home() {
  curl -4 -fsS --max-time 10 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null |
    sed -n 's/^ip=\([0-9][0-9.]*\)$/\1/p'
}

IGNORE_IP="$(home)"
export IGNORE_IP
wait_s=900
if [ -z "$IGNORE_IP" ]; then
  # After a power cut this server is up before the router.
  wait_s=15
  echo "without-home: own address not known yet, home is counted until it is"
fi

while sleep "${HOME_CHECK_S:-$wait_s}"; do
  now="$(home)"
  if [ -n "$now" ] && [ "$now" != "$IGNORE_IP" ]; then
    echo "without-home: own address changed, starting again"
    kill $$
    exit
  fi
done &

exec "$@"
