// Run inside the umami container by post-deploy.sh.
const API = "http://127.0.0.1:3000/api";
const FIRST_PASSWORD = "umami"; // what every new Umami has
const password = process.env.UMAMI_ADMIN_PASSWORD;

async function call(path, { token, body } = {}) {
  const response = await fetch(API + path, {
    method: body ? "POST" : "GET",
    headers: { "Content-Type": "application/json", ...(token && { Authorization: `Bearer ${token}` }) },
    body: body && JSON.stringify(body),
  });
  return { ok: response.ok, status: response.status, data: await response.json().catch(() => null) };
}
/** A token, or nothing when the password is wrong or a second factor is asked for. Any other answer stops the deploy. */
async function login(secret) {
  const { ok, status, data } = await call("/auth/login", { body: { username: "admin", password: secret } });
  if (!ok && status !== 401) throw new Error(`signing in answered ${status}`);
  return data?.token;
}

const first = await login(FIRST_PASSWORD);
if (first) {
  const changed = await call("/me/password", { token: first, body: { currentPassword: FIRST_PASSWORD, newPassword: password } });
  if (!changed.ok) throw new Error(`the first password was not changed: ${changed.status}`);
  console.log("umami: first password replaced");
}

const token = await login(password);
if (!token) {
  // The operator has set a password or a second factor of their own.
  console.log("umami: the password in .env no longer signs in, so sites.json was not compared");
  process.exit(0);
}
for (const [domain, id] of Object.entries(JSON.parse(process.env.SITES))) {
  const found = await call(`/websites/${id}`, { token });
  if (!found.ok) throw new Error(`${domain}: looking it up answered ${found.status}`);
  // An admin gets 200 and null for a site that is not there.
  if (found.data?.id) continue;
  const made = await call("/websites", { token, body: { id, name: domain, domain } });
  if (!made.ok) throw new Error(`${domain} was not made: ${made.status}`);
  console.log(`umami: made ${domain}`);
}
