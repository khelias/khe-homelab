import { withChoice } from "./choice.mjs";
import { visitOf } from "./visit.mjs";

/** In front of a site: its own answer, and the count after it. */
export async function front(request, { fetchSite, later, count }) {
  const response = await fetchSite(request);
  try {
    const visit = visitOf(request, response);
    if (visit) later(count(visit));
    return withChoice(request, response);
  } catch (error) {
    console.error(`count: ${error.name}`);
    return response;
  }
}
