import assert from "node:assert/strict";
import { describe, test } from "node:test";
import worker from "../src/worker.mjs";
import { fakeAssets, origins, request } from "./helpers.mjs";

const fallback = (response) => response.headers.get("X-KHE-Fallback") === "1";

describe("origin answers", () => {
  for (const status of [200, 301, 404]) {
    test(`${status} passes through unchanged`, async () => {
      const { response, body } = await request("khe", "/architecture/", {
        origin: origins.status(status, { Location: "/elsewhere/" }),
      });
      assert.equal(response.status, status);
      assert.equal(body, `origin ${status}`);
      assert.equal(response.headers.get("Location"), "/elsewhere/");
      assert.ok(!fallback(response));
    });
  }

  test("the origin is fetched once, without following redirects", async () => {
    const { seen } = await request("khe", "/", { origin: origins.status(200) });
    assert.equal(seen.length, 1);
    assert.equal(seen[0].init.redirect, "manual");
  });
});

describe("origin fails", () => {
  const cases = {
    502: origins.status(502),
    530: origins.status(530),
    "a thrown fetch": origins.throws(),
    "a timeout": origins.hangs(),
  };
  for (const [name, origin] of Object.entries(cases)) {
    test(`${name} falls back to the copy`, async () => {
      const { response, body } = await request("khe", "/", { origin });
      assert.equal(response.status, 200);
      assert.match(body, /khe landing/);
      assert.ok(fallback(response));
    });
  }
});

describe("never falls back", () => {
  for (const [site, path] of [
    ["games", "/study/sw.js"],
    ["games", "/adventure/sw.js"],
    ["lallipall", "/sw.js"],
    ["khe", "/stories/sw.js"],
  ]) {
    test(`${path} gets the origin's 530, so an outage cannot change a worker`, async () => {
      const { response } = await request(site, path);
      assert.equal(response.status, 530);
      assert.ok(!fallback(response));
    });
  }

  test("an encoded worker path finds no worker in the copy", async () => {
    const { response, body } = await request("khe", "/stories/sw%2Ejs");
    assert.equal(response.status, 404);
    assert.doesNotMatch(body, /addEventListener/);
  });

  test("POST gets the origin's 530", async () => {
    const { response } = await request("games", "/study/", { method: "POST" });
    assert.equal(response.status, 530);
    assert.ok(!fallback(response));
  });

  test("/adventure/api/generate gets the origin's 502", async () => {
    const { response } = await request("games", "/adventure/api/generate", { origin: origins.status(502) });
    assert.equal(response.status, 502);
    assert.ok(!fallback(response));
  });

  for (const site of ["khe", "games"]) {
    test(`${site} /healthz gets the origin's 530`, async () => {
      const { response } = await request(site, "/healthz");
      assert.equal(response.status, 530);
      assert.ok(!fallback(response));
    });
  }
});

describe("SPA fallbacks", () => {
  const cases = [
    ["games", "/study/x", /<title>study</],
    ["khe", "/trips/x", /trips demo/],
    ["games", "/adventure/x", /<title>adventure</],
    ["khe", "/", /khe landing/],
    ["khe", "/architecture/", /khe architecture/],
    ["khe", "/r/abc123/", /share abc123/],
    ["khe", "/stories/", /Stories fixture/],
    ["games", "/", /games hub/],
  ];
  for (const [site, path, content] of cases) {
    test(`${site} ${path} serves its index`, async () => {
      const { response, body } = await request(site, path);
      assert.equal(response.status, 200);
      assert.match(body, content);
    });
  }

  test("HEAD is served from the copy too", async () => {
    const { response } = await request("khe", "/", { method: "HEAD" });
    assert.equal(response.status, 200);
    assert.ok(fallback(response));
  });

  test("a hashed asset is served as itself", async () => {
    const { response, body } = await request("games", "/study/assets/study-6a7b8c.js");
    assert.equal(response.status, 200);
    assert.match(body, /study/);
    assert.equal(response.headers.get("Cache-Control"), "public, max-age=31536000, immutable");
  });

  test("the adventure config is the stub without a secret", async () => {
    const { response, body } = await request("games", "/adventure/config.js");
    assert.equal(response.status, 200);
    assert.match(body, /"apiSecret": ""/);
    assert.equal(response.headers.get("Cache-Control"), "no-store");
  });
});

