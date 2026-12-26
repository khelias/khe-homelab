#!/usr/bin/env python3
"""A week's row of who opened and played Over the Edge on khe.ee, from the web server's log in Loki.

    GRAFANA_URL=http://<grafana> python3 scripts/players.py --csv <players.csv>

Reads Loki through Grafana with the Viewer token of scripts/mcp-grafana.sh
(~/.config/khe/grafana-token, or GRAFANA_TOKEN_FILE). Only counts are written.
A visitor is one address (an IPv6 one cut to its /64) with one browser, so
"came back" is a lower bound: phones change address.
"""
import argparse
import csv
import datetime as dt
import json
import os
import pathlib
import re
import sys
import urllib.parse
import urllib.request

WEEK = dt.timedelta(days=7)
KEPT = dt.timedelta(days=30)  # Loki's retention
QUERY = '{container_name="landing"} |~ "GET /workshop/((en/)?over-the-edge/|step/)"'
PAGE = 5000
# The people panel's filter (Grafana "KHE visitors"): bots that name themselves.
BOTS = re.compile(r"(?i)(bot|crawl|spider|curl|python|wget|scan|headless|monitor|kuma|preview|facebookexternal|http-client|okhttp|axios|undici)")
LINE = re.compile(r'^\S+ - \S+ \[[^\]]*\] "GET (?P<url>\S+) [^"]*" (?P<status>\d+) \d+ "[^"]*" "(?P<ua>[^"]*)" "[^"]*" "(?P<mode>[^"]*)" "(?P<net>[^"]*)"')
FIELDS = ("date", "opened", "opened_yt", "opened_tt", "opened_ig", "started", "first_tower", "came_back")


def count(lines, now):
    """The counts of the week before `now`, from (time, log line) pairs of the last 30 days."""
    opened, channels, towers = set(), {"yt": set(), "tt": set(), "ig": set()}, set()
    starts = {}  # visitor -> the days it started on
    for when, line in lines:
        found = LINE.match(line)
        if not found or found["status"] not in ("200", "304") or found["net"] == "-" or BOTS.search(found["ua"]):
            continue
        url = urllib.parse.urlsplit(found["url"])
        who = (found["net"], found["ua"])
        this_week = when > now - WEEK
        if url.path == "/workshop/step/start.txt":
            starts.setdefault(who, []).append(when)
        elif url.path == "/workshop/step/first.txt":
            if this_week:
                towers.add(who)
        elif found["mode"] == "navigate" and this_week and url.path in ("/workshop/over-the-edge/", "/workshop/en/over-the-edge/"):
            opened.add(who)
            for channel in urllib.parse.parse_qs(url.query).get("v", []):
                if channel in channels:
                    channels[channel].add(who)
    started = {who for who, times in starts.items() if any(t > now - WEEK for t in times)}
    came_back = sum(1 for who in started if len({t.date() for t in starts[who]}) > 1)
    return {"date": now.date().isoformat(), "opened": len(opened), **{f"opened_{key}": len(value) for key, value in channels.items()},
            "started": len(started), "first_tower": len(towers), "came_back": came_back}


def fetch(base, token, start, end):
    """Every matching line between two times, oldest first, a page at a time."""
    since = int(start.timestamp() * 1e9)
    until = int(end.timestamp() * 1e9)
    seen = set()
    while True:
        query = urllib.parse.urlencode({"query": QUERY, "start": since, "end": until, "limit": PAGE, "direction": "forward"})
        request = urllib.request.Request(f"{base.rstrip('/')}/api/datasources/proxy/uid/loki/loki/api/v1/query_range?{query}",
                                         headers={"Authorization": f"Bearer {token}"})
        with urllib.request.urlopen(request, timeout=60) as response:
            streams = json.load(response)["data"]["result"]
        page = sorted((int(at), line) for stream in streams for at, line in stream["values"])
        new = [entry for entry in page if entry not in seen]
        for at, line in new:
            yield dt.datetime.fromtimestamp(at / 1e9, dt.timezone.utc), line
        if len(page) < PAGE:
            return
        if not new:
            sys.exit("players: more lines in one instant than a page holds")
        since = page[-1][0]
        seen = {entry for entry in page if entry[0] == since}


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--csv", type=pathlib.Path, required=True)
    args = parser.parse_args()
    base = os.environ.get("GRAFANA_URL") or sys.exit("players: set GRAFANA_URL")
    token_file = pathlib.Path(os.environ.get("GRAFANA_TOKEN_FILE") or pathlib.Path.home() / ".config/khe/grafana-token")
    now = dt.datetime.now(dt.timezone.utc)
    row = count(fetch(base, token_file.read_text().strip(), now - KEPT, now), now)
    fresh = not args.csv.exists()
    args.csv.parent.mkdir(parents=True, exist_ok=True)
    with args.csv.open("a", newline="") as handle:
        writer = csv.DictWriter(handle, FIELDS, lineterminator="\n")
        if fresh:
            writer.writeheader()
        writer.writerow(row)
    print(" ".join(f"{key}={row[key]}" for key in FIELDS))


if __name__ == "__main__":
    main()
