# Cloudflare Configuration

Last checked against the dashboard: 2026-12-06 (lallipall.ee: 2026-12-27; mail and taskukodu.ee: 2026-12-30).

Configuration lives in the Cloudflare dashboard (dash.cloudflare.com).
Not managed as code — document changes here manually.

## Tunnel: khe-homelab

Token stored in VM at `/home/khe/homelab/services/core/cloudflare-tunnel/.env`.
Routing is configured in Zero Trust → Networks → Tunnels → khe-homelab → Public Hostnames.
Tunnel routes directly to Docker containers. LAN traffic goes via NPM (split-horizon DNS).

| Domain              | CF Tunnel → (external)      | NPM → (LAN)                | Notes |
|---------------------|-----------------------------|-----------------------------|-------|
| khe.ee              | landing:80                  | landing:80                  | public; `/r/` = khe-trips share sites and `/trips/` = khe-retk's demo, from `/srv/data/trips/published/current/trips`, public by design (no Access, no dashboard change); `/ha/demo/` = the house demo, from `/srv/data/ha-demo/public/demo`; `/workshop/` = the public workshop, from `/srv/data/workshop/public/current/workshop`; `/stories/` = the public build of the stories app ([estate ADR-031](https://github.com/khelias/khe-architecture/blob/main/decisions/031-stories-public-app-private-stories-audio-outside-git.md)), from `/srv/data/stories/public`; edge fallback Worker on `khe.ee/*` ([Workers routes](#workers-routes)) |
| dash.khe.ee         | homepage:3000               | homepage:3000               | CF Access (external only) |
| vault.khe.ee        | vaultwarden:80              | vaultwarden:80              | |
| photos.khe.ee       | immich-server:2283          | immich-server:2283          | NPM: unlimited upload, 600s timeout; on both routes that name is the `immich-gate` nginx, which limits sign-ins ([notes](../docs/operational-notes.md#immich)) |
| status.khe.ee       | uptime-kuma:3001            | uptime-kuma:3001            | CF Access (external only), like dash; Kuma keeps its own login |
| games.khe.ee        | games:80                    | — (CF only)                 | no AdGuard rewrite; edge fallback Worker on `games.khe.ee/*` ([Workers routes](#workers-routes)) |
| lallipall.ee        | games:80                    | — (CF only)                 | public; Lallipall, the games nginx's second server; no AdGuard rewrite; edge fallback Worker on `lallipall.ee/*` |
| trips.khe.ee        | trips:80                    | trips:80                    | CF Access (external only), like dash |
| stories.khe.ee      | stories:80                  | stories:80                  | CF Access (external only), its own application; never in the edge copy |
| workshop.khe.ee     | workshop:80                 | workshop:80                 | CF Access (external only), like dash; Riiul's private room ([estate ADR-056](https://github.com/khelias/khe-architecture/blob/main/decisions/056-the-workshop-publishes-its-own-rooms.md)); never in the edge copy |
| trek.khe.ee         | trek:3000                   | — (CF only)                 | public, through the `trek-look` nginx to TREK's own login with a second factor, no Access, which would stop its phone app ([estate ADR-022](https://github.com/khelias/khe-architecture/blob/main/decisions/022-home-route-for-access-only-apps.md) point 3); no AdGuard rewrite; never in the edge copy |
| draft.khe.ee        | draft:8080                  | — (CF Access)               | dufs editor; CF Access OTP on all networks; **sole auth layer** (dufs runs without `--auth`, see service-choices.md); only on `draft-tunnel`; no AdGuard rewrite |
| stats.khe.ee        | umami:3000                  | — (CF only)                 | CF Access, then Umami's own login; visitor statistics ([notes](../docs/operational-notes.md#umami)); no AdGuard rewrite |
| pages.khe.ee        | pages:80                    | — (CF only)                 | public; serves published pages read-only; no AdGuard rewrite |

Not exposed via tunnel (LAN only): AdGuard (:8080), NPM admin (:81), Proxmox (:8006), `docs.khe.ee` (NPM → `paperless:8000`, LAN and Tailscale)

## Zone: lallipall.ee

Free plan, since 2026-12-26; registered at Veebimajutus (Elkdata), whose
nameservers were replaced with Cloudflare's. Since 2026-12-27 the name serves
Lallipall through the tunnel (the table above), and games.khe.ee/study/ sends
visitors there. Always Use HTTPS is on and the minimum TLS is 1.2. One
Redirect Rule sends `www.lallipall.ee` to `https://lallipall.ee` with path and
query kept (301); the `www` record has to stay proxied, or the rule does not
run. The other records are the registrar's defaults, imported and unused, but
for mail ([Mail](#mail)).

lallipall.ee and khe.ee each have a `google-site-verification` TXT record at
the zone's root, which keeps their Search Console properties verified.

## Zone: taskukodu.ee

Free plan, active since 2026-12-30; registered at Veebimajutus (Elkdata), whose
nameservers were replaced with Cloudflare's. Always Use HTTPS is on and the
minimum TLS is 1.2. `taskukodu.ee` and `www` are custom domains of the
Worker `taskukodu-varsti`, one page that says the shop opens soon and shows a
visitor's own house as a makett (khe-makett `wrangler.varsti.jsonc`); it reads
only the public building tiles in R2 and keeps no request log. The registrar's imported records were deleted.

## Mail

No mailbox: Email Routing (Compute → Email Service → Email Routing) forwards
`info@khe.ee`, `info@lallipall.ee`, `info@taskukodu.ee` and Taskukodu's `tugi`
address to the account's e-mail, since 2026-12-30, and drops every other address
(the catch-all rule). Cloudflare's `MX`, SPF
(`v=spf1 include:_spf.mx.cloudflare.net ~all`) and DKIM (`cf2024-1._domainkey`)
records replaced Elkdata's; to go back, turn Email Routing off and add
`MX 10 mh26.elkdata.ee`, `MX 20 mh1.elkdata.ee` for khe.ee (`10 mh29`, `20 mh2`
for lallipall.ee) and SPF `v=spf1 a mx include:mail.spf.elkdata.ee ~all`.

Replies go out as the `info` addresses from Gmail ("Send mail as", since
2026-12-30) through Resend's free plan: `smtp.resend.com`, port 587, user
`resend`, and as the password an API key named `Gmail`, with sending access only,
that Gmail alone keeps. Changing anything there, even the sender's name, asks for the
key again; a lost one is replaced by a new key in all three. Resend signs
with `resend._domainkey`, and `send` and `rsend` are its `CNAME`s for
bounces, not proxied, on each of the three domains, all that the plan allows
(3000 mails a month, 100 a day). The root `MX` stays Email Routing's:
"Enable receiving" in Resend would take it. To stop sending, remove the
addresses in Gmail, the domains in Resend and these three records.

## Workers routes

Workers & Pages → the Worker → Settings → Domains & Routes. The edge
fallback ([estate ADR-016](https://github.com/khelias/khe-architecture/blob/main/decisions/016-static-fallback-at-the-edge.md)): three Workers with a static copy of the sites, deployed
by `.github/workflows/edge-fallback.yml` from
[`edge-fallback/`](edge-fallback/). Wrangler deploys the script and assets
only; the routes are set here, because routes Wrangler deploys overwrite
the failure mode.

| Route | Worker | Failure mode |
|-------|--------|--------------|
| `khe.ee/*` | `khe-fallback-khe-ee` | Fail open (seen in the route's Edit form, 2026-12-30; the route list and the API do not show it) |
| `games.khe.ee/*` | `khe-fallback-games` | Fail open (seen, 2026-12-30) |
| `lallipall.ee/*` | `khe-fallback-lallipall-ee` | Fail open (chosen 2026-12-27) |
| `lallipall.ee/assets/*` | none (added 2026-12-31) | - |
| `kuul.khe.ee/*`, `kuul-proov.khe.ee/*` | `khe-count` | Fail open (chosen 2027-01-01) |
| `*taskukodu.ee/*` (with `www`) | `khe-count` | Fail open (chosen 2027-01-01) |
| `kuul.khe.ee/assets/*`, `kuul-proov.khe.ee/assets/*`, `*taskukodu.ee/assets/*` | none (added 2027-01-01) | - |

- `lallipall.ee/assets/*` runs no Worker, and the narrower route wins: a first
  visit downloads the whole game, over 500 files, each of which counted
  against the free quota that the snow globe lives on too. With the homelab
  down these files come only from Cloudflare's cache or from a phone that has
  the game already, so a new player may not get in. To undo, delete the route.
- `khe-count` stands in front of sites that are Workers on a custom domain: it
  passes the request on and counts an opening after the answer
  ([notes](../docs/operational-notes.md#umami)). Their asset folders run no route's
  Worker, which spares the quota; the site's own Worker still serves them (seen
  2027-01-01). To stop counting a site, delete its route.
- Every other request goes to the tunnel first and gets its answer unchanged; the
  copy answers only on a 5xx, a timeout (5 s) or no connection, with
  `X-KHE-Fallback: 1`.
- Never from the copy: `khe.ee/healthz`, `games.khe.ee/healthz`,
  `lallipall.ee/healthz`,
  `games.khe.ee/adventure/api/*` and
  any request that is not GET or HEAD. With the homelab down they fail, so
  UptimeRobot (on `https://khe.ee/healthz`) still sees the outage.
- Fail open: once the free quota (100,000 requests a day) is spent, requests
  go straight to the origin, as if no Worker existed.
- `workers.dev` and Preview URLs are off for all three Workers, so the copy is
  reachable only through these routes.
- Why a route and not Pages: a Pages custom domain replaces the hostname's
  DNS record, which points at the tunnel, so Pages and the tunnel cannot
  both answer, and switching between them needs paid Load Balancing. A
  route runs the Worker in front of the origin, which answers 530 when the
  tunnel has no connector and 502 when a container is stopped.
- The adventure `config.js`, which the container writes at start from
  `API_SECRET`, is a stub without it in the copy, and staging fails on a
  tree that carries an `apiSecret` value or a symlink.
- `trips.khe.ee`, `stories.khe.ee` and the other hostnames have no route and
  no copy. `khe.ee/stories/` is copied without its audio, since Workers
  Static Assets ignore `Range`: with the homelab down the page shows the
  texts and says the reading is not available.
- LAN and Tailscale visitors to `khe.ee` never reach it: AdGuard resolves
  `khe.ee` to NPM. `games.khe.ee` has no rewrite, so they do go through its
  Worker, which passes the origin's answer through. With the VM down
  AdGuard is down too, so the fallback serves only visitors outside.
- API token: the "Edit Cloudflare Workers" template limited to this account
  and the `khe.ee` zone, without its Workers R2 Storage and Workers KV
  Storage permissions, in the `edge-fallback` environment of this repo
  (`main` only) with the account id. R2 Storage could lift the
  [offsite bucket lock](offsite-backup.md#bucket-lock) from the VM this runs
  on; the Workers bind neither R2 nor KV.

The Worker `makett-preview` is khe-makett's sales site preview, deployed by
that repo's `ci.yml` on `main` from a GitHub-hosted runner. It owns the
custom domain `makett.khe.ee`, its only address (`workers.dev` and Preview
URLs off), which Wrangler creates with the DNS record; the homelab serves
nothing there. Its API token is a custom one, Account Workers Scripts Edit
and Zone Workers Routes Edit on `khe.ee`, in khe-makett's repo secrets
`CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID`; its accepted risk is in
[SECURITY.md](../SECURITY.md#automated-writers).

The Worker `khe-kuul` is the snow globe, `kuul.khe.ee`, public and built by
khe-kuul (`wrangler.jsonc`), deployed by hand from the Mac by its
`scripts/deploy.sh` with Wrangler's own login. A second one, `khe-kuul-proov` at
`kuul-proov.khe.ee`, has a D1 of its own, small daily limits and `noindex`: a change
is looked at there first. It is a Worker custom domain too, with `workers.dev` and
Preview URLs off. Its page is static files, which use no quota; only a new
house's shape, a counted step and a short link wake the Worker, which binds the R2
bucket below and a D1 of its own, `khe-kuul`. With the free quota (100,000 requests a day, shared by the
account's Workers) spent, the page says that new houses do not open for now.
`khe.ee/kuul` leads there from the landing's nginx, and from the fallback.

khe-geo's `tiles.yml` uploads the address preview's tiles, and `found.yml`
what was measured on the homes, to the R2 bucket `taskukodu-geo3d` with an R2 S3 token, Object Read & Write on that
bucket only, in the secrets `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY` and
`CLOUDFLARE_ACCOUNT_ID` of its environment `tiles`, which only `main` may use. It has no
rights over the [offsite bucket](offsite-backup.md#bucket-lock); its accepted
risk is in [SECURITY.md](../SECURITY.md#automated-writers).

## Cloudflare Access

Zero Trust → Access → Applications.
Identity: One-time PIN via email (no OAuth setup needed).

| Application  | Domain  | Policy          |
|--------------|---------|-----------------|
| KHE Homepage  | dash.khe.ee | Owner only |
| KHE Trips    | trips.khe.ee | Owner only |
| KHE Draft    | draft.khe.ee | Owner only |
| Unejänku     | stories.khe.ee | Unejänku parents (its own policy, 730 h session; checked 2026-12-06) |
| Makett preview | makett.khe.ee | Owner only |
| Uptime Kuma  | status.khe.ee | Owner only |
| KHE Workshop | workshop.khe.ee | Owner only |
| KHE Statistics | stats.khe.ee | Owner only, and khe-count (service token): Service Auth |
| Makett webhook | makett.khe.ee/api/stripe/webhook | Stripe webhook (bypass): Bypass, Everyone |

Every application but the webhook and Unejänku uses the one reusable policy "Owner
only" (edit once → applies to all). Despite its name it lets in both
parents' e-mails, so both reach every one of these apps, `draft` included,
which has no login of its own. Its session is 24 hours, which overrides the
applications' own.
An application is created before its hostname's tunnel route or first deploy,
or the app is public in between (for Unejänku, the family build and the whole
audio store); an unauthenticated `curl -sI https://<host>/` must then answer
302 to the Access login.
The policy combines `Include: Emails = both parents` AND `Require: Countries = Estonia`.
The VM is not a Tailscale exit node (it advertises only the `192.168.0.0/24`
subnet route), so Tailscale does not carry the family past the country rule
when abroad. Over Tailscale, `dash.khe.ee`, `trips.khe.ee`, `status.khe.ee`, `stories.khe.ee` and `workshop.khe.ee` resolve through AdGuard to
`192.168.0.11` and go through NPM, so Access never sees them, abroad
included: the home route of
[estate ADR-022](https://github.com/khelias/khe-architecture/blob/main/decisions/022-home-route-for-access-only-apps.md) point 4. `draft.khe.ee` has no AdGuard rewrite: it reaches Cloudflare from
the device's own connection, and the country rule blocks it outside Estonia.

`draft.khe.ee` has no application-level login behind Access (dufs runs
without `--auth`), so removing or loosening its Access application exposes the
editor outright.

The service token `khe-count` (made 2027-01-01, one year) lets the Worker of that
name send visits to `stats.khe.ee`. Its two halves are the Worker's secrets
`ACCESS_ID` and `ACCESS_SECRET`; a new token goes into both and into the policy.
When it runs out nothing is counted and no page is affected.

The makett webhook application lets Stripe reach the one path
`makett.khe.ee/api/stripe/webhook`; a path application takes precedence over
the hostname's, so the rest of the preview stays behind the owner policy. The
Worker's Stripe signature check is what guards that path (khe-makett
ADR-001). An unauthenticated `curl -s -o /dev/null -w '%{http_code}' -X POST
https://makett.khe.ee/api/stripe/webhook` answers 400 (no signature) while
`https://makett.khe.ee/` still answers 302.

## Custom Login Page

Zero Trust → Reusable components → Custom pages → Access login page.
Applies to all Access-protected apps (dash, trips, status, stories, workshop, draft, makett).

| Field | Value |
|-------|-------|
| Organization's name | `KHE Homelab` |
| Logo URL | `https://khe.ee/logo.svg` (served by landing container, from khe-sites' built pages, which `sites-sync` fetches) |
| Header text | `Access limited to homelab owner.` |
| Message | `Sign in with your authorized email to receive a one-time code. All access attempts are logged.` |
| Background color | `#09090b` (matches landing page `--bg`) |

Logo is khe.ee's favicon, the family mark: a red building block with K, H and E on its three faces, one drawing for both themes. It is `mark.svg` from khe-ui's `@khelias/ui` package, which khe-sites' build copies to `/logo.svg` (khe-sites keeps no `src/landing/logo.svg`).

## WAF Custom Rules

Security → Security rules → Custom rules. Free plan: 5 rule slots, all in use.

| # | Name | Expression | Action | Purpose |
|---|------|-----------|--------|---------|
| 1 | Block known scanner paths | `(http.request.uri.path contains "/.env") or (.../.git/) or (.../wp-login) or (.../wp-admin) or (.../wp-content) or (.../xmlrpc.php) or (.../phpmyadmin) or (.../.aws/) or (.../.ssh/)` | Block | Drops WP/PHP/env scanner noise before origin |
| 2 | Challenge high-risk countries | `(ip.geoip.country in {"RU" "CN" "KP" "IR" "BY"}) and (http.host ne "khe.ee")` | Managed Challenge | CAPTCHA for bots; apex exempted so UptimeRobot still works |
| 3 | Challenge non-browser UAs on public apps | `(http.host in {"photos.khe.ee" "vault.khe.ee" "status.khe.ee"}) and (lower(http.user_agent) contains "curl"/"wget"/"python-requests"/"go-http-client"/"scrapy" or http.user_agent eq "")` | Managed Challenge | Stops naive scraper CLIs on the apps with their own login (status is also behind Access now); mobile apps send their own UAs so unaffected |
| 4 | Block Vaultwarden admin | `(http.host eq "vault.khe.ee") and starts_with(http.request.uri.path, "/admin")` | Block | The admin panel is never needed from the internet; LAN reaches it through NPM, which the tunnel never touches. `ADMIN_TOKEN` stays an argon2 hash as the second layer |
| 5 | Block TREK client registration and password reset | `http.host eq "trek.khe.ee" and (starts_with(lower(http.request.uri.path), "/oauth/register") or ... "/oauth/authorize" or ... "/api/auth/forgot-password" or ... "/api/auth/reset-password")` | Block | A stranger could register a client under any name and send a real approval link, and a reset link is printed in the log. The agent needs only `/oauth/token` and `/mcp`. A forgotten admin password is for the image's own `server/reset-admin.js` (not tried) |

Also enabled:
- Bot Fight Mode: ON (+ JS Detections). It challenged the GitHub runner, but
  not Stripe's webhook calls to `makett.khe.ee/api/stripe/webhook`, which
  reached the Worker on 2026-11-26 without any IP rule. If Stripe's
  dashboard ever shows 403 deliveries there, Bot Fight Mode is the first
  suspect; a zone IP Access Allow rule matches before it, but would let
  those addresses past every custom rule on every `khe.ee` host, and the
  dashboard creates the first one only through the API.
- Python's default client name gets 403 on this zone; a
  script that names itself in `User-Agent` gets through (seen 2026-12-13).
- AI crawlers (Security → Settings, the old "Block AI bots" toggle is gone):
  training crawlers disallowed (`ai_training`), AI search and the AI agents
  not blocked, `ai_user` only on ad pages, managed robots.txt on with no
  variant. Whether blocking Training also blocks search crawlers is not
  confirmed at the source; Security Insights still lists "no challenge for AI
  bots" on khe.ee, left as it is.
- Security Level: medium (the zone setting; the old "automated" slider is gone).
- Browser Integrity Check: ON. Leaked credentials detection: off (no
  zone login to protect). Managed Free ruleset: ON.
- An unexplained ruleset in the `http_response_firewall_custom` phase, named
  `rulesets-ams-production-...-pytest-...`, appeared on 2026-12-06 with two
  rules without an expression (log disabled, block enabled). It is not ours
  and not in the dashboard's rule list; left alone until its origin is known.

## Rate limiting rules

Security → Security rules → Rate limiting rules. Free plan: 1 rule, counted
per IP over a fixed 10 s period with a 10 s block, and the expression can
only use the path (no hostname). Optional; the nginx `limit_req` in
`services/apps/games/nginx.conf` is the per-visitor limit either way.

| Name | Expression | Threshold | Action | Purpose |
|------|-----------|-----------|--------|---------|
| Adventure API flood | `starts_with(http.request.uri.path, "/adventure/api/")` | 50 requests / 10 s | Block 10 s | Stops a flood at the edge before it reaches the tunnel. A family plays from one address: six phones and a TV made up to 35 requests in 10 s, and at the 10 that held until 2026-12-23 three phones were already refused while sitting down. Only games.khe.ee serves that path |

## In a flood

A public address drowned in requests (the site slow or down, the dashboard's
request count far above normal):

1. Open the `khe.ee` zone's overview and turn on **Under Attack Mode** in the
   Quick Actions sidebar
   ([Cloudflare's page](https://developers.cloudflare.com/fundamentals/reference/under-attack-mode/)).
   Every visitor then sees a short browser check first. Clients that run no
   JavaScript are expected to fail it: uptime probes may go red, and the switch
   covers every host of the zone, so the Immich, Vaultwarden and TREK phone
   apps and any webhook into khe.ee are expected to stop too. If only one host
   is attacked, a configuration rule that sets the security level for it alone
   is the narrower way.
2. When the count is back to normal, turn the same switch off. It is a last
   resort, not a setting to leave on.

## SSL/TLS

SSL/TLS → Edge Certificates.

- Mode Full, minimum TLS 1.2 (was 1.0 until 2026-12-06), TLS 1.3 on.
- Always Use HTTPS: ON (zone-wide), turned on again on 2026-12-06: it had
  been off, and `http://games.khe.ee` answered 200. Every `http://` request
  gets a 301 to `https://` at the edge, before the tunnel.
- DNSSEC is off on purpose (a wrong DS record at the .ee registrar takes the
  zone down; decided 2026-12-06).
- HSTS is not set here, on purpose. khe.ee sends it from the landing nginx without
  `includeSubDomains`, so the apex policy does not pin LAN-only names;
  games.khe.ee and pages.khe.ee send their own.

## DNS

Zone: khe.ee
All *.khe.ee records are CNAME → tunnel (proxied), except `makett.khe.ee`
and `kuul.khe.ee`, Worker custom domains whose records Cloudflare manages for
the Workers `makett-preview` and `khe-kuul`, as `kuul-proov.khe.ee` is for `khe-kuul-proov`.
`www` is CNAME → `khe.ee` (proxied), handled by redirect rule below.
Mail is forwarded ([Mail](#mail)); `_dmarc` is `v=DMARC1; p=none; rua=mailto:<account
e-mail>;` (report address added 2026-12-06 in the DNS records, since the DMARC
Management page does not load). Every `*.khe.ee` CNAME above has a published route; none dangles.
Split-horizon: local DNS via per-host AdGuard rewrites (no wildcard) → 192.168.0.11.
Router DHCP DNS: 192.168.0.11 (AdGuard) ONLY — never advertise a secondary.
Clients race both servers in parallel (happy-eyeballs) and Cloudflare would
win most races, silently bypassing ad/tracker filtering. Upstream DoH
(Cloudflare and DNS4EU) happens inside AdGuard, not via DHCP. See
[operational-notes.md](../docs/operational-notes.md#adguard-home).

## Redirect Rules

Rules → Redirect Rules.

| Rule name    | Match                       | Action                                                       |
|--------------|-----------------------------|--------------------------------------------------------------|
| www to apex  | Hostname equals www.khe.ee  | 301 → `concat("https://khe.ee", http.request.uri.path)`, preserve query |

## Other settings

Read on 2026-12-06; left as they are.

- Browser Cache TTL 4 h (turns `no-cache` on `.js` into 4 h), cache level
  Standard (`aggressive` in the API), edge cache TTL 2 h; no cache, configuration or page
  rules.
- Web Analytics: three sites (`khe.ee`, `games.khe.ee`, `lallipall.ee`),
  automatic injection off on each, kept for their old numbers: since 2027-01-01 no
  page loads the beacon, and the content policy blocks it on all but the trips' pages.
- Notifications: the default billing budget alert and a tunnel health alert
  (all tunnels, account e-mail, set 2026-12-06), and "Expiring Access Service
  Token Alert" for every service token (`info@khe.ee`, set 2027-01-01); "Expiring
  Service Token Alert" and "Leaked Service Token Alert" stood there already. The Free plan offers no
  Universal SSL alert.
- Account: one member, Super Administrator. The user API reports two-factor
  authentication as off before 2026-12-06; since then a security key is
  registered (Profile → Authentication, two-factor Active). Login also works
  through Apple.
- Bot settings: bot fight mode and JavaScript detections on; AI training
  crawlers disallowed through the managed `robots.txt`; the AI-bot block
  rule itself is off (open question for the operator).

## API tokens

| Token | Scope | Used by |
|-------|-------|---------|
| Edit Cloudflare Workers | the `edge-fallback` template above | edge-fallback.yml |
| khe-makett preview deploy | Workers Scripts and Routes, above | khe-makett `ci.yml` |
| khe-geo tiles | R2 Object Read & Write on `taskukodu-geo3d`, above | khe-geo `tiles.yml` and `found.yml` (rare) |
| Edit zone DNS | DNS edit, `khe.ee`, created 2026-04-13 with the zone | nothing in this repo names it; last used 2026-11-19; kept |
| Grafana analytics (`cfat_`, account-owned) | Zone Analytics Read on `khe.ee` only, no R2 | Grafana's Cloudflare datasource, `CLOUDFLARE_ANALYTICS_TOKEN` in the VM's `grafana/.env` (created by the operator, not yet) |
| KHE Homelab Backup | account token, created 2026-04-18 | the offsite R2 bucket's token ([offsite-backup.md](offsite-backup.md)); the VM uses its S3 keys, which the token list does not count as use |

No token was deleted on 2026-12-06: rare jobs look unused, and only the
operator can put a repo secret back.
