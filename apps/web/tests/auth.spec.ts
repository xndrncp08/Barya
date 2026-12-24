import { createHmac } from "node:crypto";
import { readFile } from "node:fs/promises";
import { expect, test, type Page } from "@playwright/test";
import { axe, capture } from "./support";

// Runs against a local Supabase stack: `BARYA_LOCAL_AUTH=supabase scripts/with-local-wallet.sh npx playwright test tests/auth.spec.ts`.
const mailpit = process.env.MAILPIT_URL;
test.skip(!mailpit, "Set MAILPIT_URL and run the API in BARYA_LOCAL_AUTH=supabase mode.");

async function latestLink(email: string, type: "signup" | "recovery", after = 0) {
  for (let attempt = 0; attempt < 60; attempt++) {
    const search = await (await fetch(`${mailpit}/api/v1/search?query=${encodeURIComponent(`to:"${email}"`)}`)).json() as { messages: { ID: string }[] };
    // Security notifications arrive alongside link emails, so check each new message, newest first.
    for (const { ID } of search.messages.slice(0, search.messages.length - after)) {
      const message = await (await fetch(`${mailpit}/api/v1/message/${ID}`)).json() as { HTML: string };
      const match = /token_hash=([A-Za-z0-9_-]+)(?:&amp;|&)type=(signup|recovery)/.exec(message.HTML);
      if (match && match[2] === type) return { path: `/auth/confirm?token_hash=${match[1]}&type=${type}`, count: search.messages.length };
    }
    await new Promise((resolve) => setTimeout(resolve, 300));
  }
  throw new Error(`No ${type} email reached ${email}`);
}

/** Follows Supabase's /verify as a browser would and returns where it sends the person. */
async function follow(link: string) {
  return new URL((await fetch(link, { redirect: "manual" })).headers.get("location")!);
}

/**
 * A reset link from Supabase's built-in template, which signs in on Supabase and returns with the session in the
 * fragment. Made here rather than requested from Barya, it carries no grant.
 */
async function defaultLink(email: string) {
  const response = await fetch(`${process.env.SUPABASE_URL}/auth/v1/admin/generate_link`, {
    method: "POST", headers: { apikey: process.env.SUPABASE_SECRET_KEY!, "Content-Type": "application/json" },
    body: JSON.stringify({ type: "recovery", email }),
  });
  const { action_link: action } = await response.json() as { action_link: string };
  return { action, hash: (await follow(action)).hash };
}

async function signIn(page: Page, email: string, password: string) {
  await page.goto("/workspace");
  await page.getByRole("textbox", { name: "Email" }).fill(email);
  await page.getByLabel("Password", { exact: true }).fill(password);
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
}

test("creating an account validates inline, confirms by email and signs in", async ({ page }, info) => {
  const shoot = async (name: string) => { await capture(page, info.outputPath(name)); await page.setViewportSize({ width: 1280, height: 800 }); };
  const email = `web-${Date.now()}@barya.test`;
  const password = "Orbit-check-2026";
  await page.goto("/workspace");
  expect(await axe(page)).toEqual([]);
  await page.getByRole("button", { name: "Create an account" }).click();
  await expect(page.getByRole("heading", { name: "Create your account" })).toBeFocused();
  await page.getByRole("button", { name: "Create account" }).click();
  await expect(page.getByText("Enter your email address.")).toBeVisible();
  await page.getByRole("textbox", { name: "Email" }).fill("not-an-email");
  await page.getByLabel("Password", { exact: true }).fill("weakpass");
  await page.getByRole("button", { name: "Create account" }).click();
  await expect(page.getByText("Enter an email address like name@example.com.")).toBeVisible();
  await page.getByRole("textbox", { name: "Email" }).fill(email);
  await page.getByRole("button", { name: "Create account" }).click();
  await expect(page.getByText("Your password needs: at least 15 characters.")).toBeVisible();
  await page.getByLabel("Password", { exact: true }).fill(password);
  await expect(page.getByRole("list", { name: "Password requirements" }).locator("li.met")).toHaveCount(3);
  await page.getByLabel("Confirm password", { exact: true }).fill("Orbit-check-2027");
  await page.getByRole("button", { name: "Create account" }).click();
  await expect(page.getByText("The passwords do not match.")).toBeVisible();
  expect(await axe(page)).toEqual([]);
  await shoot("signup-errors");
  await page.getByLabel("Confirm password", { exact: true }).fill(password);
  await page.getByRole("button", { name: "Create account" }).click();
  await expect(page.getByRole("heading", { name: "Check your email" })).toBeVisible();
  await expect(page.getByText(`We sent a confirmation link to ${email}`)).toBeVisible();
  await expect(page.getByRole("button", { name: /Send again in \d+s/ })).toBeDisabled();
  expect(await axe(page)).toEqual([]);
  await shoot("check-email");
  await page.emulateMedia({ colorScheme: "dark" });
  await shoot("check-email-dark");
  await page.emulateMedia({ colorScheme: "light" });
  const confirm = await latestLink(email, "signup");

  // Before confirming, the right password asks for confirmation; a wrong one stays generic.
  await signIn(page, email, "Wrong-password-1");
  await expect(page.getByText("The email or password is not correct.")).toBeVisible();
  await signIn(page, email, password);
  await expect(page.getByText(/Confirm your email address to finish signing in/)).toBeVisible();
  await expect(page.getByRole("button", { name: "Send it again" })).toBeVisible();

  // Opening the link alone spends nothing, as when a mail scanner fetches it; the person confirms with a press.
  await page.goto(confirm.path);
  await expect(page.getByRole("heading", { name: "Confirm your email" })).toBeVisible();
  await page.reload();
  await page.getByRole("button", { name: "Confirm email address" }).click();
  await page.waitForURL("**/workspace");
  await expect(page.getByRole("heading", { name: "Set up your wallet" })).toBeVisible();
  expect(await axe(page)).toEqual([]);
  await shoot("first-run");
  await page.goto(confirm.path);
  await page.getByRole("button", { name: "Confirm email address" }).click();
  await expect(page.getByRole("heading", { name: "This link has expired" })).toBeVisible();
  expect(page.url()).not.toContain("token_hash");
  expect(await axe(page)).toEqual([]);
});

