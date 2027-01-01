// Entry point (estate ADR-061). `default` runs on the routes of sites that have a
// Worker of their own behind them; `Count` is for the edge fallback, over a
// service binding. Workers treat every named export here as an entrypoint, so
// the logic lives in the other files.
import { WorkerEntrypoint } from "cloudflare:workers";
import sites from "../../../services/observability/umami/sites.json";
import { front } from "./front.mjs";
import { send } from "./send.mjs";

export class Count extends WorkerEntrypoint {
  async visit(visit) {
    await send(visit, this.env, { sites });
  }
}

export default {
  fetch(request, env, ctx) {
    // Should this code itself fail, the request goes on to the site.
    ctx.passThroughOnException();
    return front(request, {
      fetchSite: (original) => fetch(original),
      later: (work) => ctx.waitUntil(work),
      count: (visit) => send(visit, env, { sites }),
    });
  },
};
