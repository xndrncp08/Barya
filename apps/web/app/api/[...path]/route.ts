import { createHmac } from "node:crypto";
import { isIP } from "node:net";
import { NextRequest, NextResponse } from "next/server";
import { z } from "zod";
import type { components } from "../../../../../packages/generated-clients/typescript/schema";

type Session = components["schemas"]["Session"];
type User = components["schemas"]["User"];
const accessCookie = "barya-access";
const refreshCookie = "barya-refresh";
const ownerCookie = "barya-owner";
// A recovery link's access token, readable only by the password route, so a recovered visitor must choose a
// new password before the workspace opens.
const resetCookie = "barya-reset";
const options = { httpOnly: true, sameSite: "lax", path: "/" } as const;
const login = z.object({ email: z.email().max(254), password: z.string().min(1).max(1024) });
const tokenLifetime = 60 * 60 * 24 * 14;

function result(data: unknown, status = 200) {
  return NextResponse.json(data, { status, headers: { "Cache-Control": "no-store" } });
}

function error(code: string, message: string, status: number) {
  return result({ code, message }, status);
}

// Signs the visitor's address for the API's per-client auth limits. Set BARYA_PROXY_SECRET only on a
// platform that overwrites X-Forwarded-For at its edge (Vercel does); elsewhere the header is spoofable.
function clientProof(request: NextRequest): Record<string, string> {
  const secret = process.env.BARYA_PROXY_SECRET;
  const ip = request.headers.get("x-real-ip") ?? request.headers.get("x-forwarded-for")?.split(",")[0].trim();
  if (!secret || !ip || !isIP(ip)) return {};
  const time = String(Math.floor(Date.now() / 1000));
  return {
    "X-Barya-Client-IP": ip, "X-Barya-Client-Time": time,
    "X-Barya-Client-Proof": createHmac("sha256", secret).update(`${ip}\n${time}`).digest("hex"),
  };
}

function endpoint(path: string, token?: string, body?: string, client: Record<string, string> = {}) {
  const base = process.env.BARYA_API_URL;
  if (!base) throw new Error("BARYA_API_URL is required");
  return fetch(new URL(path, base), {
    method: body === undefined ? "GET" : "POST",
    headers: {
      ...client,
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
      ...(body === undefined ? {} : { "Content-Type": "application/json" }),
    },
    body,
    cache: "no-store",
    redirect: "error",
    signal: AbortSignal.timeout(8000),
  });
}

async function revokeSession(request: NextRequest): Promise<boolean> {
  async function confirmed(response: Response): Promise<boolean> {
    return response.ok && (await response.json())?.signedOut === true;
  }
  const access = request.cookies.get(accessCookie)?.value;
  if (access) {
    const revoked = await endpoint("/v1/session/logout", access, "{}");
    if (revoked.status !== 401) return confirmed(revoked);
  }
  const refreshToken = request.cookies.get(refreshCookie)?.value;
  if (!refreshToken) return !access;
  const refreshed = await endpoint("/v1/session", undefined, JSON.stringify({ refreshToken }), clientProof(request));
  if (!refreshed.ok) return refreshed.status === 401;
  const session = await refreshed.json() as Session;
  if (session.user.id !== request.cookies.get(ownerCookie)?.value) return false;
  return confirmed(await endpoint("/v1/session/logout", session.accessToken, "{}"));
}

function cookies(response: NextResponse, session: Session, secure: boolean) {
  response.cookies.set(accessCookie, session.accessToken, { ...options, secure, maxAge: session.expiresIn });
  response.cookies.set(refreshCookie, session.refreshToken, { ...options, secure, maxAge: tokenLifetime });
  response.cookies.set(ownerCookie, session.user.id, { ...options, secure, maxAge: tokenLifetime });
}

async function translate(upstream: Response) {
  return result(await upstream.json(), upstream.status);
}

async function requestBody(request: NextRequest) {
  if (!request.headers.get("content-type")?.startsWith("application/json")) return null;
  if (Number(request.headers.get("content-length")) > 65536) return null;
  const reader = request.body?.getReader();
  if (!reader) return null;
  const decoder = new TextDecoder();
  let text = "";
  let bytes = 0;
  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      bytes += value.byteLength;
      if (bytes > 65536) {
        await reader.cancel();
        return null;
      }
      text += decoder.decode(value, { stream: true });
    }
    return text + decoder.decode();
  } finally {
    reader.releaseLock();
  }
}

