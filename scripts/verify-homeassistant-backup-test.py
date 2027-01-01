"""Runs verify-homeassistant-backup.py on small made-up copies: python3 <this file>."""

import contextlib
import io
import json
import os
import pathlib
import sqlite3
import subprocess
import sys
import tarfile
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).with_name("verify-homeassistant-backup.py")
MADE = 1_800_000_000
CONFIG = {
    "configuration.yaml": b"default_config:\n",
    ".storage/auth": json.dumps({"data": {"users": [{}]}}).encode(),
    ".storage/core.config_entries": json.dumps({"data": {"entries": [{}]}}).encode(),
}


class VerifyTest(unittest.TestCase):
    def verify(self, newest=MADE - 60, config=CONFIG, damage=None, cut=0):
        """newest: the last state's time, None for an empty table; damage: a position to overwrite."""
        with tempfile.TemporaryDirectory() as tmp:
            recorder, archive = pathlib.Path(tmp, "r.db"), pathlib.Path(tmp, "c.tar.gz")
            # As backup.sh's copy: made by the backup API of a WAL database, so it keeps
            # the WAL mark and, in a read-only folder, opens only as immutable.
            live = pathlib.Path(tmp, "live.db")
            with contextlib.closing(sqlite3.connect(live)) as db, db:
                db.execute("PRAGMA journal_mode = WAL")
                db.execute("CREATE TABLE states (last_updated_ts FLOAT, state TEXT)")
                db.execute("CREATE INDEX ix ON states (last_updated_ts)")
                if newest is not None:
                    rows = ((newest - n, "x" * 200) for n in range(500))
                    db.executemany("INSERT INTO states VALUES (?, ?)", rows)
            with contextlib.closing(sqlite3.connect(live)) as db, contextlib.closing(sqlite3.connect(recorder)) as copy:
                db.backup(copy)
            if damage is not None:
                data = bytearray(recorder.read_bytes())
                data[damage : damage + 4096] = b"\xff" * 4096
                recorder.write_bytes(data)
            os.utime(recorder, (MADE, MADE))
            with tarfile.open(archive, "w:gz") as tar:
                for name, data in config.items():
                    info = tarfile.TarInfo("./" + name)
                    info.size = len(data)
                    tar.addfile(info, io.BytesIO(data))
            if cut:
                archive.write_bytes(archive.read_bytes()[:-cut])
            os.chmod(tmp, 0o500)
            run = subprocess.run(
                [sys.executable, SCRIPT, recorder, archive], capture_output=True, text=True
            )
            os.chmod(tmp, 0o700)
            return run.returncode, run.stdout + run.stderr

    def refused(self, why, **copies):
        code, out = self.verify(**copies)
        self.assertEqual((code, out.strip()), (1, f"FAIL: Home Assistant {why}"))

    def test_good_copies_pass(self):
        code, out = self.verify()
        self.assertEqual(code, 0, out)

    def test_a_recorder_that_stopped_before_the_copy(self):
        self.refused(
            "recorder copy's newest state is over six hours older than the copy",
            newest=MADE - 7 * 3600,
        )

    def test_no_states(self):
        self.refused("recorder copy holds no state", newest=None)

    def test_a_damaged_page(self):
        code, out = self.verify(damage=3 * 4096)
        self.assertEqual(code, 1)
        self.assertRegex(out, "integrity check is not ok|recorder copy is unreadable")

    def test_not_a_database(self):
        self.refused("recorder copy is unreadable", damage=0)

    def test_a_config_tar_cut_short(self):
        for cut in (4, 20, 200):
            with self.subTest(cut):
                self.refused("config copy is unreadable", cut=cut)

    def test_a_config_without_its_parts(self):
        why = "config copy lacks its configuration, users or integrations"
        for name in CONFIG:
            with self.subTest(name):
                self.refused(why, config={k: v for k, v in CONFIG.items() if k != name})
        self.refused(why, config={**CONFIG, ".storage/auth": b'{"data": {}}'})


if __name__ == "__main__":
    unittest.main()
