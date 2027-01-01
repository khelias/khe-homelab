#!/bin/sh
# Once a day: deletes what is older than the privacy pages promise, and logs how
# many openings came in, which a Loki alert reads.
while :; do
  if psql -v ON_ERROR_STOP=1 -qf /umami/prune.sql; then
    echo "umami-daily: old visits deleted"
  else
    echo "umami-daily: deleting failed"
  fi
  echo "umami-daily: openings in a day: $(psql -Atc "SELECT count(*) FROM website_event WHERE created_at > now() - interval '1 day'")"
  sleep 86400 &
  wait $!
done
