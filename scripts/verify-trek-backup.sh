#!/usr/bin/env bash
# Checks one day's TREK backup: the DB copy opens, its integrity is ok, it has
# a user and a trip, and the key in the data tar opens every stored second
# factor, without which nobody could sign in after a restore. backup.sh runs
# it on the copy it has just made, restore-verify.sh weekly on the offsite one:
#
#   verify-trek-backup.sh /srv/backups/<date>
#
# Prints why it failed, never counts or an error's text; the weekly run, whose
# log is public, drops the reason.
set -euo pipefail

DIR="${1:?usage: $0 <backup dir>}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() {
  echo "FAIL: TREK $1"
  exit 1
}

gunzip -c "$DIR/trek-db.sqlite3.gz" > "$WORK/travel.db" 2>/dev/null \
  || fail "DB copy is missing or does not unpack"
tar xzf "$DIR/trek-data.tar.gz" -C "$WORK" ./.encryption_key 2>/dev/null \
  || fail "data tar has no key file"

# The image TREK runs, already local, has the SQLite module. It runs as the
# caller, who owns the unpacked key (mode 600). The key derivation is TREK's
# own (mfaCrypto); AES-GCM refuses a wrong key.
IMAGE="$(docker inspect -f '{{.Image}}' trek 2>/dev/null)" \
  || fail "container is not here to take the image from"
WHY="$(docker run --rm --network none --read-only --user "$(id -u):$(id -g)" \
  --entrypoint node -v "$WORK":/verify:ro "$IMAGE" -e '
const fs = require("fs"), crypto = require("crypto");
let why = "DB copy is unreadable";
const must = (ok) => { if (!ok) throw new Error(why); };
try {
  const db = new (require("better-sqlite3"))("/verify/travel.db", { readonly: true });
  why = "DB integrity check is not ok";
  must(db.pragma("integrity_check", { simple: true }) === "ok");
  why = "DB has no user or no trip";
  for (const table of ["users", "trips"]) must(db.prepare("SELECT 1 FROM " + table + " LIMIT 1").get());
  why = "DB has no second factor to open";
  const secrets = db.prepare("SELECT mfa_secret FROM users WHERE mfa_enabled = 1").pluck().all();
  must(secrets.length);
  why = "key file does not open a stored second factor";
  const appKey = fs.readFileSync("/verify/.encryption_key", "utf8").trim();
  const key = crypto.createHash("sha256").update(appKey + ":mfa:v1").digest();
  for (const secret of secrets) {
    const blob = Buffer.from(secret, "base64");
    const decipher = crypto.createDecipheriv("aes-256-gcm", key, blob.subarray(0, 12));
    decipher.setAuthTag(blob.subarray(12, 28));
    decipher.update(blob.subarray(28));
    decipher.final();
  }
} catch { console.log(why); process.exit(1); }
' 2>/dev/null)" || fail "${WHY:-check did not run}"

echo "TREK: integrity ok, users and trips present, the key opens the second factor"
