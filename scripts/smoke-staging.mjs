// Hosted smoke test with disposable, already-confirmed accounts and synthetic data. It drives both client paths:
// direct to the API with a bearer token (as iOS does) and through the web proxy with cookies (as browsers do).
// Usage: BARYA_STAGING_API=https://… BARYA_STAGING_WEB=https://… SMOKE_EMAIL_A=… SMOKE_EMAIL_B=… SMOKE_PASSWORD=…
//        node scripts/smoke-staging.mjs [--rate-limit | --delete-accounts]
// --rate-limit runs only the limit checks, which lock the test accounts' sign-in for five minutes.
// --delete-accounts ends the run by deleting both disposable accounts (A directly with its code, B through the proxy).
import assert from "node:assert/strict";
import { createHmac, randomUUID } from "node:crypto";

const api = process.env.BARYA_STAGING_API, web = process.env.BARYA_STAGING_WEB;
const emailA = process.env.SMOKE_EMAIL_A, emailB = process.env.SMOKE_EMAIL_B, password = process.env.SMOKE_PASSWORD;
assert.ok(api && web && emailA && emailB && password, "Set BARYA_STAGING_API, BARYA_STAGING_WEB, SMOKE_EMAIL_A, SMOKE_EMAIL_B and SMOKE_PASSWORD.");
const today = new Date().toISOString().slice(0, 10);
const step = (name) => console.log(`pass  ${name}`);

async function direct(method, path, token, body, headers = {}) {
  const response = await fetch(new URL(path, api), {
    method, body: body === undefined ? undefined : JSON.stringify(body), signal: AbortSignal.timeout(90_000),
    headers: { "Content-Type": "application/json", ...(token ? { Authorization: `Bearer ${token}` } : {}), ...headers },
  });
  return { status: response.status, body: await response.json().catch(() => ({})) };
}
const signIn = (email, secret = password, headers) => direct("POST", "/v1/session", undefined, { email, password: secret }, headers);

/** A browser session through the web proxy: cookies kept by hand, writes carry the page's origin and owner. */
async function browser(email) {
  const jar = new Map();
  async function call(method, path, body) {
    const response = await fetch(new URL(`/api/${path}`, web), {
      method, body: body === undefined ? undefined : JSON.stringify(body), redirect: "manual", signal: AbortSignal.timeout(90_000),
      headers: {
        "Content-Type": "application/json", origin: new URL(web).origin, ...(jar.has("barya-owner") ? { "x-barya-user": jar.get("barya-owner") } : {}),
        cookie: [...jar].map(([name, value]) => `${name}=${value}`).join("; "),
      },
    });
    for (const cookie of response.headers.getSetCookie()) {
      const [pair] = cookie.split(";");
      const [name, value] = [pair.slice(0, pair.indexOf("=")), pair.slice(pair.indexOf("=") + 1)];
      if (value) jar.set(name, value); else jar.delete(name);
    }
    return { status: response.status, body: await response.json().catch(() => ({})) };
  }
  const session = await call("POST", "session", { email, password });
  assert.equal(session.status, 200, `web sign-in: ${JSON.stringify(session.body)}`);
  assert.ok(jar.has("barya-access") && jar.has("barya-owner"), "the proxy set session cookies");
  return call;
}

async function change(read, write, draft) {
  for (let attempt = 0; attempt < 3; attempt++) {
    const response = await write({ id: randomUUID(), expectedVersion: (await read()).version, ...draft });
    if (response.status === 200) return response;
    assert.equal(response.status, 409, JSON.stringify(response.body));
  }
  throw new Error("The wallet stayed busy.");
}