describe("an address with no page", () => {
  const cases = [
    ["khe", "/x", /khe not found/],
    ["khe", "/x/y/", /khe not found/],
    ["khe", "/reports", /khe not found/],
    ["khe", "/reports/", /khe not found/],
    ["khe", "/architecture/decisions/999/", /khe not found/],
    ["khe", "/stories/x", /khe not found/],
    ["khe", "/stories/x/", /khe not found/],
    ["games", "/x", /games not found/],
    ["games", "/studyx", /games not found/],
  ];
  for (const [site, path, content] of cases) {
    test(`${site} ${path} is the 404 page`, async () => {
      const { response, body } = await request(site, path);
      assert.equal(response.status, 404);
      assert.match(response.headers.get("Content-Type"), /text\/html/);
      assert.match(body, content);
      assert.ok(fallback(response));
    });
  }
});

describe("hard 404s", () => {
  const cases = [
    "/r/unknown/",
    "/r/",
    "/r",
    "/r/abc123/assets/missing.js",
    "/trips/assets/missing.js",
    "/stories/assets/missing.js",
    "/assets/missing.js",
  ];
  for (const path of cases) {
    test(`khe ${path} is 404`, async () => {
      const { response } = await request("khe", path);
      assert.equal(response.status, 404);
      assert.ok(fallback(response));
    });
  }

  test("games /study/assets/ miss is 404 and not cached for a year", async () => {
    const { response } = await request("games", "/study/assets/missing.js");
    assert.equal(response.status, 404);
    assert.equal(response.headers.get("Cache-Control"), "public, immutable");
  });

  test("a landing asset miss carries no long cache", async () => {
    const { response } = await request("khe", "/assets/missing.js");
    assert.equal(response.status, 404);
    assert.equal(response.headers.get("Cache-Control"), null);
  });

  test("a landing asset hit is cached 30 days", async () => {
    const { response } = await request("khe", "/assets/site-a1b2c3.js");
    assert.equal(response.headers.get("Cache-Control"), "public, max-age=2592000");
  });

  test("the demo house's baked files are cached a year, a miss is not", async () => {
    const hit = (await request("khe", "/ha/demo/baked/0a1b2c3d4e/geo.bin")).response;
    assert.equal(hit.status, 200);
    assert.equal(hit.headers.get("Cache-Control"), "public, max-age=31536000, immutable");
    assert.match(hit.headers.get("Content-Security-Policy"), /frame-ancestors 'self'/);
    const miss = (await request("khe", "/ha/demo/baked/ffffffffff/geo.bin")).response;
    assert.equal(miss.status, 404);
    assert.equal(miss.headers.get("Cache-Control"), "no-cache");
  });

  test("a known ADR id is served", async () => {
    const { response, body } = await request("khe", "/architecture/decisions/001/");
    assert.equal(response.status, 200);
    assert.match(body, /adr 001/);
  });

  test("the bare decisions directory serves the register", async () => {
    const { response, body } = await request("khe", "/architecture/decisions/");
    assert.equal(response.status, 200);
    assert.match(body, /khe register/);
  });
});

describe("redirects", () => {
  const cases = [
    ["khe", "/lab?lang=et", "/architecture/?lang=et"],
    ["khe", "/lab/atlas?lang=et", "/architecture/?lang=et"],
    ["khe", "/house3d", "/ha/"],
    ["khe", "/house3d/a?b=1", "/ha/a?b=1"],
    ["khe", "/trips", "/trips/"],
    ["khe", "/trips?x=1", "/trips/?x=1"],
    ["khe", "/stories?lang=en", "/stories/?lang=en"],
    ["khe", "/architecture", "/architecture/"],
    ["khe", "/ha", "/ha/"],
    ["khe", "/ha/demo?lang=en", "/ha/demo/?lang=en"],
    ["khe", "/workshop?lang=en", "/workshop/?lang=en"],
    ["khe", "/privacy?a=b", "/privacy/?a=b"],
    ["khe", "/r/abc123", "/r/abc123/"],
    ["khe", "/architecture/decisions/001", "/architecture/decisions/001/"],
    ["games", "/study", "/study/"],
    ["games", "/adventure?lang=et", "/adventure/?lang=et"],
    ["khe", "/?lang=en", "/en/?lang=en"],
    ["khe", "/architecture/?lang=en#x", "/en/architecture/?lang=en"],
    ["khe", "/architecture/decisions/?lang=en", "/en/architecture/decisions/?lang=en"],
    ["khe", "/architecture/services/?lang=en", "/en/architecture/services/?lang=en"],
    ["khe", "/agents/?lang=en&a=b", "/en/agents/?lang=en&a=b"],
    ["khe", "/agents/inside/?lang=en", "/en/agents/inside/?lang=en"],
    ["khe", "/privacy?lang=en", "/en/privacy/?lang=en"],
    ["khe", "/privacy/?lang=en", "/en/privacy/?lang=en"],
    ["khe", "/en/?lang=et", "/?lang=et"],
    ["khe", "/en/architecture/?lang=et", "/architecture/?lang=et"],
    ["khe", "/en/architecture/decisions/?lang=et", "/architecture/decisions/?lang=et"],
    ["khe", "/en/architecture/services/?lang=et", "/architecture/services/?lang=et"],
    ["khe", "/en/agents/?lang=et", "/agents/?lang=et"],
    ["khe", "/en/agents/inside/?lang=et", "/agents/inside/?lang=et"],
    ["khe", "/en/privacy?lang=et", "/privacy/?lang=et"],
    ["khe", "/en/privacy/?lang=et", "/privacy/?lang=et"],
  ];
  for (const [site, path, location] of cases) {
    test(`${site} ${path} is a 301 to ${location}`, async () => {
      const { response } = await request(site, path);
      assert.equal(response.status, 301);
      assert.equal(response.headers.get("Location"), location);
      assert.ok(fallback(response));
    });
  }
});

