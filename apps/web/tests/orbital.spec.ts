import { expect, test } from "@playwright/test";
import { axe, openSample } from "./support";

test("keys 1–4 switch workspaces, typing is left alone, and ⌘K jumps to a view", async ({ page }) => {
  await openSample(page);
  for (const [key, name, hash] of [["2", "Money", /#wallet$/], ["3", "Work", /#work$/], ["4", "Future", /#future$/], ["1", "Today", /\/workspace#?$/]] as const) {
    await page.keyboard.press(key);
    await expect(page.getByRole("heading", { name, exact: true })).toBeVisible();
    await expect(page).toHaveURL(hash);
    await expect(page.getByRole("navigation", { name: "Workspace" }).getByRole("link", { name, exact: true })).toHaveAttribute("aria-current", "page");
  }
  await page.keyboard.press("2");
  const search = page.getByRole("searchbox", { name: "Search transactions" });
  await search.fill("4");
  await expect(page.getByRole("heading", { name: "Money", exact: true })).toBeVisible();

  await search.fill("");
  await page.keyboard.press("ControlOrMeta+k");
  const palette = page.getByRole("dialog", { name: "Find in Barya" });
  await palette.getByRole("searchbox", { name: "Command search" }).fill("multiverse");
  await page.keyboard.press("ArrowDown");
  await expect(palette.getByRole("button", { name: /Multiverse/ })).toBeFocused();
  await page.keyboard.press("Enter");
  await expect(palette).toHaveCount(0);
  await expect(page.getByRole("navigation", { name: "Future views" }).getByRole("link", { name: "Multiverse" })).toHaveAttribute("aria-current", "page");
});

test("the ledger walks rows with the arrow keys and inspects with Enter", async ({ page }) => {
  await openSample(page);
  await page.getByRole("link", { name: "Money", exact: true }).click();
  const rows = page.getByRole("table", { name: "Ledger entries, newest first" }).locator("button.entry-link");
  const title = (index: number) => rows.nth(index).locator(".entry-title").innerText();
  await rows.first().focus();
  await page.keyboard.press("ArrowDown");
  await expect(rows.nth(1)).toBeFocused();
  await page.keyboard.press("Enter");
  const inspector = page.getByRole("complementary", { name: await title(1) });
  await expect(inspector.getByRole("button", { name: "Reverse entry" })).toBeVisible();
  await expect(rows.nth(1)).toHaveAttribute("aria-current", "true");
  // With the inspector open, moving the selection follows the focused row.
  await page.keyboard.press("ArrowDown");
  await expect(page.getByRole("complementary", { name: await title(2) })).toBeVisible();
  await page.keyboard.press("End");
  await expect(rows.last()).toBeFocused();
  await page.keyboard.press("Escape");
  await expect(page.getByRole("complementary")).toHaveCount(0);
  await page.getByRole("group", { name: "Row density" }).getByRole("button", { name: "Comfortable" }).click();
  await expect(page.getByRole("group", { name: "Row density" }).getByRole("button", { name: "Comfortable" })).toHaveAttribute("aria-pressed", "true");
});

test("sign-in validates accessibly and toggles password visibility", async ({ page }) => {
  await page.goto("/workspace");
  await expect(page.getByRole("heading", { name: "Sign in to Barya" })).toBeVisible();
  expect(await axe(page)).toEqual([]);
  await page.getByRole("button", { name: "Sign in" }).click();
  const email = page.getByRole("textbox", { name: "Email" });
  await expect(page.getByText("Enter your email address.")).toBeVisible();
  await expect(email).toHaveAttribute("aria-invalid", "true");
  await expect(email).toBeFocused();
  await email.fill("someone@example.com");
  await page.getByRole("button", { name: "Sign in" }).click();
  await expect(page.getByText("Enter your password.")).toBeVisible();
  const password = page.getByLabel("Password", { exact: true });
  await password.fill("not-a-real-password");
  const toggle = page.getByRole("button", { name: "Show password" });
  await expect(password).toHaveAttribute("type", "password");
  await toggle.click();
  await expect(password).toHaveAttribute("type", "text");
  await expect(toggle).toHaveAttribute("aria-pressed", "true");
  await toggle.click();
  await expect(password).toHaveAttribute("type", "password");
  await expect(page.getByRole("button", { name: "Create an account" })).toBeVisible();
  await expect(page.getByRole("button", { name: "Forgot password?" })).toBeVisible();
});

test("the landing page and every workspace view pass axe", async ({ page }) => {
  await page.goto("/");
  await expect(page.getByRole("heading", { name: "Money meets time." })).toBeVisible();
  expect(await axe(page)).toEqual([]);
  await openSample(page);
  const views = [
    ["inbox", page.getByRole("heading", { level: 2, name: /to review|to confirm|Nothing needs/ })],
    ["wallet", page.getByRole("heading", { name: /^Ledger/ })],
    ["autopilot", page.getByRole("region", { name: "Rules" })],
    ["work", page.getByRole("heading", { name: "Riverside Grocery" })],
    ["paycheques", page.getByRole("heading", { name: "Paycheques", exact: true })],
    ["future", page.getByRole("heading", { name: /^Projected cash on/ })],
    ["chronos", page.getByRole("slider", { name: "Chronos timeline" })],
    ["multiverse", page.getByRole("heading", { name: "Branches" })],
    ["decisions", page.getByRole("button", { name: "Can I afford this purchase?" })],
  ] as const;
  for (const [hash, ready] of views) {
    await page.goto(`/workspace#${hash}`);
    await expect(ready).toBeVisible({ timeout: 15_000 });
    expect(await axe(page), hash).toEqual([]);
  }
});

test("sign-in unloads the particle field for small screens and Reduce Motion", async ({ page }) => {
  await page.goto("/workspace");
  const scene = page.locator(".orbit-scene");
  await expect(scene).toHaveCount(1);
  await page.emulateMedia({ reducedMotion: "reduce" });
  await expect(scene).toHaveCount(0);
  await page.setViewportSize({ width: 390, height: 844 });
  await page.emulateMedia({ reducedMotion: "no-preference" });
  await expect(page.getByRole("button", { name: "Sign in" })).toBeVisible();
  await expect(scene).toHaveCount(0);
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(390);
});

test("Future keeps tools reachable by keyboard on a narrow screen", async ({ page }) => {
  await page.setViewportSize({ width: 375, height: 812 });
  await page.emulateMedia({ reducedMotion: "reduce" });
  await openSample(page);
  await page.keyboard.press("4");
  const trigger = page.getByRole("button", { name: "All tools" });
  await trigger.press("Enter");
  const tools = page.getByRole("dialog", { name: "Future tools" });
  await expect(tools.getByRole("link")).toHaveCount(10);
  expect(await axe(page)).toEqual([]);
  await page.keyboard.press("Escape");
  await expect(trigger).toBeFocused();
  await trigger.press("Enter");
  await tools.getByRole("link", { name: "Replay" }).press("Enter");
  await expect(tools).toHaveCount(0);
  await expect(page).toHaveURL(/#replay$/);
  await expect(page.getByRole("region", { name: "Replay" })).toContainText("Reconstructed estimate");
  expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(375);
});
