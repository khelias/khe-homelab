import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { visitOf } from "../src/visit.mjs";

const BROWSER = {
  "Sec-Fetch-Mode": "navigate",
  "Sec-Fetch-Dest": "document",
  "User-Agent": "Mozilla/5.0 (iPhone)",
  "CF-Connecting-IP": "203.0.113.7",
};
const page = () => new Response("", { headers: { "Content-Type": "text/html; charset=utf-8" } });

// Node's Request drops Sec- headers, so a plain object stands in for it.
function visit(url, { headers = {}, method = "GET", response = page() } = {}) {
  return visitOf({ url, method, headers: new Headers({ ...BROWSER, ...headers }) }, response);
}

test("a page opened by a person", () => {
  assert.deepEqual(visit("https://khe.ee/architecture/"), {
    hostname: "khe.ee",
    url: "/architecture/",
    referrer: "",
    ip: "203.0.113.7",
    userAgent: "Mozilla/5.0 (iPhone)",
  });
  assert.equal(visit("https://www.taskukodu.ee/").hostname, "taskukodu.ee");
});

test("an opening that the app's service worker passes on", () => {
  assert.equal(visit("https://lallipall.ee/", { headers: { "Sec-Fetch-Dest": "empty" } }).hostname, "lallipall.ee");
});

describe("not counted", () => {
  const cases = {
    "a file the page loads": { headers: { "Sec-Fetch-Mode": "cors", "Sec-Fetch-Dest": "empty" } },
    "a page in a frame": { headers: { "Sec-Fetch-Dest": "iframe" } },
    "a page fetched ahead": { headers: { "Sec-Purpose": "prefetch;prerender" } },
    "a browser that says not to track": { headers: { DNT: "1" } },
    "a browser with Global Privacy Control": { headers: { "Sec-GPC": "1" } },
    "a visitor who asked to be left out": { headers: { Cookie: "a=1; khe-count=off; b=2" } },
    "a post": { method: "POST" },
    "a missing page": { response: new Response("", { status: 404, headers: { "Content-Type": "text/html" } }) },
    "a redirect": { response: new Response(null, { status: 302 }) },
    "a picture opened by itself": { response: new Response("", { headers: { "Content-Type": "image/png" } }) },
    "no address": { headers: { "CF-Connecting-IP": "" } },
    "no browser name": { headers: { "User-Agent": "" } },
  };
  for (const [name, options] of Object.entries(cases)) {
    test(name, () => assert.equal(visit("https://khe.ee/", options), null));
  }
});

test("the press that asks to be left out is not counted itself", () => {
  assert.equal(visit("https://khe.ee/privacy/?count=off", { headers: { Referer: "https://khe.ee/privacy/" } }), null);
  assert.equal(visit("https://khe.ee/", { headers: { Cookie: "xkhe-count=off; khe-count=offer" } }).url, "/");
});

test("a page the browser still has, answered 304 without a type, is counted", () => {
  const response = new Response(null, { status: 304 });
  assert.equal(visit("https://games.khe.ee/adventure/", { response }).url, "/adventure/");
  assert.equal(visit("https://khe.ee/leht.html", { response }).url, "/leht.html");
  assert.equal(visit("https://khe.ee/pilt.png", { response }), null);
});

describe("no key leaves", () => {
  const key = "s3cret";
  for (const path of [
    `/r/${key}/`, `//r/${key}/`, `/%72/${key}/`, `/r%2F${key}/`, `/./r/${key}`, `/x/..%2Fr/${key}/`, `/R/${key}/`,
    `/k/${key}/`, `/t/${key}/`, `/kinnitus/?tellimus=${key}`, `/?tellimus=${key}`, `/?utm_source=a%20${key}`,
  ]) {
    test(path, () => assert.ok(!JSON.stringify(visit(`https://khe.ee${path}`)).includes(key)));
  }
  for (const path of [`/%231-${key}`, `/en/%23${key}`, `/%3Ftellimus=${key}`]) {
    test(`${path}, a missing page the browser still has`, () => {
      assert.equal(visit(`https://kuul.khe.ee${path}`, { response: new Response(null, { status: 304 }) }), null);
    });
  }
  test("in the address of the page before", () => {
    assert.equal(visit("https://khe.ee/", { headers: { Referer: `https://khe.ee/r/${key}/` } }).referrer, "");
    assert.equal(visit("https://kuul.khe.ee/", { headers: { Referer: `https://khe.ee/r/${key}/` } }).referrer, "https://khe.ee/");
  });
  test("a broken spelling is not counted", () => assert.equal(visit(`https://khe.ee/r/%E0%A4%A/${key}`), null));
});

test("where a visitor came from", () => {
  for (const mark of ["facebook", "grupp", "reddit", "leht"]) {
    assert.equal(visit(`https://kuul.khe.ee/?${mark}`).url, `/?utm_source=${mark}`);
  }
  assert.equal(visit("https://kuul.khe.ee/?fbclid=abc").url, "/");
  assert.equal(visit("https://khe.ee/workshop/over-the-edge/?v=yt").url, "/workshop/over-the-edge/?utm_source=yt");
  assert.equal(visit("https://khe.ee/?utm_source=kiri&utm_campaign=jaanuar&x=1").url, "/?utm_source=kiri&utm_campaign=jaanuar");
  assert.equal(visit("https://khe.ee/", { headers: { Referer: "android-app://com.facebook.katana/" } }).referrer, "android-app://com.facebook.katana/");
});

test("an IPv6 address is cut to its network", () => {
  for (const [ip, net] of [
    ["2001:db8:1:2:3:4:5:6", "2001:db8:1:2::"],
    ["2001:db8:1:2::9", "2001:db8:1:2::"],
    ["2001:db8::9", "2001:db8:0:0::"],
  ]) {
    assert.equal(visit("https://khe.ee/", { headers: { "CF-Connecting-IP": ip } }).ip, net);
  }
});