describe("the snow globe's own site", () => {
  for (const [path, location] of [["/kuul", "https://kuul.khe.ee/"], ["/kuul/?a=b", "https://kuul.khe.ee/?a=b"]]) {
    test(`${path} is a 302 to ${location}`, async () => {
      const { response } = await request("khe", path);
      assert.equal(response.status, 302);
      assert.equal(response.headers.get("Location"), location);
    });
  }
});

describe("a ?lang the page already has", () => {
  for (const path of ["/?lang=et", "/en/?lang=en", "/architecture/?lang=et", "/en/privacy/?lang=en", "/?LANG=en&lang=et", "/?LANG=en"]) {
    test(`${path} is not redirected`, async () => {
      const { response } = await request("khe", path);
      assert.notEqual(response.status, 301);
    });
  }
});

describe("slashes", () => {
  for (const path of ["//evil.com", "/\\evil.com", "//evil.com/"]) {
    test(`${path} never redirects off-site`, async () => {
      const { response } = await request("khe", path);
      const location = response.headers.get("Location");
      assert.ok(location === null || (location.startsWith("/") && !location.startsWith("//")), location);
    });
  }

  test("//architecture redirects like /architecture", async () => {
    const { response } = await request("khe", "//architecture");
    assert.equal(response.status, 301);
    assert.equal(response.headers.get("Location"), "/architecture/");
  });
});

