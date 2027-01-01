import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { front } from "../src/front.mjs";
import { send } from "../src/send.mjs";

const sites = { "khe.ee": "site-1" };
const env = { STATS_URL: "https://stats.example", ACCESS_ID: "id", ACCESS_SECRET: "secret" };
const visit = { hostname: "khe.ee", url: "/", referrer: "", ip: "203.0.113.7", userAgent: "Mozilla/5.0" };
const hangs = (_, { signal }) => new Promise((_, reject) => signal.addEventListener("abort", () => reject(signal.reason)));

test("a visit goes to its own site, with the token", async () => {
  let sent;
  const post = async (url, init) => ((sent = { url, ...init }), new Response("{}"));
  assert.equal(await send(visit, env, { sites, post }), true);
  assert.equal(sent.url, "https://stats.example/api/send");
  assert.equal(sent.headers["CF-Access-Client-Secret"], "secret");
  assert.equal(sent.headers["User-Agent"], "khe-count");
  assert.deepEqual(JSON.parse(sent.body), { type: "event", payload: { website: "site-1", ...visit } });
});

test("a site that is not ours is not sent", async () => {
  const post = () => assert.fail("sent");
  assert.equal(await send({ ...visit, hostname: "example.com" }, env, { sites, post }), false);
});

describe("a dead counter changes no answer", () => {
  const request = {
    url: "https://khe.ee/",
    method: "GET",
    headers: new Headers({ "Sec-Fetch-Mode": "navigate", "Sec-Fetch-Dest": "document", "User-Agent": "x", "CF-Connecting-IP": "203.0.113.7" }),
  };
  const dead = {
    "refuses the token": async () => new Response(null, { status: 302 }),
    "cannot be reached": async () => { throw new TypeError("fetch failed"); },
    "never answers": hangs,
  };
  for (const [name, post] of Object.entries(dead)) {
    test(name, async () => {
      const answer = new Response("page", { headers: { "Content-Type": "text/html" } });
      const waiting = [];
      const response = await front(request, {
        fetchSite: async () => answer,
        later: (work) => waiting.push(work),
        count: (seen) => send(seen, env, { sites, post, limitMs: 20 }),
      });
      assert.equal(response, answer);
      assert.deepEqual(await Promise.all(waiting), [false]);
    });
  }
});
