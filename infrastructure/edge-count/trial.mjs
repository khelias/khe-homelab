// The whole path but Cloudflare, against an Umami of its own: what visit.mjs and
// send.mjs send must come out as people, and no address may be stored. Run by
// .github/workflows/umami-trial.yml; never against the live one.
//   STATS_URL=http://... UMAMI_ADMIN_PASSWORD=... node trial.mjs
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { send } from "./src/send.mjs";
import { visitOf } from "./src/visit.mjs";

const sites = JSON.parse(readFileSync(new URL("../../services/observability/umami/sites.json", import.meta.url)));
const env = { STATS_URL: process.env.STATS_URL };
const PHONE = "Mozilla/5.0 (iPhone; CPU iPhone OS 19_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/19.1 Mobile/15E148 Safari/604.1";
const BOT = "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)";
const ESTONIAN = "90.190.1.1"; // a public range, nobody's in particular
const sql = (query) => execFileSync("docker", ["exec", "umami-postgres", "psql", "-U", "umami", "-Atc", query], { encoding: "utf8" }).trim();

async function open(url, ip, { userAgent = PHONE, referer = "" } = {}) {
  const request = {
    url,
    method: "GET",
    headers: new Headers({
      "Sec-Fetch-Mode": "navigate", "Sec-Fetch-Dest": "document",
      "User-Agent": userAgent, "CF-Connecting-IP": ip, Referer: referer,
    }),
  };
  const visit = visitOf(request, new Response("", { headers: { "Content-Type": "text/html" } }));
  assert.ok(visit, `${url} was not counted`);
  assert.ok(await send(visit, env, { sites }), `${url} was not taken`);
}

const login = await fetch(`${env.STATS_URL}/api/auth/login`, {
  method: "POST",
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify({ username: "admin", password: process.env.UMAMI_ADMIN_PASSWORD }),
});
assert.ok(login.ok, "post-deploy.sh did not set the password");
const { token } = await login.json();
const read = async (host, what) => {
  const response = await fetch(`${env.STATS_URL}/api/websites/${sites[host]}/${what}`, { headers: { Authorization: `Bearer ${token}` } });
  assert.ok(response.ok, `${what}: ${response.status}`);
  return response.json();
};
const range = () => `startAt=${Date.now() - 3_600_000}&endAt=${Date.now() + 60_000}`;
const people = async (host) => {
  const { visitors, pageviews } = await read(host, `stats?${range()}`);
  return { visitors: Number(visitors), pageviews: Number(pageviews) };
};

// Three openings by two people; the second one's phone changed the end of its address.
await open("https://kuul.khe.ee/?reddit", ESTONIAN, { referer: "https://www.reddit.com/r/Eesti/" });
await open("https://kuul.khe.ee/en/", "2001:7d0:1:2:aaaa::1");
await open("https://kuul.khe.ee/", "2001:7d0:1:2:bbbb::2");
await open("https://kuul.khe.ee/", "66.249.66.1", { userAgent: BOT });
await open("https://lallipall.ee/", ESTONIAN);
assert.deepEqual(await people("kuul.khe.ee"), { visitors: 2, pageviews: 3 });
assert.deepEqual(await people("lallipall.ee"), { visitors: 1, pageviews: 1 });
console.log("people and openings: right, each site apart, the bot left out");

// The address without-home.sh found for this machine, as the server of the house finds its own.
const home = execFileSync("docker", ["exec", "umami", "sh", "-c", "cat /proc/[0-9]*/environ 2>/dev/null | tr '\\0' '\\n' | sed -n 's/^IGNORE_IP=//p' | head -1"], { encoding: "utf8" }).trim();
assert.match(home, /^[\d.]+$/, "without-home.sh found no address");
await assert.rejects(open("https://lallipall.ee/", home), /was not taken/);
assert.deepEqual(await people("lallipall.ee"), { visitors: 1, pageviews: 1 });
console.log("the house's own openings: left out");

const countries = await read("kuul.khe.ee", `metrics?type=country&${range()}`);
assert.deepEqual(countries.map(({ x }) => x), ["EE"]);
const referrers = await read("kuul.khe.ee", `metrics?type=referrer&${range()}`);
assert.ok(referrers.some(({ x }) => x === "reddit.com"));
console.log("country and source: right");

const dump = execFileSync("docker", ["exec", "umami-postgres", "pg_dump", "-U", "umami", "umami"], { encoding: "utf8", maxBuffer: 1e9 });
for (const trace of ["90.190.1", "2001:7d0", "66.249.66", "/r/Eesti"]) assert.ok(!dump.includes(trace), `${trace} is stored`);
console.log("no address is stored");

const old = "now() - interval '26 months'";
const site = sites["lallipall.ee"];
sql(`UPDATE website_event SET created_at = ${old} WHERE website_id = '${site}'; UPDATE session SET created_at = ${old} WHERE website_id = '${site}'`);
execFileSync("docker", ["exec", "umami-daily", "psql", "-v", "ON_ERROR_STOP=1", "-qf", "/umami/prune.sql"]);
assert.equal(sql(`SELECT (SELECT count(*) FROM website_event WHERE website_id = '${site}') + (SELECT count(*) FROM session WHERE website_id = '${site}')`), "0");
assert.deepEqual(await people("kuul.khe.ee"), { visitors: 2, pageviews: 3 });
console.log("what is older than 25 months goes, the rest stays");