describe("headers", () => {
  for (const path of ["/r/abc123/", "/r/unknown/", "/trips/", "/trips/x"]) {
    test(`khe ${path} is noindex and private`, async () => {
      const { response } = await request("khe", path);
      assert.equal(response.headers.get("X-Robots-Tag"), "noindex, nofollow, noarchive");
      assert.match(response.headers.get("Cache-Control"), /^private/);
    });
  }

  test("a share asset is cached a week, a miss is not", async () => {
    const hit = await request("khe", "/r/abc123/assets/share-d4e5f6.js");
    assert.equal(hit.response.headers.get("Cache-Control"), "private, max-age=604800, immutable");
    const miss = await request("khe", "/r/abc123/assets/missing.js");
    assert.equal(miss.response.headers.get("Cache-Control"), "private, no-cache");
  });

  test("games HSTS includes subdomains, khe.ee's does not", async () => {
    const games = await request("games", "/");
    assert.equal(games.response.headers.get("Strict-Transport-Security"), "max-age=31536000; includeSubDomains");
    const khe = await request("khe", "/");
    assert.equal(khe.response.headers.get("Strict-Transport-Security"), "max-age=31536000");
  });

  test("/r/ carries no HSTS, as in nginx", async () => {
    const { response } = await request("khe", "/r/abc123/");
    assert.equal(response.headers.get("Strict-Transport-Security"), null);
  });

  test("/stories/ is private, no-cache, and allows its own media", async () => {
    const { response } = await request("khe", "/stories/");
    assert.equal(response.headers.get("Cache-Control"), "private, no-cache");
    assert.match(response.headers.get("Content-Security-Policy"), /media-src 'self'/);
    assert.equal(response.headers.get("Strict-Transport-Security"), "max-age=31536000");
  });

  test("a stories address with no page has khe.ee's own headers, a missing asset the stories'", async () => {
    const page = (await request("khe", "/stories/x/")).response.headers;
    assert.doesNotMatch(page.get("Content-Security-Policy"), /media-src/);
    assert.equal(page.get("Cache-Control"), "private, no-cache");
    const asset = (await request("khe", "/stories/assets/missing.js")).response.headers;
    assert.match(asset.get("Content-Security-Policy"), /media-src 'self'/);
    assert.equal(asset.get("Cache-Control"), "private, no-cache");
  });

  test("a stories asset is cached a week", async () => {
    const { response } = await request("khe", "/stories/assets/index-0a1b2c3d.js");
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("Cache-Control"), "private, max-age=604800, immutable");
  });

  test("the copy holds no stories audio, and the miss is not cached", async () => {
    const { response } = await request("khe", `/stories/audio/${"0".repeat(64)}.m4a`);
    assert.equal(response.status, 404);
    assert.equal(response.headers.get("Cache-Control"), "private, no-cache");
  });

  test("a workshop page is asked again on every visit, what it links is kept 30 days, and a miss is khe.ee's page", async () => {
    for (const [path, status, cache] of [
      ["/workshop/", 200, "private, no-cache"],
      ["/workshop/chip/", 200, "private, no-cache"],
      ["/workshop/assets/src/main.js?v=1", 200, "public, max-age=2592000"],
      ["/workshop/data/chip/chip.stl.gz?v=1", 200, "public, max-age=2592000"],
      ["/workshop/none/", 404, null],
      ["/workshop/data/chip/none.stl.gz", 404, null],
    ]) {
      const { response, body } = await request("khe", path);
      assert.equal(response.status, status, path);
      if (cache) assert.equal(response.headers.get("Cache-Control"), cache, path);
      else assert.match(body, /khe not found/, path);
      assert.equal(response.headers.get("Strict-Transport-Security"), "max-age=31536000", path);
    }
  });

  for (const [site, path, status] of [
    ["khe", "/", 200],
    ["khe", "/architecture/", 200],
    ["khe", "/architecture", 301],
    ["khe", "/ha/", 200],
    ["khe", "/ha/demo/", 200],
    ["khe", "/x", 404],
    ["khe", "/ha/demo/x", 404],
    ["khe", "/workshop/none/", 404],
    ["khe", "/workshop/assets/none.js", 404],
    ["games", "/", 200],
    ["games", "/x", 404],
    ["games", "/assets/missing.js", 404],
  ]) {
    test(`${site} ${path} (${status}) is asked again on every visit`, async () => {
      const { response } = await request(site, path);
      assert.equal(response.status, status);
      assert.equal(response.headers.get("Cache-Control"), "private, no-cache");
    });
  }

  test("the launcher's own files name no time", async () => {
    const { response } = await request("games", "/assets/hub-3d4e5f.js");
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("Cache-Control"), null);
  });

  test("the study page is asked again on every visit", async () => {
    const { response } = await request("games", "/study/");
    assert.equal(response.headers.get("Cache-Control"), "no-cache");
  });

  for (const [site, path, cache] of [
    ["games", "/study/manifest.webmanifest", "no-cache"],
    ["games", "/adventure/manifest.webmanifest", "no-cache, must-revalidate"],
    ["khe", "/stories/manifest.webmanifest", "private, no-cache"],
  ]) {
    test(`${path} is a manifest, asked again on every visit`, async () => {
      const { response } = await request(site, path);
      assert.equal(response.status, 200);
      assert.equal(response.headers.get("Content-Type"), "application/manifest+json");
      assert.equal(response.headers.get("Cache-Control"), cache);
    });
  }

  test("only /ha/ allows blob: workers, wasm and eval", async () => {
    for (const path of ["/ha/", "/ha/assets/house.js", "/ha/demo/", "/ha/demo/assets/house.js"]) {
      const csp = (await request("khe", path)).response.headers.get("Content-Security-Policy");
      assert.match(csp, /worker-src 'self' blob:/);
      assert.match(csp, /script-src [^;]*'wasm-unsafe-eval'/);
      assert.match(csp, /script-src [^;]*'unsafe-eval'/);
    }
    for (const path of ["/", "/architecture/"]) {
      const csp = (await request("khe", path)).response.headers.get("Content-Security-Policy");
      assert.doesNotMatch(csp, /blob:|unsafe-eval/);
    }
    // nginx's error_page serves the 404 at /404.html, under the default CSP
    const { response } = await request("khe", "/ha/no-such-page");
    assert.equal(response.status, 404);
    assert.doesNotMatch(response.headers.get("Content-Security-Policy"), /blob:|unsafe-eval/);
  });

  test("only /ha/demo/ may be framed, and only by khe.ee itself", async () => {
    for (const path of ["/ha/demo/", "/ha/demo/assets/house.js"]) {
      const { response } = await request("khe", path);
      assert.equal(response.status, 200);
      assert.match(response.headers.get("Content-Security-Policy"), /frame-ancestors 'self'/);
    }
    for (const path of ["/", "/ha/", "/ha/assets/house.js", "/stories/", "/architecture/"]) {
      const csp = (await request("khe", path)).response.headers.get("Content-Security-Policy");
      assert.match(csp, /frame-ancestors 'none'/);
    }
    const { response } = await request("khe", "/ha/demo/no-such-page");
    assert.equal(response.status, 404);
    assert.match(response.headers.get("Content-Security-Policy"), /frame-ancestors 'none'/);
  });

  test("the landing carries its CSP", async () => {
    const { response } = await request("khe", "/");
    assert.match(response.headers.get("Content-Security-Policy"), /^default-src 'self'/);
  });
});

