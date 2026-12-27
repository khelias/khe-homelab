// scripts/edge-fallback-stage.sh on trees laid out as git-sync leaves them: `current` is a link to
// a commit's folder, and what is below it comes from a public repo's branch.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { cpSync, existsSync, mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";

const script = fileURLToPath(new URL("../../../scripts/edge-fallback-stage.sh", import.meta.url));
const fixtures = fileURLToPath(new URL("./fixtures", import.meta.url));
const work = mkdtempSync(join(tmpdir(), "edge-stage-"));
after(() => rmSync(work, { recursive: true, force: true }));

// A git-sync folder whose commit holds `name`, a copy of the fixture tree `from`.
function fetched(folder, name, from) {
  const root = join(work, folder);
  const commit = join(root, ".worktrees", "abc");
  mkdirSync(commit, { recursive: true });
  cpSync(join(fixtures, from), join(commit, name), { recursive: true });
  symlinkSync(".worktrees/abc", join(root, "current"));
  return { commit, path: join(root, "current", name) };
}

function stage(out, roots) {
  const env = { ...process.env };
  const trees = {
    SITES: "sites", SHARE: "share", DEMO: "demo", STORIES: "stories", HA_DEMO: "ha-demo",
    WORKSHOP: "workshop", LAUNCHER: "launcher", STUDY: "study", LALLIPALL: "lallipall", ADVENTURE: "adventure",
  };
  for (const [key, tree] of Object.entries(trees)) env[`EF_${key}_ROOT`] = roots[key] ?? join(fixtures, tree);
  return execFileSync("bash", [script, join(work, out)], { env, encoding: "utf8", stdio: "pipe" });
}

test("a tree behind git-sync's link is staged", () => {
  const { path } = fetched("plain", "khe", "sites");
  stage("out-plain", { SITES: path });
  assert.ok(existsSync(join(work, "out-plain", "khe", "index.html")));
});

for (const key of ["SITES", "LAUNCHER", "WORKSHOP", "DEMO", "LALLIPALL"]) {
  test(`${key}: a branch whose folder is itself a link does not reach the copy`, () => {
    const secret = join(work, `secret-${key}`);
    mkdirSync(secret);
    writeFileSync(join(secret, "index.html"), "private");
    const { commit, path } = fetched(`linked-${key}`, "tree", "sites");
    rmSync(path, { recursive: true });
    symlinkSync(secret, join(commit, "tree"));
    assert.throws(() => stage(`out-${key}`, { [key]: path }), /is a symlink/);
  });
}

test("a link inside a fetched tree does not reach the copy", () => {
  const { commit, path } = fetched("inside", "khe", "sites");
  symlinkSync("/etc/hosts", join(commit, "khe", "hosts.txt"));
  assert.throws(() => stage("out-inside", { SITES: path }), /contains a symlink/);
});

test("a missing tree fails", () => {
  assert.throws(() => stage("out-missing", { SITES: join(work, "nope", "current", "khe") }), /is missing/);
});
