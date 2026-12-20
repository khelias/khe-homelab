"""Count the media files under one folder of an import area: JPEGs by whether
they have an EXIF block and a Facebook-style name, other images and videos by
extension, and JPEGs per folder at DEPTH levels (default 1), the folders with
at least 300 shown. Run by `docker-vm-agent job-run exif-census DIR=<folder>`;
the area is mounted read-only at /w (W overrides that for a local run)."""

import os
import re
import sys
from collections import Counter

FACEBOOK = re.compile(r"^\d+_\d+_\d+_[a-z]\.jpe?g$", re.I)
JPEG = {".jpg", ".jpeg"}
IMAGE = {".png", ".gif", ".tif", ".tiff", ".bmp", ".psd", ".cr2", ".heic", ".webp"}
VIDEO = {".mp4", ".mov", ".avi", ".mpg", ".mpeg", ".3gp", ".mkv", ".flv", ".wmv", ".m4v", ".mts"}


def has_exif(path: str) -> bool:
    """Walks the JPEG's segment headers up to the image data, reading only
    them: a few hundred bytes a file over NFS instead of a fixed window."""
    with open(path, "rb") as handle:
        if handle.read(2) != b"\xff\xd8":
            return False
        while True:
            head = handle.read(2)
            # Fill bytes: any number of 0xFF may come before a marker.
            while len(head) == 2 and head == b"\xff\xff":
                head = head[1:] + handle.read(1)
            head += handle.read(2)
            if len(head) < 4 or head[0] != 0xFF or head[1] in (0xD9, 0xDA):
                return False
            length = int.from_bytes(head[2:4], "big")
            if length < 2:
                return False
            if head[1] == 0xE1 and handle.read(6) == b"Exif\x00\x00":
                return True
            handle.seek(handle.tell() - (6 if head[1] == 0xE1 else 0) + length - 2)


def main() -> int:
    base = os.environ.get("W", "/w")
    folder = os.environ.get("DIR", "")
    depth_text = os.environ.get("DEPTH", "1")
    if not depth_text.isdigit() or not 1 <= int(depth_text) <= 9:
        print("exif-census: DEPTH must be 1 to 9", file=sys.stderr)
        return 2
    depth = int(depth_text)
    root = os.path.join(base, folder)
    if not folder or os.path.dirname(os.path.normpath(root)) != os.path.normpath(base) or not os.path.isdir(root):
        print(f"exif-census: DIR must be one folder directly under {base}", file=sys.stderr)
        return 2
    counts: Counter = Counter()
    files = 0

    def skipped(error: OSError) -> None:
        counts[("unlistable-folder",)] += 1
        print(f"exif-census: cannot list {error.filename}", file=sys.stderr)

    for path, _, names in os.walk(root, onerror=skipped):
        parts = os.path.relpath(path, root).split(os.sep)
        where = "/".join(parts[:depth])
        for name in names:
            if name.startswith("._"):
                continue
            files += 1
            ext = os.path.splitext(name)[1].lower()
            if ext in JPEG:
                try:
                    exif = "exif" if has_exif(os.path.join(path, name)) else "noexif"
                except OSError:
                    counts[("unreadable",)] += 1
                    continue
                kind = "facebook-name" if FACEBOOK.match(name) else "other-name"
                counts[("jpg", kind, exif)] += 1
                counts[("jpg-folder", where, kind, exif)] += 1
            elif ext in IMAGE:
                counts[("image-nonjpg", ext)] += 1
            elif ext in VIDEO:
                counts[("video", ext)] += 1
            else:
                counts[("other",)] += 1
    for key in sorted(counts, key=lambda k: (-counts[k], k)):
        if key[0] != "jpg-folder" or counts[key] >= 300:
            print(counts[key], *key)
    print("total", files, "files")
    return 0


if __name__ == "__main__":
    sys.exit(main())
