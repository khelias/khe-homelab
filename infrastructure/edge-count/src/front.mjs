import { visitOf } from "./visit.mjs";

/** In front of a site: its own answer, untouched, and the count after it. */
export async function front(request, { fetchSite, later, count }) {
  const response = await fetchSite(request);
  try {
    const visit = visitOf(request, response);
    if (visit) later(count(visit));
  } catch (error) {
    console.error(`count: ${error.name}`);
  }
  return response;
}
