import AxeBuilder from "@axe-core/playwright";
import { expect, test, type Page } from "@playwright/test";
import { randomUUID } from "node:crypto";
import type { Draft, Wallet } from "../lib/model";
import { dayKey } from "../lib/money";

const apiURL = process.env.BARYA_API_URL!;
const token = process.env.BARYA_DEMO_TOKEN!;

async function openSample(page: Page) {
  await page.goto("/workspace");
  await page.getByRole("button", { name: "Open sample workspace" }).click();
  await expect(page.getByRole("heading", { name: "Today", exact: true })).toBeVisible();
}

async function backend(path: string, body?: unknown) {
  const url = new URL(path, apiURL);
  if (!["localhost", "127.0.0.1", "[::1]"].includes(url.hostname)) throw new Error("Browser tests require a loopback synthetic backend.");
  return fetch(url, {
    method: body === undefined ? "GET" : "POST",
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
}

async function readWallet() {
  const response = await backend("/v1/wallet");
  expect(response.ok).toBeTruthy();
  return response.json() as Promise<Wallet>;
}

async function remoteChange(draft: Draft) {
  for (let attempt = 0; attempt < 3; attempt++) {
    const { version } = await readWallet();
    const id = randomUUID();
    const response = await backend("/v1/wallet/mutations", { id, expectedVersion: version, ...draft });
    if (response.ok) return id;
    if (response.status !== 409) throw new Error(await response.text());
  }
  throw new Error("Sample wallet stayed busy.");
}

test("renders and navigates on desktop, tablet, and a narrow dark mobile viewport", async ({ page }, info) => {
  await page.goto("/");
  await expect(page.getByRole("heading", { name: "Money meets time." })).toBeVisible();
  await page.screenshot({ path: info.outputPath("landing.png"), fullPage: true, animations: "disabled" });
  await openSample(page);
  await expect(page.getByText("Everyday Chequing").first()).toBeVisible();
  const axe = () => new AxeBuilder({ page }).withTags(["wcag2a", "wcag2aa", "wcag21a", "wcag21aa"]).analyze();
  expect((await axe()).violations).toEqual([]);
  await page.screenshot({ path: info.outputPath("overview-desktop.png"), fullPage: true, animations: "disabled" });
  await page.keyboard.press("Control+k");
  await expect(page.getByRole("dialog", { name: "Find in Barya" })).toBeVisible();
  await page.getByRole("button", { name: "Chronos" }).click();
  await expect(page.getByRole("heading", { name: "Future", exact: true })).toBeVisible();
  await expect(page.getByRole("navigation", { name: "Future views" }).getByRole("link", { name: "Chronos" })).toHaveAttribute("aria-current", "page");
  await page.getByRole("slider", { name: "Explore cash balance by date" }).press("Home");
  await expect(page.getByRole("slider")).toHaveValue("0");
  await page.getByRole("link", { name: "Barya overview" }).click();
  await expect(page.getByRole("heading", { name: "Today", exact: true })).toBeVisible();
  await expect(page).toHaveURL(/\/workspace#?$/);

  for (const [name, width, height] of [["tablet", 820, 1180], ["mobile", 390, 844]] as const) {
    await page.setViewportSize({ width, height });
    if (name === "mobile") await page.emulateMedia({ colorScheme: "dark", reducedMotion: "reduce" });
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(width);
    expect((await axe()).violations).toEqual([]);
    await page.screenshot({ path: info.outputPath(`overview-${name}.png`), fullPage: true, animations: "disabled" });
  }
});

test("persists offline, detects another client's write, and posts an explicit reversal", async ({ page, context }) => {
  await openSample(page);
  await page.evaluate(async () => { await navigator.serviceWorker.ready; });
  await expect.poll(() => page.evaluate(async () => !!await (await caches.open("barya-workspace-v1")).match("/workspace"))).toBe(true);
  const account = (await readWallet()).accounts.find(({ name }) => name === "Everyday Chequing")!;
  const tag = randomUUID().slice(0, 8);
  const description = `Offline bakery ${tag}`;
  await context.setOffline(true);
  await expect(page.getByText("Offline", { exact: true })).toBeVisible();
  await page.getByRole("button", { name: "Add transaction" }).click();
  await page.getByLabel("Description").fill(description);
  await page.getByRole("combobox", { name: "Account", exact: true }).selectOption(account.id);
  await page.getByLabel("Amount (CAD)").fill("12.34");
  await page.getByRole("button", { name: "Save transaction" }).click();
  await expect(page.getByText("1 pending change.")).toBeVisible();
  const second = `Offline flowers ${tag}`;
  await page.getByRole("button", { name: "Add transaction" }).click();
  await page.getByLabel("Description").fill(second);
  await page.getByRole("combobox", { name: "Account", exact: true }).selectOption(account.id);
  await page.getByLabel("Amount (CAD)").fill("8.25");
  await page.getByRole("button", { name: "Save transaction" }).click();
  await expect(page.getByText("2 pending changes.")).toBeVisible();
  await page.reload();
  await expect(page.getByRole("heading", { name: "Today", exact: true })).toBeVisible();
  await expect(page.getByText("2 pending changes.")).toBeVisible();
  expect((await readWallet()).entries.some((entry) => entry.description === description)).toBe(false);

  await remoteChange({ kind: "income", accountId: account.id, amount: "1.00", date: dayKey(), description: `Other client ${tag}` });
  await context.setOffline(false);
  await expect(page.getByText("Review a pending change")).toBeVisible();
  await page.getByRole("button", { name: "Apply to latest ledger" }).click();
  await expect.poll(async () => (await readWallet()).entries.filter((entry) => entry.description === description).length).toBe(1);
  await expect(page.getByRole("alert").getByText(second, { exact: false })).toBeVisible();
  await page.getByRole("button", { name: "Discard change" }).click();
  await expect(page.getByText("Queued change discarded.")).toBeVisible();
  expect((await readWallet()).entries.some((entry) => entry.description === second)).toBe(false);

  await page.getByRole("link", { name: "Money", exact: true }).click();
  await page.getByRole("searchbox", { name: "Search transactions" }).fill(description);
  await page.getByRole("button", { name: new RegExp(description) }).click();
  await page.getByRole("button", { name: "Reverse entry" }).click();
  await page.getByRole("button", { name: "Confirm reversal" }).click();
  await expect.poll(async () => {
    const { entries } = await readWallet();
    const original = entries.find((entry) => entry.description === description);
    return entries.filter((entry) => entry.reversalOf === original?.id).length;
  }).toBe(1);
});

test("rejects cross-origin mutations and unscoped wallet reads", async ({ page, request }) => {
  await openSample(page);
  const crossOrigin = await request.post("/api/wallet/mutations", { headers: { Origin: "https://elsewhere.example" }, data: {} });
  expect(crossOrigin.status()).toBe(403);
  const missingOwner = await page.request.get("/api/wallet");
  expect(missingOwner.status()).toBe(401);
});

test("previews scenarios and statement reconciliation without changing the shared wallet", async ({ page }, info) => {
  await openSample(page);
  const before = await readWallet();
  const account = before.accounts.find(({ name }) => name === "Everyday Chequing")!;
  await page.getByRole("link", { name: "Future", exact: true }).click();
  await page.getByRole("link", { name: "Multiverse", exact: true }).click();
  await page.getByRole("textbox", { name: "Scenario name" }).fill("Laptop replacement");
  await page.getByRole("textbox", { name: "Amount (CAD)" }).fill("799.00");
  await page.getByRole("button", { name: "Compare outcomes" }).click();
  await expect(page.getByText("Laptop replacement", { exact: true })).toBeVisible();
  await expect(page.getByText(/Calculation cash-scenario-v1/)).toBeVisible();
  await page.screenshot({ path: info.outputPath("multiverse-desktop.png"), fullPage: true, animations: "disabled" });

  await page.getByRole("link", { name: "Money", exact: true }).click();
  await page.getByRole("button", { name: account.name, exact: true }).click();
  await page.getByRole("textbox", { name: "Statement balance (CAD)" }).fill(account.balance);
  await page.getByRole("button", { name: "Compare statement" }).click();
  await expect(page.getByText("Balances match")).toBeVisible();
  expect(await readWallet()).toEqual(before);
});

test("a removed shift lowers the estimated paycheque and the forecast explains why", async ({ page }, info) => {
  await openSample(page);
  await page.getByRole("link", { name: "Work", exact: true }).click();
  await expect(page.getByRole("heading", { name: "Riverside Grocery" })).toBeVisible();
  const firstPaycheque = page.locator(".paycheque-list summary").first();
  await expect(firstPaycheque).toBeVisible();
  await page.screenshot({ path: info.outputPath("work-desktop.png"), fullPage: true, animations: "disabled" });
  await page.getByRole("link", { name: "Future", exact: true }).click();
  await expect(page.getByRole("heading", { name: /^Projected cash on/ })).toBeVisible();
  await expect(page.getByRole("heading", { name: "What changed" })).toHaveCount(0);

  const tomorrow = new Date();
  tomorrow.setDate(tomorrow.getDate() + 1);
  const shift = (await readWallet()).plans.shifts.find(({ date }) => date === dayKey(tomorrow))!;
  await remoteChange({ kind: "retire", retire: { kind: "shift", id: shift.id } });

  const log = page.getByRole("region", { name: "What changed" });
  await expect(log).toBeVisible({ timeout: 15_000 });
  // Holiday pay averages the four preceding weeks, so a later cheque can change too.
  await expect(log.getByText(/Riverside Grocery paycheque/).first()).toBeVisible();
  await expect(log.getByText(`Shift on ${shift.date}`)).toBeVisible();
  await expect(log.getByText(/your projected balance on .* fell by/)).toBeVisible();
  await page.screenshot({ path: info.outputPath("future-desktop.png"), fullPage: true, animations: "disabled" });
  await log.getByRole("button", { name: "Mark reviewed" }).click();
  await expect(log).toHaveCount(0);
  await page.reload();
  await expect(page.getByRole("heading", { name: /^Projected cash on/ })).toBeVisible();
  await expect(page.getByRole("heading", { name: "What changed" })).toHaveCount(0);
});

test.describe("wallet feed failure recovery", () => {
  test.use({ serviceWorkers: "block" });

  test("resumes an interrupted multi-page catch-up from its persisted revision", async ({ page }) => {
    const base = await readWallet();
    await openSample(page);
    const revisions: number[] = [];
    const fullFetches: string[] = [];
    page.on("request", (request) => {
      const url = new URL(request.url());
      if (url.pathname === "/api/wallet") fullFetches.push(request.url());
    });
    let interrupted = false;
    await page.route((url) => url.pathname === "/api/wallet/feed", async (route) => {
      const url = new URL(route.request().url());
      const revision = Number(url.searchParams.get("after"));
      revisions.push(revision);
      if (revision === base.version + 1 && !interrupted) {
        interrupted = true;
        await route.abort("connectionreset");
        return;
      }
      url.searchParams.set("limit", "1");
      await route.continue({ url: url.toString() });
    });

    const name = `Delta Savings ${randomUUID().slice(0, 8)}`;
    const accountId = await remoteChange({
      kind: "account", currency: "CAD", accountKind: "savings", name, amount: "41.23", date: dayKey(),
    });
    await remoteChange({ kind: "income", accountId, date: dayKey(), amount: "4.00", description: "Incremental credit" });
    await remoteChange({ kind: "expense", accountId, date: dayKey(), amount: "1.23", description: "Incremental charge" });
    await expect.poll(() => interrupted).toBe(true);
    await expect(page.getByText("Sync interrupted", { exact: true })).toBeVisible();

    const afterInterruption = revisions.length;
    await page.reload();
    const account = page.getByRole("listitem").filter({ hasText: name });
    await expect(account.getByText("$44.00", { exact: true })).toBeVisible();
    expect(revisions.slice(afterInterruption, afterInterruption + 2)).toEqual([base.version + 1, base.version + 2]);
    expect(fullFetches).toEqual([]);
  });

  test("a server rollback leaves the cached wallet and pending changes intact", async ({ page }) => {
    await openSample(page);
    const label = `Pending during rollback ${randomUUID().slice(0, 8)}`;
    await page.route((url) => url.pathname === "/api/wallet/feed", (route) => route.fulfill({
      status: 409,
      json: { code: "cursor_ahead", message: "This client has a newer revision than the server." },
    }));
    await expect(page.getByText("This device has a newer ledger revision", { exact: false })).toBeVisible({ timeout: 10_000 });

    const attempts: string[] = [];
    page.on("request", (request) => {
      if (new URL(request.url()).pathname === "/api/wallet/mutations") attempts.push(request.url());
    });
    await page.getByRole("button", { name: "Add transaction" }).click();
    await page.getByLabel("Description").fill(label);
    await page.getByLabel("Amount (CAD)").fill("3.25");
    await page.getByRole("button", { name: "Save transaction" }).click();
    await expect(page.getByText("1 pending change.")).toBeVisible();
    await page.getByRole("button", { name: "Retry sync" }).click();
    await expect(page.getByText("This device has a newer ledger revision", { exact: false })).toBeVisible();
    await expect(page.getByText("Everyday Chequing").first()).toBeVisible();
    expect(attempts).toEqual([]);
    expect((await readWallet()).entries.some(({ description }) => description === label)).toBe(false);
  });
});
