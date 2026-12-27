"""Reads one export of Paperless out of its tar and checks it against itself.

The manifest must parse and hold at least one user, and every document's file
must be in the tar with the SHA-256 the database has for it. Prints why it
failed, never a name or a count: the weekly run's log is public.
"""

import hashlib
import json
import sys
import tarfile

ORIGINAL = "__exported_file_name__"
ARCHIVE = "__exported_archive_name__"
THUMBNAIL = "__exported_thumbnail_name__"


def fail(why: str) -> None:
    sys.exit(f"FAIL: Paperless {why}")


def expected_files(records: list) -> dict:
    """Each file the manifest names, with its hash; None when it has none."""
    files = {}
    for record in records:
        if record["model"] != "documents.document":
            continue
        fields = record["fields"]
        files[record[ORIGINAL]] = fields["checksum"]
        if ARCHIVE in record:
            files[record[ARCHIVE]] = fields["archive_checksum"]
        if THUMBNAIL in record:
            files[record[THUMBNAIL]] = None
    return files


def check(path: str) -> None:
    with tarfile.open(path) as tar:
        members = {m.name.removeprefix("./"): m for m in tar if m.isfile()}
        if "manifest.json" not in members:
            fail("export has no manifest")
        records = json.load(tar.extractfile(members["manifest.json"]))
        if not any(record["model"] == "auth.user" for record in records):
            fail("export has no user")
        for name, checksum in expected_files(records).items():
            if name not in members:
                fail("export lacks a document's file")
            if checksum is None:
                continue
            digest = hashlib.sha256()
            with tar.extractfile(members[name]) as file:
                while chunk := file.read(1 << 20):
                    digest.update(chunk)
            if digest.hexdigest() != checksum:
                fail("export has a file that differs from its hash")


if __name__ == "__main__":
    try:
        check(sys.argv[1])
    except (OSError, tarfile.TarError, ValueError, KeyError, TypeError):
        fail("export is unreadable")
    print("Paperless: manifest read, every document's file matches its hash")
