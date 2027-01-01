// services/observability/umami/app/without-home.sh, with a curl of our own in front of the real one.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { chmodSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const SCRIPT = fileURLToPath(new URL("../../../services/observability/umami/app/without-home.sh", import.meta.url));

/** Runs the script around a program that prints the IGNORE_IP it was given and stays. */
function start(t, answer) {
  const dir = mkdtempSync(join(tmpdir(), "home-"));
  const say = (text) => writeFileSync(join(dir, "answer"), text);
  say(answer);
  writeFileSync(join(dir, "curl"), `#!/bin/sh\ncat "${dir}/answer"\n`);
  chmodSync(join(dir, "curl"), 0o755);
  const child = spawn("sh", [SCRIPT, process.execPath, "-e", "console.log(`given [${process.env.IGNORE_IP}]`); setInterval(() => {}, 1000)"], {
    env: { PATH: `${dir}:${process.env.PATH}`, HOME_CHECK_S: "0.2" },
    detached: true,
  });
  let output = "";
  child.stdout.on("data", (data) => { output += data; });
  const exited = new Promise((resolve) => { child.on("exit", () => resolve("exited")); });
  t.after(() => {
    try { process.kill(-child.pid, "SIGKILL"); } catch { /* gone already */ }
    rmSync(dir, { recursive: true, force: true });
  });
  return {
    say,
    exited,
    output: () => output,
    given: async () => {
      while (!output.includes("given")) await new Promise((resolve) => { setTimeout(resolve, 20); });
      return /given \[(.*)\]/.exec(output)[1];
    },
  };
}
const after = (ms) => new Promise((resolve) => { setTimeout(() => resolve("runs"), ms).unref(); });

test("Umami is told the house's address, and a failed or strange answer later changes nothing", async (t) => {
  const umami = start(t, "fl=1\nip=192.0.2.7\nts=1\n");
  assert.equal(await umami.given(), "192.0.2.7");
  umami.say("");
  assert.equal(await Promise.race([umami.exited, after(700)]), "runs");
  umami.say("<html>ip=1</html>\n");
  assert.equal(await Promise.race([umami.exited, after(700)]), "runs");
});

test("a new address stops Umami, for Docker to start it again, and is not logged", async (t) => {
  const umami = start(t, "ip=192.0.2.7\n");
  await umami.given();
  umami.say("ip=192.0.2.8\n");
  assert.equal(await Promise.race([umami.exited, after(20_000)]), "exited");
  assert.ok(!umami.output().includes("192.0.2.8"));
});

test("without an answer Umami starts all the same, and again once there is one", async (t) => {
  const umami = start(t, "");
  assert.equal(await umami.given(), "");
  umami.say("ip=192.0.2.7\n");
  assert.equal(await Promise.race([umami.exited, after(20_000)]), "exited");
});
