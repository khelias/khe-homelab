"""Runs verify-paperless-backup.py on small made-up exports: python3 <this file>."""

import hashlib
import io
import json
import pathlib
import subprocess
import sys
import tarfile
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).with_name("verify-paperless-backup.py")
FILES = {
    "originals/a.pdf": b"original",
    "archive/a.pdf": b"archive",
    "thumbnails/a.webp": b"thumb",
}


def manifest():
    sha = {name: hashlib.sha256(data).hexdigest() for name, data in FILES.items()}
    return [
        {"model": "auth.user", "pk": 1, "fields": {"username": "a"}},
        {
            "model": "documents.document",
            "pk": 1,
            "fields": {
                "checksum": sha["originals/a.pdf"],
                "archive_checksum": sha["archive/a.pdf"],
            },
            "__exported_file_name__": "originals/a.pdf",
            "__exported_archive_name__": "archive/a.pdf",
            "__exported_thumbnail_name__": "thumbnails/a.webp",
        },
    ]


class VerifyTest(unittest.TestCase):
    def verify(self, records, files, cut=0):
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp, "export.tar")
            with tarfile.open(path, "w") as tar:
                for name, data in files.items():
                    self.add(tar, name, data)
                if records is not None:
                    self.add(tar, "manifest.json", json.dumps(records).encode())
            if cut:
                path.write_bytes(path.read_bytes()[:cut])
            run = subprocess.run(
                [sys.executable, SCRIPT, path], capture_output=True, text=True
            )
            return run.returncode, run.stdout + run.stderr

    @staticmethod
    def add(tar, name, data):
        info = tarfile.TarInfo("./" + name)
        info.size = len(data)
        tar.addfile(info, io.BytesIO(data))

    def refused(self, why, *args, **kwargs):
        code, output = self.verify(*args, **kwargs)
        self.assertEqual(code, 1, output)
        self.assertIn(why, output)
        self.assertNotIn("a.pdf", output)

    def test_whole_export_passes(self):
        code, output = self.verify(manifest(), FILES)
        self.assertEqual(code, 0, output)

    def test_no_documents_yet_passes(self):
        code, output = self.verify(manifest()[:1], {})
        self.assertEqual(code, 0, output)

    def test_changed_file(self):
        for name in ("originals/a.pdf", "archive/a.pdf"):
            self.refused("differs", manifest(), {**FILES, name: b"other"})

    def test_missing_file(self):
        for name in FILES:
            files = {key: data for key, data in FILES.items() if key != name}
            self.refused("lacks", manifest(), files)

    def test_no_manifest_or_user(self):
        self.refused("no manifest", None, FILES)
        self.refused("no user", manifest()[1:], FILES)

    def test_cut_short(self):
        self.refused("FAIL", manifest(), FILES, cut=700)
        self.refused("FAIL", manifest(), {"originals/a.pdf": b"x" * 9000}, cut=5000)


if __name__ == "__main__":
    unittest.main()