test("a reset link sets a new password and retires the old one", async ({ page, context }) => {
  const email = `reset-${Date.now()}@barya.test`;
  const password = "Orbit-check-2026";
  const next = "Payday-orbit-2027";
  await page.goto("/workspace");
  await page.getByRole("button", { name: "Create an account" }).click();
  await page.getByRole("textbox", { name: "Email" }).fill(email);
  await page.getByLabel("Password", { exact: true }).fill(password);
  await page.getByLabel("Confirm password", { exact: true }).fill(password);
  await page.getByRole("button", { name: "Create account" }).click();
  const confirm = await latestLink(email, "signup");
  await page.goto(confirm.path);
  await page.getByRole("button", { name: "Confirm email address" }).click();
  await page.waitForURL("**/workspace");
  await context.clearCookies();

  await page.goto("/workspace");
  await page.getByRole("button", { name: "Forgot password?" }).click();
  await expect(page.getByRole("heading", { name: "Reset your password" })).toBeFocused();
  await page.getByRole("textbox", { name: "Email" }).fill(email);
  await page.getByRole("button", { name: "Send reset link" }).click();
  await expect(page.getByText(`If ${email} belongs to a Barya account, a reset link is on its way.`)).toBeVisible();
  const reset = await latestLink(email, "recovery", confirm.count);

  await page.goto(reset.path);
  await page.getByRole("button", { name: "Continue" }).click();
  await expect(page.getByRole("heading", { name: "Choose a new password" })).toBeVisible();
  expect(await axe(page)).toEqual([]);
  await page.getByLabel("New password", { exact: true }).fill("weak");
  await page.getByRole("button", { name: "Update password" }).click();
  await expect(page.getByText("Your password needs: at least 15 characters.")).toBeVisible();
  await page.getByLabel("New password", { exact: true }).fill(next);
  await page.getByLabel("Confirm new password", { exact: true }).fill(next);
  await page.getByRole("button", { name: "Update password" }).click();
  await expect(page.getByRole("heading", { name: "Password updated" })).toBeVisible();

  await signIn(page, email, password);
  await expect(page.getByText("The email or password is not correct.")).toBeVisible();
  await signIn(page, email, next);
  await expect(page.getByRole("heading", { name: "Sign in to Barya" })).toHaveCount(0);
});

/** RFC 6238 code from a base32 key, as an authenticator app computes it; each call waits for an unused window. */
let lastWindow = 0;
async function totp(key: string) {
  while (Math.floor(Date.now() / 30000) === lastWindow) await new Promise((resolve) => setTimeout(resolve, 500));
  lastWindow = Math.floor(Date.now() / 30000);
  const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
  let bits = "";
  for (const char of key.replace(/\s|=/g, "").toUpperCase()) bits += alphabet.indexOf(char).toString(2).padStart(5, "0");
  const bytes = Buffer.from(bits.match(/.{8}/g)!.map((byte) => parseInt(byte, 2)));
  const counter = Buffer.alloc(8);
  counter.writeBigUInt64BE(BigInt(lastWindow));
  const sum = createHmac("sha1", bytes).update(counter).digest();
  const offset = sum[sum.length - 1] & 15;
  return String((sum.readUInt32BE(offset) & 0x7fffffff) % 1_000_000).padStart(6, "0");
}

