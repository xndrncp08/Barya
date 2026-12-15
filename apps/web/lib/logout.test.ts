import assert from "node:assert/strict";
import { test } from "node:test";
import { NextRequest } from "next/server";
import { POST } from "../app/api/[...path]/route";

const owner = "00000000-0000-4000-8000-000000000001";
const renewed = { accessToken: "renewed", refreshToken: "rotated", user: { id: owner } };

test("logout revokes only the current session and always clears local cookies", async (t) => {
  const previous = process.env.BARYA_API_URL;
  process.env.BARYA_API_URL = "https://api.example.test";
  t.after(() => {
    if (previous === undefined) delete process.env.BARYA_API_URL;
    else process.env.BARYA_API_URL = previous;
  });
  const cases = [
    { name: "current token", replies: [[200, { signedOut: true }]], revoked: true },
    { name: "expired token", replies: [[401, {}], [200, renewed], [200, { signedOut: true }]], revoked: true },
    { name: "expired cookie", access: false, replies: [[200, renewed], [200, { signedOut: true }]], revoked: true },
    { name: "invalid refresh", replies: [[401, {}], [401, {}]], revoked: true },
    { name: "refresh outage", replies: [[401, {}], [503, {}]], revoked: false },
    { name: "refresh limited", replies: [[401, {}], [429, {}]], revoked: false },
    { name: "wrong owner", replies: [[401, {}], [200, { ...renewed, user: { id: "another-owner" } }]], revoked: false },
    { name: "provider outage", replies: [[503, {}]], revoked: false },
    { name: "negative acknowledgement", replies: [[200, { signedOut: false }]], revoked: false },
    { name: "missing acknowledgement", replies: [[200, {}]], revoked: false },
    { name: "network failure", replies: [], revoked: false },
  ];
  for (const c of cases) await t.test(c.name, async (t) => {
    const calls: { path: string; token: string | null }[] = [];
    t.mock.method(globalThis, "fetch", async (url: URL, options: RequestInit) => {
      const reply = c.replies[calls.length];
      calls.push({ path: url.pathname, token: new Headers(options.headers).get("Authorization") });
      if (!reply) throw new TypeError("offline");
      return Response.json(reply[1], { status: reply[0] as number });
    });
    const request = new NextRequest("https://barya.example.test/api/session/logout", {
      method: "POST", headers: { origin: "https://barya.example.test", cookie:
        `${c.access === false ? "" : "barya-access=old; "}barya-refresh=refresh; barya-owner=${owner}` },
    });
    const response = await POST(request, { params: Promise.resolve({ path: ["session", "logout"] }) });
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), { signedOut: true, revoked: c.revoked });
    assert.equal(response.headers.get("cache-control"), "no-store");
    for (const name of ["barya-access", "barya-refresh", "barya-owner"]) {
      const cookie = response.cookies.get(name)!;
      assert.equal(cookie.value, "");
      assert.equal(cookie.maxAge, 0);
      assert.equal(cookie.httpOnly, true);
      assert.equal(cookie.secure, true);
    }
    assert.equal(calls.length, Math.max(1, c.replies.length));
    assert.equal(calls[0].path, c.access === false ? "/v1/session" : "/v1/session/logout");
    for (const call of calls) {
      if (call.path === "/v1/session") assert.equal(call.token, null);
      else assert.equal(call.token, call === calls[0] && c.access !== false ? "Bearer old" : "Bearer renewed");
    }
  });
});

test("cross-origin logout cannot revoke a session or clear cookies", async (t) => {
  t.mock.method(globalThis, "fetch", () => { assert.fail("unexpected upstream call"); });
  const request = new NextRequest("https://barya.example.test/api/session/logout", {
    method: "POST", headers: { origin: "https://elsewhere.example" },
  });
  const response = await POST(request, { params: Promise.resolve({ path: ["session", "logout"] }) });
  assert.equal(response.status, 403);
  assert.equal(response.headers.get("set-cookie"), null);
});

test("password and MFA requests never substitute another tab's credentials", async (t) => {
  const previous = process.env.BARYA_API_URL;
  process.env.BARYA_API_URL = "https://api.example.test";
  t.after(() => {
    if (previous === undefined) delete process.env.BARYA_API_URL;
    else process.env.BARYA_API_URL = previous;
  });
  const other = "00000000-0000-4000-8000-000000000002";
  const calls: [string, string | null][] = [];
  t.mock.method(globalThis, "fetch", async (url: URL, options: RequestInit) => {
    calls.push([url.pathname, new Headers(options.headers).get("Authorization")]);
    return Response.json({ ...renewed, user: { id: other }, expiresIn: 1800 });
  });
  async function post(path: string, id: string, reset = true) {
    const request = new NextRequest("https://barya.example.test/api/" + path, {
      method: "POST", body: "{}", headers: { origin: "https://barya.example.test", "content-type": "application/json",
        "x-barya-user": id, cookie: `barya-access=active; barya-owner=${owner}${reset ? "; barya-reset=" + other + "%3Areset" : ""}` },
    });
    return POST(request, { params: Promise.resolve({ path: path.split("/") }) });
  }
  for (const path of ["password", "mfa"]) {
    assert.equal((await post("account/recovery/" + path, owner)).status, 410);
    assert.equal((await post("account/recovery/" + path, other, false)).status, 410);
    const response = await post("account/recovery/" + path, other);
    assert.equal(response.status, 200);
    assert.equal(response.cookies.has("barya-access"), false);
  }
  assert.equal((await post("account/password", other)).status, 401);
  assert.equal((await post("account/password", owner)).status, 200);
  assert.deepEqual(calls, [
    ["/v1/account/password", "Bearer reset"], ["/v1/account/mfa/verify", "Bearer reset"], ["/v1/account/password", "Bearer active"],
  ]);
});
