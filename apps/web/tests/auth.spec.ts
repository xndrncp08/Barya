import { expect, test, type Page } from "@playwright/test";
import { axe, capture } from "./support";

// Runs against a local Supabase stack: `BARYA_LOCAL_AUTH=supabase scripts/with-local-wallet.sh npx playwright test tests/auth.spec.ts`.
const mailpit = process.env.MAILPIT_URL;
test.skip(!mailpit, "Set MAILPIT_URL and run the API in BARYA_LOCAL_AUTH=supabase mode.");

async function latestLink(email: string, type: "signup" | "recovery", after = 0) {
  for (let attempt = 0; attempt < 60; attempt++) {
    const search = await (await fetch(`${mailpit}/api/v1/search?query=${encodeURIComponent(`to:"${email}"`)}`)).json() as { messages: { ID: string }[] };
    if (search.messages.length > after) {
      const message = await (await fetch(`${mailpit}/api/v1/message/${search.messages[0].ID}`)).json() as { HTML: string };
      const match = /token_hash=([A-Za-z0-9_-]+)(?:&amp;|&)type=(signup|recovery)/.exec(message.HTML);
      if (match && match[2] === type) return { path: `/auth/confirm?token_hash=${match[1]}&type=${type}`, count: search.messages.length };
    }
    await new Promise((resolve) => setTimeout(resolve, 300));
  }
  throw new Error(`No ${type} email reached ${email}`);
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
  await expect(page.getByText("Your password needs: at least 12 characters.")).toBeVisible();
  await page.getByLabel("Password", { exact: true }).fill(password);
  await expect(page.getByRole("list", { name: "Password requirements" }).locator("li.met")).toHaveCount(4);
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
  await expect(page.getByText("Your password needs: at least 12 characters.")).toBeVisible();
  await page.getByLabel("New password", { exact: true }).fill(next);
  await page.getByLabel("Confirm new password", { exact: true }).fill(next);
  await page.getByRole("button", { name: "Update password" }).click();
  await expect(page.getByRole("heading", { name: "Password updated" })).toBeVisible();

  await signIn(page, email, password);
  await expect(page.getByText("The email or password is not correct.")).toBeVisible();
  await signIn(page, email, next);
  await expect(page.getByRole("heading", { name: "Sign in to Barya" })).toHaveCount(0);
});