async function handle(request: NextRequest, context: { params: Promise<{ path: string[] }> }) {
  const path = (await context.params).path.join("/");
  const write = request.method === "POST";
  if (write) {
    const origin = request.headers.get("origin");
    const host = request.headers.get("host");
    if (!origin || (origin !== request.nextUrl.origin && origin !== `https://${host}` && origin !== `http://${host}`)) {
      return error("origin_rejected", "This request must come from Barya.", 403);
    }
  }

  try {
    // Free hosting puts an idle API to sleep and takes up to a minute to wake it. The sign-in screen asks for this
    // as it opens, so the API is awake by the time the person submits.
    if (path === "health" && !write) {
      const upstream = await fetch(new URL("/healthz", process.env.BARYA_API_URL), { cache: "no-store", redirect: "error", signal: AbortSignal.timeout(55000) });
      return new NextResponse(null, { status: upstream.ok ? 204 : 503 });
    }
    const secure = request.nextUrl.protocol === "https:" ||
      process.env.VERCEL === "1" || request.headers.get("x-forwarded-proto") === "https";
    if (path === "session/logout" && write) {
      const revoked = await revokeSession(request).catch(() => false);
      const response = result({ signedOut: true, revoked });
      for (const name of [accessCookie, refreshCookie, ownerCookie]) {
        response.cookies.set(name, "", { ...options, secure, maxAge: 0 });
      }
      return response;
    }
    if (path === "session" && write) {
      const body = await requestBody(request);
      let parsed: unknown;
      try { parsed = JSON.parse(body ?? ""); } catch { return error("invalid_request", "Enter your email and password.", 400); }
      const credentials = login.safeParse(parsed);
      if (!credentials.success) return error("invalid_request", "Enter your email and password.", 400);
      const upstream = await endpoint("/v1/session", undefined, JSON.stringify(credentials.data), clientProof(request));
      if (!upstream.ok) return await translate(upstream);
      const session = await upstream.json() as Session;
      const response = result(session.user);
      cookies(response, session, secure);
      return response;
    }
    if ((path === "account" || path === "account/resend" || path === "account/recover") && write) {
      const body = await requestBody(request);
      if (body === null) return error("invalid_request", "The request must contain a small JSON body.", 400);
      return await translate(await endpoint(`/v1/${path}`, undefined, body, clientProof(request)));
    }
    if (path === "account/verify" && write) {
      const body = await requestBody(request);
      if (body === null) return error("invalid_request", "This link is incomplete. Open the latest email from Barya.", 400);
      const upstream = await endpoint("/v1/account/verify", undefined, body, clientProof(request));
      if (!upstream.ok) return await translate(upstream);
      const verified = await upstream.json() as Session & { recovery: boolean };
      if (verified.recovery) {
        const response = result({ recovery: true, email: verified.user.email, mfa: verified.user.mfa });
        response.cookies.set(resetCookie, verified.accessToken, { ...options, path: "/api/account", secure, maxAge: Math.min(verified.expiresIn, 900) });
        return response;
      }
      const response = result({ recovery: false, user: verified.user });
      cookies(response, verified, secure);
      return response;
    }
    if (path === "account/password" && write) {
      const reset = request.cookies.get(resetCookie)?.value;
      const token = reset ?? request.cookies.get(accessCookie)?.value;
      if (!token) return error("link_expired", "This reset link has expired. Request a new one.", 410);
      const body = await requestBody(request);
      if (body === null) return error("invalid_request", "Enter a new password.", 400);
      const upstream = await endpoint("/v1/account/password", token, body);
      if (upstream.status === 401) return reset ? error("link_expired", "This reset link has expired. Request a new one.", 410) : error("unauthorized", "Sign in again to continue.", 401);
      const response = await translate(upstream);
      // A new password ends every session, this browser's included.
      if (upstream.ok) for (const name of [resetCookie, accessCookie, refreshCookie, ownerCookie]) {
        response.cookies.set(name, "", { ...options, ...(name === resetCookie ? { path: "/api/account" } : {}), secure, maxAge: 0 });
      }
      return response;
    }
    if ((path === "account/reauthenticate" || path === "account/mfa/verify") && write) {
      // During recovery the step-up stays on the reset cookie, so the workspace still opens only after a new password.
      const reset = path === "account/mfa/verify" && !request.cookies.get(accessCookie) ? request.cookies.get(resetCookie)?.value : undefined;
      const token = reset ?? request.cookies.get(accessCookie)?.value;
      if (!token) return error("unauthorized", "Sign in again to continue.", 401);
      const body = await requestBody(request);
      if (body === null) return error("invalid_request", "Enter the code from your authenticator app.", 400);
      const upstream = await endpoint(`/v1/${path}`, token, body, clientProof(request));
      if (!upstream.ok) return await translate(upstream);
      const stepped = await upstream.json() as Session;
      const response = result(stepped.user);
      if (reset) response.cookies.set(resetCookie, stepped.accessToken, { ...options, path: "/api/account", secure, maxAge: Math.min(stepped.expiresIn, 900) });
      else cookies(response, stepped, secure);
      return response;
    }
    if (path === "account/sessions/revoke" && write) {
      const token = request.cookies.get(accessCookie)?.value;
      if (!token) return error("unauthorized", "Sign in again to continue.", 401);
      const body = await requestBody(request);
      if (body === null) return error("invalid_request", "Choose other devices or every device.", 400);
      const upstream = await endpoint("/v1/account/sessions/revoke", token, body);
      const response = await translate(upstream);
      if (upstream.ok && JSON.parse(body).scope === "global") {
        for (const name of [accessCookie, refreshCookie, ownerCookie]) response.cookies.set(name, "", { ...options, secure, maxAge: 0 });
      }
      return response;
    }
    if (path === "account/delete" && write) {
      const token = request.cookies.get(accessCookie)?.value;
      const owner = request.cookies.get(ownerCookie)?.value;
      if (!token || !owner || request.headers.get("x-barya-user") !== owner) return error("unauthorized", "Sign in again to continue.", 401);
      const body = await requestBody(request);
      if (body === null) return error("invalid_request", "Confirm that you want to delete your account.", 400);
      const upstream = await endpoint("/v1/account/delete", token, body);
      const outcome = await upstream.json();
      const response = result(outcome, upstream.status);
      // Deletion ends every session before erasing, so an incomplete deletion has already ended this one.
      if (upstream.ok || outcome?.code === "deletion_incomplete") {
        for (const name of [accessCookie, refreshCookie, ownerCookie]) response.cookies.set(name, "", { ...options, secure, maxAge: 0 });
      }
      return response;
    }
    if (path === "session/sample" && write) {
      const token = process.env.BARYA_DEMO_TOKEN;
      const loopback = ["localhost", "127.0.0.1", "[::1]"].includes(request.nextUrl.hostname);
      if (!loopback || !token || process.env.BARYA_ENABLE_DEMO !== "1" || process.env.VERCEL === "1") {
        return error("not_found", "This route is unavailable.", 404);
      }
      const upstream = await endpoint("/v1/me", token);
      if (!upstream.ok) return await translate(upstream);
      const user = await upstream.json() as User;
      const response = result(user);
      response.cookies.set(accessCookie, token, { ...options, secure, maxAge: 86400 });
      response.cookies.set(refreshCookie, "", { ...options, secure, maxAge: 0 });
      response.cookies.set(ownerCookie, user.id, { ...options, secure, maxAge: 86400 });
      return response;
    }

    if (!((path === "me" || path === "wallet" || path === "wallet/changes" || path === "wallet/feed" || path === "account/security" || path === "account/export") && !write) &&
        !((path === "account/mfa/enroll" || path === "account/mfa/remove") && write) &&
        !((path === "wallet/mutations" || path === "scenarios/preview" || path === "wallet/reconciliation/preview" || path === "forecast" ||
          path === "paycheques/review" || path === "statements/parse" ||
          path === "multiverse/evaluate" || path === "decisions/evaluate" || path === "replay" || path === "pulse" || path === "black-box" || path === "flight-plan" || path === "inbox" || path === "autopilot/run") && write)) {
      return error("not_found", "This route is unavailable.", 404);
    }
    const owner = request.cookies.get(ownerCookie)?.value;
    const intendedOwner = request.headers.get("x-barya-user");
    if (path !== "me" && (!owner || intendedOwner !== owner)) {
      return error("account_changed", "Sign in to sync this workspace.", 401);
    }

    const suffix = path === "wallet/changes" || path === "wallet/feed" ? request.nextUrl.search : "";
    const body = write ? await requestBody(request) : undefined;
    if (body === null) return error("invalid_request", "The request must contain a small JSON body.", 400);
    const access = request.cookies.get(accessCookie)?.value;
    const upstream = access ? await endpoint(`/v1/${path}${suffix}`, access, body) : undefined;
    if (upstream && upstream.status !== 401) return await translate(upstream);

    const refreshToken = request.cookies.get(refreshCookie)?.value;
    if (!refreshToken) return error("unauthorized", "Sign in to access your workspace.", 401);
    const refreshed = await endpoint("/v1/session", undefined, JSON.stringify({ refreshToken }), clientProof(request));
    if (!refreshed.ok) {
      if (refreshed.status === 429 || refreshed.status >= 500) return await translate(refreshed);
      return error("unauthorized", "Your session has expired. Sign in again to sync.", 401);
    }
    const session = await refreshed.json() as Session;
    if (session.user.id !== owner) return error("account_changed", "Sign in again to access your workspace.", 401);
    const response = path === "me" ? result(session.user) :
      await translate(await endpoint(`/v1/${path}${suffix}`, session.accessToken, body));
    cookies(response, session, secure);
    return response;
  } catch {
    return error("service_unavailable", "Barya could not reach the financial service.", 503);
  }
}

// Room for the health request to wait out a cold start; every other upstream call stops after 8 seconds.
export const maxDuration = 60;
export const GET = handle;
export const POST = handle;