async function openSecurity(page: Page) {
  await page.getByRole("button", { name: "Account" }).first().click();
  await page.getByRole("button", { name: "Security" }).click();
  await expect(page.getByRole("dialog", { name: "Security" })).toBeVisible();
}

test("two-step verification guards sign-in and its own removal", async ({ page }, info) => {
  test.setTimeout(360_000);
  const email = `twostep-${Date.now()}@barya.test`;
  let password = "orbit lantern river 2026";
  await page.goto("/workspace");
  await page.getByRole("button", { name: "Create an account" }).click();
  await page.getByRole("textbox", { name: "Email" }).fill(email);
  await page.getByLabel("Password", { exact: true }).fill(password);
  await page.getByLabel("Confirm password", { exact: true }).fill(password);
  await page.getByRole("button", { name: "Create account" }).click();
  const confirm = await latestLink(email, "signup");
  await page.goto(confirm.path);
  await page.getByRole("button", { name: "Confirm email address" }).click();
  await page.waitForURL("**/workspace");

  await openSecurity(page);
  const dialog = page.getByRole("dialog", { name: "Security" });
  await expect(dialog.getByText("Off", { exact: true })).toBeVisible();
  expect(await axe(page)).toEqual([]);
  await dialog.getByRole("button", { name: "Set up authenticator app" }).click();
  await dialog.getByLabel("Current password", { exact: true }).fill(password);
  await dialog.getByRole("button", { name: "Continue" }).click();
  const key = (await dialog.getByTestId("setup-key").textContent())!.replace(/\s/g, "");
  const qr = dialog.getByRole("img", { name: /QR code/ });
  await expect(qr).toBeVisible();
  await expect.poll(() => qr.evaluate((image: HTMLImageElement) => image.complete && image.naturalWidth > 0)).toBe(true);
  expect(await axe(page)).toEqual([]);
  await capture(page, info.outputPath("security-setup"), dialog);
  await dialog.getByLabel("Authenticator code").fill("000000");
  await dialog.getByRole("button", { name: "Turn on two-step verification" }).click();
  await expect(dialog.getByText(/That code didn't work/)).toBeVisible();
  await dialog.getByLabel("Authenticator code").fill(await totp(key));
  await dialog.getByRole("button", { name: "Turn on two-step verification" }).click();
  await expect(dialog.getByText("Two-step verification is on.", { exact: false })).toBeVisible();
  await expect(dialog.getByText("On", { exact: true })).toBeVisible();
  await page.keyboard.press("Escape");

  // A new sign-in stops at the code step, and protected data stays closed until the code is right.
  await page.getByRole("button", { name: "Account" }).first().click();
  await page.getByRole("button", { name: "Sign out" }).click();
  await signIn(page, email, password);
  await expect(page.getByRole("heading", { name: "Enter your verification code" })).toBeVisible();
  expect((await page.request.get("/api/wallet")).status()).not.toBe(200);
  await page.getByLabel("Verification code", { exact: true }).fill("123456");
  await page.getByRole("button", { name: "Continue" }).click();
  await expect(page.getByText(/That code didn't work/)).toBeVisible();
  await page.reload();
  await expect(page.getByRole("heading", { name: "Enter your verification code" })).toBeVisible();
  expect((await page.request.get("/api/wallet")).status()).not.toBe(200);
  await page.getByLabel("Verification code", { exact: true }).fill(await totp(key));
  await page.getByRole("button", { name: "Continue" }).click();
  await expect(page.getByRole("heading", { name: "Set up your wallet" })).toBeVisible();

  await page.getByRole("button", { name: "Account" }).first().click();
  await page.getByRole("button", { name: "Sign out" }).click();
  // A reset Barya sends still asks for the authenticator code, and its link works once.
  await page.goto("/workspace");
  await page.getByRole("button", { name: "Forgot password?" }).click();
  await page.getByRole("textbox", { name: "Email" }).fill(email);
  await page.getByRole("button", { name: "Send reset link" }).click();
  const reset = await latestLink(email, "recovery");
  await page.goto(reset.path);
  await page.getByRole("button", { name: "Continue" }).click();
  await expect(page.getByRole("heading", { name: "Choose a new password" })).toBeVisible();
  password = "orbit harbour lantern 2027";
  await page.getByLabel("New password", { exact: true }).fill(password);
  await page.getByLabel("Confirm new password", { exact: true }).fill(password);
  await page.getByLabel("Authenticator code").fill(await totp(key));
  await page.getByRole("button", { name: "Update password" }).click();
  await expect(page.getByRole("heading", { name: "Password updated" })).toBeVisible();
  await page.goto(reset.path);
  await page.getByRole("button", { name: "Continue" }).click();
  await expect(page.getByRole("heading", { name: "This link has expired" })).toBeVisible();

  // Supabase limits reset emails to one a minute and counts generated links, so these come after the emailed reset.
  // A default reset link Barya did not request is refused: it arrives on the home page, moves to the confirm page
  // without its session in the address bar, and carries no grant. The confirm page sends a grant from its address
  // with the session and clears both.
  await page.goto(`/${(await defaultLink(email)).hash}`);
  await expect(page.getByRole("heading", { name: "This link has expired" })).toBeVisible();
  expect(page.url()).not.toContain("refresh_token");
  const sent = page.waitForRequest((request) => request.url().includes("account/verify"));
  await page.goto(`/auth/confirm?grant=not-issued${(await defaultLink(email)).hash}`);
  expect((await sent).postDataJSON()).toMatchObject({ grant: "not-issued", type: "recovery" });
  await expect(page.getByRole("heading", { name: "This link has expired" })).toBeVisible();
  expect(page.url()).not.toContain("grant");
  await signIn(page, email, password);
  await page.getByLabel("Verification code", { exact: true }).fill(await totp(key));
  await page.getByRole("button", { name: "Continue" }).click();
  await expect(page.getByRole("heading", { name: "Set up your wallet" })).toBeVisible();

  // Removing the authenticator asks for the password and a current code.
  await openSecurity(page);
  await dialog.getByRole("button", { name: "Remove" }).click();
  await dialog.getByLabel("Current password", { exact: true }).fill(password);
  await dialog.getByLabel("Authenticator code").fill("111111");
  await dialog.getByRole("button", { name: "Remove authenticator" }).click();
  await expect(dialog.getByText(/That code didn't work/)).toBeVisible();
  await dialog.getByLabel("Current password", { exact: true }).fill(password);
  await dialog.getByLabel("Authenticator code").fill(await totp(key));
  await dialog.getByRole("button", { name: "Remove authenticator" }).click();
  await expect(dialog.getByText("Two-step verification is off.")).toBeVisible();

  await dialog.getByRole("button", { name: "Sign out everywhere" }).click();
  await dialog.getByRole("button", { name: "Confirm: sign out everywhere" }).click();
  await expect(page.getByText("Signed out on every device.")).toBeVisible();
  await expect(page.getByRole("heading", { name: "Sign in to Barya" })).toBeVisible();
});

test("Security downloads every record and deletes the account", async ({ page }) => {
  const email = `delete-${Date.now()}@barya.test`;
  const password = "orbit lantern river 2026";
  await page.goto("/workspace");
  await page.getByRole("button", { name: "Create an account" }).click();
  await page.getByRole("textbox", { name: "Email" }).fill(email);
  await page.getByLabel("Password", { exact: true }).fill(password);
  await page.getByLabel("Confirm password", { exact: true }).fill(password);
  await page.getByRole("button", { name: "Create account" }).click();
  const confirm = await latestLink(email, "signup");
  await page.goto(confirm.path);
  await page.getByRole("button", { name: "Confirm email address" }).click();
  await page.waitForURL("**/workspace");

  await openSecurity(page);
  const dialog = page.getByRole("dialog", { name: "Security" });
  const download = page.waitForEvent("download");
  await dialog.getByRole("button", { name: "Download your data" }).click();
  const file = await download;
  expect(file.suggestedFilename()).toMatch(/^barya-export-\d{4}-\d{2}-\d{2}\.json$/);
  const exported = JSON.parse(await readFile(await file.path(), "utf8"));
  expect(exported).toMatchObject({ format: "barya-export-1", user: { email }, version: 0, tables: { accounts: [], journal: [] } });
  await expect(dialog.getByText("Your data is downloaded.")).toBeVisible();

  await dialog.getByRole("button", { name: "Delete account", exact: true }).click();
  expect(await axe(page)).toEqual([]);
  await dialog.getByLabel("Current password", { exact: true }).fill("not the password at all");
  await dialog.getByRole("button", { name: "Delete account permanently" }).click();
  await expect(dialog.getByText("That password is not correct.")).toBeVisible();
  await dialog.getByLabel("Current password", { exact: true }).fill(password);
  await dialog.getByRole("button", { name: "Delete account permanently" }).click();
  await expect(page.getByText("Your account and wallet were deleted.")).toBeVisible();
  await expect(page.getByRole("heading", { name: "Sign in to Barya" })).toBeVisible();
  await signIn(page, email, password);
  await expect(page.getByText("The email or password is not correct.")).toBeVisible();
});
