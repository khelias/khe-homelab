#!/usr/bin/env bash
# Tests what the web servers' own nginx configs tell a browser to keep: an error
# answer is never kept, and a page is asked again on every visit, with its
# security headers. Each config runs in a local nginx on temporary files, a few
# kilobytes left for the system to clear.
#
#   scripts/nginx-cache-test.sh
#
# Without nginx on the PATH it says so and passes; in CI it fails.
set -euo pipefail

if ! command -v nginx >/dev/null; then
  echo "nginx-cache-test: nginx is not installed, nothing tested" >&2
  [ -z "${CI:-}" ] || exit 1
  exit 0
fi

here="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
pid=''
stop() {
  [ -n "$pid" ] || return 0
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  pid=''
}
trap stop EXIT
failures=0
port=$((20000 + RANDOM % 20000))
stub=$((port + 1))

# Runs the config $1 on $tmp's files.
serve() {
  local dir="$here/${1%/*}" run="$tmp/run/$1"
  stop
  mkdir -p "$run/logs" "$run/etc"
  # The header files, under the names their compose file mounts them at.
  while read -r from to; do
    cp "$dir/$from" "$run/etc/$to"
  done < <(sed -n 's#^ *- \./\([^:]*\):/etc/nginx/\([^/:]*headers\.conf\):ro$#\1 \2#p' "$dir/docker-compose.yml")
  sed -e "s#listen 80;#listen 127.0.0.1:$port;#" \
    -e "s#/etc/nginx/#$run/etc/#g" \
    -e "s#/var/log/nginx/#$run/logs/#g" \
    -e "s#/usr/share/nginx/html#$tmp/html#g" \
    -e "s#root /srv/#root $tmp/srv/#" \
    -e "s#alias /srv/#alias $tmp/srv/#" \
    -e "s#http://immich-server:2283#http://127.0.0.1:$stub#" \
    "$here/$1" > "$run/site.conf"
  # The stand-in for Immich: an id's first digits are the status it answers.
  cat > "$run/nginx.conf" <<CONF
daemon off;
pid $run/nginx.pid;
error_log $run/logs/error.log;
events {}
http {
  types { text/html html; text/css css; text/javascript js; }
  client_body_temp_path $run/t1; proxy_temp_path $run/t2; fastcgi_temp_path $run/t3;
  uwsgi_temp_path $run/t4; scgi_temp_path $run/t5;
  access_log off;
  include $run/site.conf;
  server {
    listen 127.0.0.1:$stub;
    location ~ ^/api/assets/404 { return 404; }
    location ~ ^/api/assets/502 { return 502; }
    location / { return 200 "x"; }
  }
}
CONF
  nginx -p "$run/" -c "$run/nginx.conf" -e "$run/logs/start.log" &
  pid=$!
  for _ in $(seq 50); do
    if curl -s -o /dev/null "http://127.0.0.1:$port/healthz"; then return; fi
    sleep 0.1
  done
  echo "FAIL: nginx did not start on $1" >&2
  cat "$run/logs/"*.log >&2
  exit 1
}

# <path> <status> <the Cache-Control expected, "-" for none> [curl argument...]
expect() {
  local path="$1" status="$2" cache="$3" answer got
  shift 3
  answer="$(curl -s -D - -o /dev/null "$@" "http://127.0.0.1:$port$path" | tr -d '\r')"
  got="$(sed -n 's/^HTTP[^ ]* \([0-9]*\).*/\1/p' <<< "$answer") $(sed -n 's/^Cache-Control: //p' <<< "$answer" | paste -sd '|' -)"
  if [ "$got" != "$status ${cache/#-/}" ]; then
    echo "FAIL: $path: '$got', expected '$status ${cache/#-/}'" >&2
    failures=$((failures + 1))
  fi
  if ! grep -q '^X-Content-Type-Options: nosniff$' <<< "$answer"; then
    echo "FAIL: $path: no security headers" >&2
    failures=$((failures + 1))
  fi
}

page() { mkdir -p "$(dirname "$1")" && echo x > "$1"; }
id=00000-0000-4000-8000-000000000000
year="private, max-age=31536000, immutable"

page "$tmp/html/index.html"
page "$tmp/html/assets/app.js"
page "$tmp/srv/audio/a.m4a"

serve services/media/immich/swipe.nginx.conf
for what in thumbnail original video/playback; do
  expect "/api/assets/200$id/$what" 200 "private, max-age=86400"
  expect "/api/assets/404$id/$what" 404 "private, no-store"
  expect "/api/assets/502$id/$what" 502 "private, no-store"
done
expect /api/albums 200 "private, no-store"
expect / 200 "no-cache"

serve services/apps/stories/nginx.conf
expect /assets/app.js 200 "$year"
expect /assets/gone.js 404 "private, no-cache"
expect /audio/a.m4a 200 "$year"
expect /audio/a.m4a 206 "$year" -r 0-0
expect /audio/gone.m4a 404 "private, no-cache"
expect / 200 "no-cache"

serve services/apps/trips/nginx.conf
expect /assets/app.js 200 "$year"
expect /assets/gone.js 404 "private, no-cache"
expect / 200 "no-cache"

for file in index.html 404.html architecture/index.html site.js; do page "$tmp/srv/sites/current/khe/$file"; done
for file in index.html data.json app.js baked/a/geo.bin; do page "$tmp/srv/demo/ha/demo/$file"; done
serve services/apps/landing/nginx.conf
for path in / /architecture/ /ha/demo/ /ha/demo/data.json; do expect "$path" 200 "private, no-cache"; done
for path in /gone /ha/demo/gone; do expect "$path" 404 "private, no-cache"; done
expect /architecture 301 "private, no-cache"
expect /site.js 200 "max-age=2592000|public"
expect /ha/demo/app.js 200 "max-age=2592000|public"
expect /ha/demo/baked/a/geo.bin 200 "public, max-age=31536000, immutable"

for file in index.html 404.html privacy/index.html assets/rooms.js box.webp; do page "$tmp/srv/sites/current/games/$file"; done
serve services/apps/games/nginx.conf
for path in / /privacy/; do expect "$path" 200 "private, no-cache"; done
for path in /gone /assets/gone.js; do expect "$path" 404 "private, no-cache"; done
# The launcher's pictures and scripts name no time, so Cloudflare's own holds.
for path in /assets/rooms.js /box.webp; do expect "$path" 200 -; done

[ "$failures" -eq 0 ] || exit 1
echo "nginx-cache-test: all passed"