/** RFC 6238 code from a base32 key; each call waits for a window not used before. */
let lastWindow = 0;
async function totp(key) {
  while (Math.floor(Date.now() / 30000) <= lastWindow) await new Promise((resolve) => setTimeout(resolve, 500));
  lastWindow = Math.floor(Date.now() / 30000);
  const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
  let bits = "";
  for (const char of key.replace(/\s|=/g, "").toUpperCase()) bits += alphabet.indexOf(char).toString(2).padStart(5, "0");
  const counter = Buffer.alloc(8);
  counter.writeBigUInt64BE(BigInt(lastWindow));
  const sum = createHmac("sha1", Buffer.from(bits.match(/.{8}/g).map((byte) => parseInt(byte, 2)))).update(counter).digest();
  const offset = sum[sum.length - 1] & 15;
  return String((sum.readUInt32BE(offset) & 0x7fffffff) % 1_000_000).padStart(6, "0");
}

if (process.argv.includes("--rate-limit")) {
  // Wrong passwords reach 429 within the per-account limit (five per address) even when every attempt claims a
  // different X-Forwarded-For; then the proxy path is limited for the same visitor. Direct and proxied attempts
  // share the visitor's per-address budget, so the second phase may stop sooner.
  const statuses = [];
  for (let attempt = 0; attempt < 8 && statuses.at(-1) !== 429; attempt++) {
    statuses.push((await signIn(emailB, "wrong password attempt", { "X-Forwarded-For": `198.51.100.${attempt + 1}` })).status);
  }
  assert.ok(statuses.at(-1) === 429 && statuses.length <= 6 && statuses.slice(0, -1).every((status) => status === 401), `direct: ${statuses}`);
  step(`direct sign-in limit holds against forged X-Forwarded-For (${statuses.join(" ")})`);
  const nobody = `nobody-${Date.now()}@barya.test`, proxied = [];
  for (let attempt = 0; attempt < 8 && proxied.at(-1) !== 429; attempt++) {
    const response = await fetch(new URL("/api/session", web), {
      method: "POST", headers: { "Content-Type": "application/json", origin: new URL(web).origin },
      body: JSON.stringify({ email: nobody, password: "wrong password attempt" }),
    });
    proxied.push(response.status);
  }
  assert.ok(proxied.at(-1) === 429 && proxied.length <= 6, `web: ${proxied}`);
  step(`web proxy sign-in limit (${proxied.join(" ")})`);
  process.exit(0);
}

// Direct path (iOS): asymmetric token, verified locally by the API.
const a = await signIn(emailA);
assert.equal(a.status, 200, JSON.stringify(a.body));
const header = JSON.parse(Buffer.from(a.body.accessToken.split(".")[0], "base64url"));
assert.equal(header.alg, "ES256");
assert.equal((await direct("GET", "/v1/me", a.body.accessToken)).body.email, emailA);
step("direct sign-in issues an ES256 session the API accepts");

// Web path, then synchronisation both ways between the two clients on one account.
const webA = await browser(emailA);
const readWeb = async () => (await webA("GET", "wallet")).body;
const readDirect = async () => (await direct("GET", "/v1/wallet", a.body.accessToken)).body;
const name = `Staging smoke ${Date.now()}`;
await change(readWeb, (body) => webA("POST", "wallet/mutations", body), { kind: "account", name, accountKind: "chequing", currency: "CAD", date: today, amount: "100.00" });
const account = (await readDirect()).accounts.find((item) => item.name === name);
assert.ok(account, "an account created through the web proxy appears on the direct path");
await change(readDirect, (body) => direct("POST", "/v1/wallet/mutations", a.body.accessToken, body),
  { kind: "expense", accountId: account.id, amount: "12.34", currency: "CAD", date: today, description: "Staging smoke coffee" });
assert.ok((await readWeb()).entries.some((entry) => entry.description === "Staging smoke coffee"), "a direct change appears through the web proxy");
step("changes sync both ways between the web proxy and the direct path");

// Tenant isolation: another account neither sees nor writes to this wallet.
const b = await signIn(emailB);
assert.equal(b.status, 200);
const walletB = (await direct("GET", "/v1/wallet", b.body.accessToken)).body;
assert.ok(!walletB.accounts.some((item) => item.id === account.id), "account B cannot see account A's records");
const intrusion = await direct("POST", "/v1/wallet/mutations", b.body.accessToken,
  { id: randomUUID(), expectedVersion: walletB.version, kind: "expense", accountId: account.id, amount: "1.00", currency: "CAD", date: today, description: "Cross-tenant" });
