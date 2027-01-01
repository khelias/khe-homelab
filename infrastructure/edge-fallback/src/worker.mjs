// Entry point. Workers treat every named export of the main module as an
// entrypoint, so the logic lives in fallback.mjs.
import { withChoice } from "../../edge-count/src/choice.mjs";
import { handle } from "./fallback.mjs";

export default {
  async fetch(request, env) {
    // The privacy pages' way out of the visit counts (estate ADR-061), also from the copy.
    return withChoice(request, await handle(request, env));
  },
};
