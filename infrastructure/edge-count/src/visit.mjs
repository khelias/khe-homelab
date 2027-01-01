// What of one request is counted, and what of it may be told to Umami
// (docs/operational-notes.md#umami). Nothing else of the request leaves the edge.
import { saidNo } from "./choice.mjs";

// Addresses whose rest is a key: a shared trip, an order's folder, its approval, its receipt.
const KEYED = ["r", "k", "t", "kinnitus"];
// The marks on links we post ourselves: kuul.khe.ee/?reddit, over-the-edge/?v=yt.
const MARKS = ["facebook", "grupp", "reddit", "leht"];
const CHANNELS = ["yt", "tt", "ig"];
const UTM = ["utm_source", "utm_medium", "utm_campaign", "utm_content", "utm_term"];
const PLAIN = /^[\w.-]{1,50}$/;

/** The visit that a request and its answer make, or null when it is not a person opening a page. */
export function visitOf(request, response) {
  const header = (name) => request.headers.get(name) ?? "";
  if (request.method !== "GET") return null;
  // A browser says so itself; a frame, a file and most bots do not pass. An app's service worker
  // (Lallipall, the stories) passes an opening on with an empty destination.
  if (header("Sec-Fetch-Mode") !== "navigate" || !["document", "empty"].includes(header("Sec-Fetch-Dest"))) return null;
  // The ways out that the privacy pages name.
  if (header("Sec-GPC") === "1" || header("DNT") === "1" || saidNo(request)) return null;
  if (/prefetch|prerender/.test(header("Sec-Purpose") + header("Purpose"))) return null;

  const url = new URL(request.url);
  const path = pathOf(url.pathname);
  if (path === null || !isPage(path, response)) return null;
  const ip = netOf(header("CF-Connecting-IP"));
  const userAgent = header("User-Agent");
  if (!ip || !userAgent) return null;

  const hostname = url.hostname.replace(/^www\./, "");
  return { hostname, url: path + queryOf(url.searchParams), referrer: refererOf(header("Referer"), hostname), ip, userAgent };
}

function isPage(path, response) {
  if (response.status === 200) return (response.headers.get("Content-Type") ?? "").startsWith("text/html");
  // nginx sends no type with a 304.
  return response.status === 304 && !/\.(?!html?$)[^/.]+$/.test(path);
}

/** The path as the server reads it, so that no spelling of it carries a key past KEYED. */
function pathOf(raw) {
  let decoded;
  try {
    decoded = decodeURIComponent(raw);
  } catch {
    return null;
  }
  // An app wrote a link's # or ? as %23 or %3F: what follows may be a key, and no such page exists.
  if (/[#?]/.test(decoded)) return null;
  const parts = [];
  for (const part of decoded.split("/")) {
    if (part === "..") parts.pop();
    else if (part !== "" && part !== ".") parts.push(part);
  }
  if (KEYED.includes(parts[0]?.toLowerCase())) return `/${parts[0].toLowerCase()}/`;
  const path = `/${parts.map(encodeURIComponent).join("/")}`;
  return path !== "/" && decoded.endsWith("/") ? `${path}/` : path;
}

function queryOf(params) {
  const kept = new URLSearchParams();
  for (const name of UTM) {
    const value = params.get(name);
    if (value && PLAIN.test(value)) kept.set(name, value);
  }
  const mark = MARKS.find((name) => params.has(name)) ?? CHANNELS.find((name) => params.getAll("v").includes(name));
  if (mark && !kept.has("utm_source")) kept.set("utm_source", mark);
  return kept.size ? `?${kept}` : "";
}

/** The site before this one, never its page. */
function refererOf(raw, hostname) {
  let from;
  try {
    from = new URL(raw);
  } catch {
    return "";
  }
  if (!from.hostname || from.hostname.replace(/^www\./, "") === hostname) return "";
  return `${from.protocol}//${from.hostname}/`;
}

/** An IPv6 address cut to its /64, since a phone changes the rest daily. It ends in ::, or Umami finds no country. */
function netOf(ip) {
  if (!ip.includes(":")) return ip;
  const [head, tail] = ip.split("::");
  const left = head ? head.split(":") : [];
  const right = tail ? tail.split(":") : [];
  const gap = tail === undefined ? [] : Array(Math.max(0, 8 - left.length - right.length)).fill("0");
  return `${[...left, ...gap, ...right].slice(0, 4).join(":")}::`;
}