assert.ok(intrusion.status >= 400 && intrusion.status < 500, `a cross-tenant write got ${intrusion.status}`);
assert.ok(!(await readDirect()).entries.some((entry) => entry.description === "Cross-tenant"));
step(`another account can neither read nor write this wallet (${intrusion.status})`);
const webB = await browser(emailB);
await change(async () => (await webB("GET", "wallet")).body, (body) => webB("POST", "wallet/mutations", body),
  { kind: "account", name: "Staging sync account", accountKind: "savings", currency: "CAD", date: today, amount: "250.00" });
step("account B has a web-created account for the iOS check");

// Two-step verification: enrollment, then every session below assurance level 2 is refused, including existing ones.
const enrollment = await direct("POST", "/v1/account/mfa/enroll", a.body.accessToken, {});
assert.equal(enrollment.status, 200, JSON.stringify(enrollment.body));
const stepped = await direct("POST", "/v1/account/mfa/verify", a.body.accessToken, { factorId: enrollment.body.factorId, code: await totp(enrollment.body.secret) });
assert.equal(stepped.status, 200, JSON.stringify(stepped.body));
// Supabase ends the account's lower-assurance sessions when the factor is verified; either way the session is refused.
assert.ok([401, 403].includes((await webA("GET", "wallet")).status), "the earlier web session is refused");
const again = await signIn(emailA);
assert.equal(again.body.user.mfa, "required");
const refused = await direct("GET", "/v1/wallet", again.body.accessToken);
assert.equal(refused.status, 403);
assert.equal(refused.body.code, "mfa_required");
assert.equal((await direct("POST", "/v1/account/mfa/verify", again.body.accessToken, { code: "000000" })).body.code, "invalid_code");
const second = await direct("POST", "/v1/account/mfa/verify", again.body.accessToken, { code: await totp(enrollment.body.secret) });
assert.equal(second.status, 200);
assert.equal((await direct("GET", "/v1/wallet", second.body.accessToken)).status, 200);
step("two-step verification refuses first-level sessions (direct and web) until the code is entered");

// Revocation: signing out ends that session at once; signing out everywhere ends the others too.
assert.equal((await direct("POST", "/v1/session/logout", second.body.accessToken)).status < 300, true);
assert.equal((await direct("GET", "/v1/me", second.body.accessToken)).status, 401);
const other = await signIn(emailB);
assert.equal((await direct("POST", "/v1/account/sessions/revoke", b.body.accessToken, { scope: "global" })).status, 200);
assert.equal((await direct("GET", "/v1/me", other.body.accessToken)).status, 401);
assert.equal((await direct("GET", "/v1/me", b.body.accessToken)).status, 401);
assert.equal((await webB("GET", "wallet")).status, 401, "the web session for B ended too");
step("sign-out and sign-out everywhere revoke sessions immediately on both paths");

if (process.argv.includes("--delete-accounts")) {
  const signedA = await signIn(emailA);
  const steppedA = await direct("POST", "/v1/account/mfa/verify", signedA.body.accessToken, { code: await totp(enrollment.body.secret) });
  assert.equal(steppedA.status, 200, JSON.stringify(steppedA.body));
  const deletedA = await direct("POST", "/v1/account/delete", steppedA.body.accessToken, { confirm: "delete" });
  assert.equal(deletedA.status, 200, JSON.stringify(deletedA.body));
  const deletedB = await (await browser(emailB))("POST", "account/delete", { confirm: "delete" });
  assert.equal(deletedB.status, 200, JSON.stringify(deletedB.body));
  for (const email of [emailA, emailB]) assert.equal((await signIn(email)).status, 401, `${email} still signs in`);
  step("both disposable accounts are deleted, directly and through the web proxy");
}
console.log("All smoke checks passed.");