describe("lallipall.ee", () => {
  for (const path of ["/", "/games/balance-scale"]) {
    test(`${path} is the app, asked again on every visit`, async () => {
      const { response, body } = await request("lallipall", path);
      assert.equal(response.status, 200);
      assert.match(body, /<title>Lallipall</);
      assert.equal(response.headers.get("Cache-Control"), "no-cache");
      assert.equal(response.headers.get("Strict-Transport-Security"), "max-age=31536000");
    });
  }

  test("the old consent banner's address is served beside the app, not kept for a year", async () => {
    const { response, body } = await request("lallipall", "/assets/analytics-consent.js");
    assert.equal(response.status, 200);
    assert.match(body, /consent/);
    assert.equal(response.headers.get("Cache-Control"), "private, no-cache");
  });
});

describe("the privacy pages' way out of the visit counts", () => {
  const press = { url: "https://khe.ee/privacy/?count=off", method: "GET", headers: new Headers({ Referer: "https://khe.ee/privacy/" }) };

  test("the choice is kept in a cookie", async (t) => {
    t.mock.method(globalThis, "fetch", origins.status(200));
    const response = await worker.fetch(press, { SITE: "khe" });
    assert.match(response.headers.get("Set-Cookie"), /^khe-count=off; Domain=khe\.ee;/);
    assert.equal(await response.text(), "origin 200");
  });

  test("any other page is the origin's answer as it is", async (t) => {
    const answer = new Response("page");
    t.mock.method(globalThis, "fetch", async () => answer);
    assert.equal(await worker.fetch({ ...press, url: "https://khe.ee/privacy/" }, { SITE: "khe" }), answer);
  });
});

describe("the visit is counted after the answer", () => {
  const open = {
    url: "https://khe.ee/architecture/",
    method: "GET",
    headers: new Headers({
      "Sec-Fetch-Mode": "navigate",
      "Sec-Fetch-Dest": "document",
      "CF-Connecting-IP": "192.0.2.1",
      "User-Agent": "a browser",
    }),
  };
  const page = async () => new Response("page", { headers: { "Content-Type": "text/html" } });
  const visitWith = async (t, COUNT, { origin = page, env = {}, press = open } = {}) => {
    t.mock.method(globalThis, "fetch", origin);
    const later = [];
    const response = await worker.fetch(press, { SITE: "khe", COUNT, ...env }, { waitUntil: (work) => later.push(work) });
    return { response, later };
  };

  test("the counter hears of an opening, and of nothing else", async (t) => {
    const heard = [];
    const counter = { visit: async (visit) => heard.push(visit) };
    await visitWith(t, counter);
    await visitWith(t, counter, { press: { ...open, headers: new Headers({ "Sec-Fetch-Dest": "script" }) } });
    assert.deepEqual(heard, [{ hostname: "khe.ee", url: "/architecture/", referrer: "", ip: "192.0.2.1", userAgent: "a browser" }]);
  });

  test("the page does not wait for the counter", async (t) => {
    const { response, later } = await visitWith(t, { visit: () => new Promise(() => {}) });
    assert.equal(await response.text(), "page");
    assert.equal(later.length, 1);
  });

  test("a counter that is down, or not there, changes no answer", async (t) => {
    const down = { visit: () => { throw new Error("down"); } };
    for (const counter of [down, undefined]) {
      const { response, later } = await visitWith(t, counter);
      assert.equal(response.status, 200);
      assert.equal(await response.text(), "page");
      await Promise.all(later);
    }
  });

  test("an opening of the copy is counted too", async (t) => {
    const heard = [];
    await visitWith(t, { visit: async (visit) => heard.push(visit.url) }, { origin: origins.status(530), env: { ASSETS: fakeAssets("khe") }, press: new Request("https://khe.ee/", open) });
    assert.deepEqual(heard, ["/"]);
  });
});
