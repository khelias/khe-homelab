// The way out that the privacy pages link to: ?count=off on their own site, and ?count=on to come back.
// The cookie is set here and not by the page, since Safari drops a page's own after a week.
const SAID_NO = /(?:^|;\s*)khe-count=off(?:;|$)/;
const YEAR_S = 365 * 24 * 3600;
// Lallipall's privacy page is the games site's.
const SPEAKS_FOR = { "lallipall.ee": "https://games.khe.ee" };

export function saidNo(request) {
  return SAID_NO.test(request.headers.get("Cookie") ?? "") || choiceOf(request) !== null;
}

/** The answer as it is, or with the visitor's choice kept when they made one. */
export function withChoice(request, response) {
  const choice = choiceOf(request);
  if (choice === null) return response;
  const kept = new Response(response.body, response);
  // khe.ee, games.khe.ee and kuul.khe.ee share one choice.
  const domain = new URL(request.url).hostname.split(".").slice(-2).join(".");
  kept.headers.append(
    "Set-Cookie",
    `khe-count=off; Domain=${domain}; Path=/; Max-Age=${choice === "off" ? YEAR_S : 0}; Secure; SameSite=Lax`,
  );
  // Or the browser answers the next press of the same link itself.
  kept.headers.set("Cache-Control", "no-store");
  return kept;
}

/**
 * "off", "on" or null. Only from our own page: a link posted elsewhere changes nobody's choice.
 * The page before says so, not Sec-Fetch-Site: through a service worker WebKit calls every opening same-origin.
 */
function choiceOf(request) {
  const url = new URL(request.url);
  const choice = url.searchParams.get("count");
  if (choice !== "off" && choice !== "on") return null;
  const from = request.headers.get("Referer") ?? "";
  return [url.origin, SPEAKS_FOR[url.hostname]].some((own) => own && from.startsWith(`${own}/`)) ? choice : null;
}
