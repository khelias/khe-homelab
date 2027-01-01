const LIMIT_MS = 3000;

/** Tells Umami of a visit. Never throws: a counter that is down costs a count, not a page. */
export async function send(visit, env, { sites, post = fetch, limitMs = LIMIT_MS }) {
  const website = visit && sites[visit.hostname];
  if (!website) return false;
  try {
    const response = await post(`${env.STATS_URL}/api/send`, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        // The zone turns away clients that do not name themselves.
        "User-Agent": "khe-count",
        "CF-Access-Client-Id": env.ACCESS_ID ?? "",
        "CF-Access-Client-Secret": env.ACCESS_SECRET ?? "",
      },
      body: JSON.stringify({ type: "event", payload: { website, ...visit } }),
      // Access answers a bad token with a redirect to its sign-in page.
      redirect: "manual",
      signal: AbortSignal.timeout(limitMs),
    });
    await response.body?.cancel();
    if (!response.ok) console.error(`count: ${response.status}`);
    return response.ok;
  } catch (error) {
    console.error(`count: ${error.name}`);
    return false;
  }
}
