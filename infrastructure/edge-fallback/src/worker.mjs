// Entry point. Workers treat every named export of the main module as an
// entrypoint, so the logic lives in fallback.mjs.
import { front } from "../../edge-count/src/front.mjs";
import { handle } from "./fallback.mjs";

export default {
  fetch(request, env, ctx) {
    // The visit is counted after the answer, by khe-count, and the privacy pages' way
    // out of it works also from the copy (estate ADR-061). A local run binds no counter.
    return front(request, {
      fetchSite: (original) => handle(original, env),
      later: (work) => ctx.waitUntil(work),
      count: async (visit) => {
        try {
          await env.COUNT?.visit(visit);
        } catch (error) {
          console.error(`count: ${error.name}`);
        }
      },
    });
  },
};
