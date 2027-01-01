import assert from "node:assert/strict";
import { test } from "node:test";
import { front } from "../src/front.mjs";

const from = (Referer) => ({ headers: { Referer } });

async function open(url, { headers = { Referer: url }, answer = new Response("page", { headers: { "Content-Type": "text/html", "Cache-Control": "max-age=60" } }) } = {}) {
  const response = await front({ url, method: "GET", headers: new Headers(headers) }, { fetchSite: async () => answer });
  return { response, answer, cookie: response.headers.get("Set-Cookie") };
}

test("asking to be left out is kept for a year, on every site under the same name", async () => {
  const { response, cookie } = await open("https://games.khe.ee/privacy/?lang=en&count=off");
  assert.equal(cookie, "khe-count=off; Domain=khe.ee; Path=/; Max-Age=31536000; Secure; SameSite=Lax");
  assert.equal(response.headers.get("Cache-Control"), "no-store");
  assert.equal(await response.text(), "page");
  assert.match((await open("https://www.taskukodu.ee/?count=off")).cookie, /Domain=taskukodu\.ee;/);
});

test("coming back removes it", async () => {
  assert.match((await open("https://khe.ee/privacy/?count=on")).cookie, /Max-Age=0;/);
});

test("a page the browser still has keeps its 304", async () => {
  const { response, cookie } = await open("https://khe.ee/privacy/?count=off", { answer: new Response(null, { status: 304 }) });
  assert.equal(response.status, 304);
  assert.ok(cookie);
});

test("Lallipall's choice is made on the games site's privacy page", async () => {
  assert.match((await open("https://lallipall.ee/?count=off", from("https://games.khe.ee/"))).cookie, /Domain=lallipall\.ee;/);
  assert.equal((await open("https://lallipall.ee/?count=off", from("https://games.khe.ee.example/"))).cookie, null);
  assert.equal((await open("https://khe.ee/?count=off", from("https://games.khe.ee/"))).cookie, null);
});

test("any other opening is the site's own answer, untouched", async () => {
  for (const [url, headers] of [
    ["https://khe.ee/"],
    ["https://khe.ee/?count=3"],
    ["https://khe.ee/?count=off", {}],
    // through an app's service worker, from a link posted elsewhere
    ["https://khe.ee/?count=on", { "Sec-Fetch-Site": "same-origin", Referer: "https://example.com/" }],
  ]) {
    const { response, answer } = await open(url, { headers });
    assert.equal(response, answer, url);
  }
});
