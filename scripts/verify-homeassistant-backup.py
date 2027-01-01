"""Checks one day's copies of Home Assistant: the recorder's database and the config tar.

The database must be whole and hold states up to shortly before the copy was made, so a
recorder that stopped writing is found too. The tar must unpack to its end and hold the
configuration and the stored users and integrations. Prints why it failed, never a name
or a count: the weekly run's log is public.
"""

import gzip
import json
import os
import sqlite3
import sys
import tarfile

# Something in the house changes every minute; six hours leaves room for a long restart.
MAX_LAG_SECONDS = 6 * 3600
JSON_FILES = (".storage/auth", ".storage/core.config_entries")


def fail(why: str) -> None:
    sys.exit(f"FAIL: Home Assistant {why}")


def check_recorder(path: str) -> None:
    # immutable: the folder is read-only, and nothing else has the copy open.
    db = sqlite3.connect(f"file:{path}?mode=ro&immutable=1", uri=True)
    if db.execute("PRAGMA integrity_check(1)").fetchone()[0] != "ok":
        fail("recorder copy's integrity check is not ok")
    newest = db.execute("SELECT max(last_updated_ts) FROM states").fetchone()[0]
    if newest is None:
        fail("recorder copy holds no state")
    if os.path.getmtime(path) - newest > MAX_LAG_SECONDS:
        fail("recorder copy's newest state is over six hours older than the copy")


def check_config(path: str) -> None:
    missing = {"configuration.yaml", *JSON_FILES}
    with gzip.open(path) as unpacked, tarfile.open(fileobj=unpacked) as tar:
        for member in tar:
            name = member.name.removeprefix("./")
            if name not in missing or not member.isfile() or not member.size:
                continue
            if name in JSON_FILES and not json.load(tar.extractfile(member)).get("data"):
                continue
            missing.remove(name)
        # tarfile stops at the tar's own end mark; only gzip's checksum after it
        # shows a file cut short or changed.
        while unpacked.read(1 << 20):
            pass
    if missing:
        fail("config copy lacks its configuration, users or integrations")


if __name__ == "__main__":
    for check, path, what in (
        (check_recorder, sys.argv[1], "recorder copy"),
        (check_config, sys.argv[2], "config copy"),
    ):
        try:
            check(path)
        except Exception:
            fail(f"{what} is unreadable")
    print("Home Assistant: recorder whole and fresh, config, users and integrations present")
