import AxeBuilder from "@axe-core/playwright";
import { expect, test, type Page } from "@playwright/test";
import { randomUUID } from "node:crypto";
import type { Forecast, PaychequeReview } from "../lib/model";
import { dateLabel, dayKey, dayLabel } from "../lib/money";
import { backend, capture, openSample, readWallet, remoteChange } from "./support";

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
  const timeline = page.getByRole("slider", { name: "Chronos timeline" });
  await timeline.press("Home");
  await expect(timeline).toHaveAttribute("aria-valuenow", "0");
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

test("previews statement reconciliation without changing the shared wallet", async ({ page }) => {
  await openSample(page);
  const before = await readWallet();
  const account = before.accounts.find(({ name }) => name === "Everyday Chequing")!;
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
  await expect(log.getByText(`Shift on ${dayLabel(shift.date)}`)).toBeVisible();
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

  test("retries a lost acknowledgement without duplicating the ledger entry", async ({ page }) => {
    await openSample(page);
    const account = (await readWallet()).accounts.find(({ name }) => name === "Everyday Chequing")!;
    const description = `Lost response ${randomUUID().slice(0, 8)}`;
    const attempts: string[] = [];
    await page.route("**/api/wallet/mutations", async (route) => {
      attempts.push(route.request().postData()!);
      const response = await route.fetch();
      expect(response.ok()).toBe(true);
      if (attempts.length === 1) await route.abort("failed");
      else await route.fulfill({ response });
    });
    await page.getByRole("button", { name: "Add transaction" }).click();
    await page.getByLabel("Description").fill(description);
    await page.getByRole("combobox", { name: "Account", exact: true }).selectOption(account.id);
    await page.getByLabel("Amount (CAD)").fill("12.34");
    await page.getByRole("button", { name: "Save transaction" }).click();
    await expect.poll(() => attempts.length, { timeout: 15000 }).toBe(2);
    await expect(page.getByText("1 pending change.")).toBeHidden();
    expect(attempts[0]).toEqual(attempts[1]);
    expect((await readWallet()).entries.filter((entry) => entry.description === description)).toHaveLength(1);
  });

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

function daysFromToday(days: number) {
  const date = new Date();
  date.setDate(date.getDate() + days);
  return dayKey(date);
}

async function reviewPaycheques() {
  const response = await backend("/v1/paycheques/review", { anchorDate: dayKey() });
  expect(response.ok).toBeTruthy();
  return response.json() as Promise<PaychequeReview>;
}

async function openPaycheques(page: Page) {
  await openSample(page);
  await page.getByRole("link", { name: "Work", exact: true }).click();
  await page.getByRole("navigation", { name: "Work views" }).getByRole("link", { name: "Paycheques" }).click();
  await expect(page.getByRole("heading", { name: "Paycheques", exact: true })).toBeVisible();
}

test("confirms a candidate deposit, which leaves the forecast, and undoes the match", async ({ page }, info) => {
  const tag = randomUUID().slice(0, 6);
  const name = `Harbour Studio ${tag}`;
  const account = (await readWallet()).accounts.find((item) => item.name === "Everyday Chequing")!;
  const job = randomUUID();
  // A salaried weekly job whose next cheque is due tomorrow, deposited a day early.
  await remoteChange({ kind: "employment", employment: {
    id: job, name, accountId: account.id, payType: "salary", rates: [{ from: "2026-01-01", amount: "52000.00" }], weeklyHours: "40",
    frequency: "weekly", periodEnd: daysFromToday(-5), payDelayDays: 6, payDateRule: "exact", province: "AB", timezone: "America/Edmonton",
  } });
  const payDate = daysFromToday(1);
  const due = (await reviewPaycheques()).paycheques.find((item) => item.employmentId === job && item.payDate === payDate)!;
  await remoteChange({ kind: "income", accountId: account.id, amount: due.expectedNet, date: dayKey(), description: `${name} payroll` });
  const forecastCheques = async () => {
    const response = await backend("/v1/forecast", { currency: "CAD", anchorDate: dayKey(), days: 30 });
    const forecast = await response.json() as Forecast;
    return forecast.events.filter((event) => event.kind === "paycheck" && event.sourceId === job && event.date === payDate).length;
  };
  expect(await forecastCheques()).toBe(1);

  await openPaycheques(page);
  const row = page.locator(".review-row").filter({ hasText: name }).filter({ hasText: dateLabel(payDate) });
  await expect(row.getByText("Deposit found")).toBeVisible();
  // The exact single deposit ranks first; pairs that include it follow as possible matches.
  const candidate = row.locator(".candidate").filter({ hasText: `${name} payroll` }).first();
  await expect(candidate.getByText("Strong match")).toBeVisible();
  await expect(candidate.getByText("Amount equals the estimated net pay")).toBeVisible();
  await expect(candidate.getByText("Posted 1 day from the expected pay date")).toBeVisible();
  // The seeded deposit near a past Riverside cheque is offered but never confirmed automatically.
  const seeded = page.locator(".review-row").filter({ hasText: "Riverside Grocery ·" }).locator(".candidate").filter({ hasText: "Riverside Grocery payroll" });
  await expect(seeded.getByText("Strong match")).toBeVisible();
  expect((await readWallet()).plans.links).toEqual([]);
  expect((await new AxeBuilder({ page }).withTags(["wcag2a", "wcag2aa", "wcag21a", "wcag21aa"]).analyze()).violations).toEqual([]);
  await capture(page, info.outputPath("paycheques"));

  await candidate.getByRole("button", { name: "Confirm match" }).click();
  await expect(row.getByText("Reconciled")).toBeVisible({ timeout: 15_000 });
  await expect(row.getByText(`${name} payroll`)).toBeVisible();
  await expect.poll(forecastCheques).toBe(0);
  const link = (await readWallet()).plans.links.find((item) => item.employmentId === job)!;
  expect(link).toMatchObject({ decision: "matched", periodEnd: due.periodEnd });

  await row.getByRole("button", { name: "Undo match" }).click();
  await expect(row.getByText("Deposit found")).toBeVisible({ timeout: 15_000 });
  await expect.poll(forecastCheques).toBe(1);
  expect((await readWallet()).plans.links.some((item) => item.employmentId === job)).toBe(false);
});

function statementText(employer: string, pay: PaychequeReview["paycheques"][number]) {
  const long = (date: string) => new Intl.DateTimeFormat("en-US", { month: "short", day: "numeric", year: "numeric", timeZone: "UTC" }).format(new Date(`${date}T12:00:00Z`));
  return [
    `${employer} earnings statement ${randomUUID().slice(0, 8)}`,
    `Pay date: ${long(pay.payDate)}`,
    `Pay period: ${long(pay.periodStart)} - ${long(pay.periodEnd)}`,
    "Total hours 64.00",
    "Gross pay 1,376.00 25,410.00",
    "CPP 75.43 1,401.11",
    "EI 22.43 414.33",
    "Federal income tax 98.12 1,812.40",
    "Alberta income tax 42.10 777.90",
    "Net pay 1,137.92 21,004.26",
  ];
}

test("imports a pasted statement with provenance and rejects a duplicate", async ({ page }, info) => {
  const riverside = (await readWallet()).plans.employments.find((job) => job.name === "Riverside Grocery")!;
  const paid = (await reviewPaycheques()).paycheques.find((item) => item.employmentId === riverside.id && item.payDate <= dayKey())!;
  const text = statementText("Riverside Grocery", paid).join("\n");
  await openPaycheques(page);

  const paste = async () => {
    await page.getByRole("button", { name: "Import pay statement" }).click();
    const dialog = page.getByRole("dialog", { name: "Import pay statement" });
    await expect(dialog.getByText("Your statement file stays on this device.", { exact: false })).toBeVisible();
    await dialog.getByText("Paste statement text instead").click();
    await dialog.getByRole("textbox", { name: "Statement text" }).fill(text);
    await dialog.getByRole("button", { name: "Read text" }).click();
    await expect(dialog.getByRole("textbox", { name: "Gross pay", exact: true })).toHaveValue("1376.00");
    await dialog.getByRole("textbox", { name: "CPP2 YTD" }).fill("0.00");
    await dialog.getByRole("textbox", { name: "Pensionable earnings YTD" }).fill("25410.00");
    return dialog;
  };
  const dialog = await paste();
  await expect(dialog.getByRole("textbox", { name: "Pay date", exact: true })).toHaveValue(paid.payDate);
  await expect(dialog.getByText("Line 5:", { exact: false })).toContainText("Gross pay 1,376.00 25,410.00");
  await expect(dialog.getByText("High confidence").first()).toBeVisible();
  await expect(dialog.getByText("Gross minus deductions equals net")).toBeVisible();
  await expect(dialog.getByRole("textbox", { name: "Pensionable earnings YTD" })).toHaveValue("25410.00");
  await capture(page, info.outputPath("statement-review"), dialog);
  await dialog.getByRole("button", { name: "Import statement" }).click();
  await expect(dialog).toHaveCount(0);

  await expect.poll(async () => (await readWallet()).plans.statements.find((item) => item.payDate === paid.payDate)).toMatchObject({
    employmentId: riverside.id, source: "manual", gross: "1376.00", net: "1137.92", hours: "64.00",
    ytd: { asOf: paid.payDate, pensionable: "25410.00", cpp: "1401.11", cpp2: "0.00", ei: "414.33" },
  });
  const row = page.locator(".review-row").filter({ hasText: dateLabel(paid.payDate) }).filter({ hasText: "Riverside Grocery" });
  const comparison = row.getByRole("table", { name: "Compared with your pay statement" });
  await expect(comparison).toBeVisible({ timeout: 15_000 });
  await expect(comparison.getByRole("row", { name: /Net pay/ })).toContainText("$1,137.92");
  await expect(comparison.locator("tr.flagged").first()).toBeVisible();
  await expect(page.getByRole("region", { name: "Pay statements" })).toContainText("Riverside Grocery");

  await paste();
  await page.getByRole("button", { name: "Import statement" }).click();
  const issue = page.getByRole("alert").filter({ hasText: "Review a pending change" });
  await expect(issue).toContainText(`Pay statement for ${dateLabel(paid.payDate)}`, { timeout: 15_000 });
  await expect(issue).toContainText("already imported");
  await issue.getByRole("button", { name: "Discard change" }).click();
  await expect(page.getByText("Queued change discarded.")).toBeVisible();
  expect((await readWallet()).plans.statements.filter((item) => item.payDate === paid.payDate)).toHaveLength(1);
});

// A one-page PDF with uncompressed text in the standard Helvetica font.
function syntheticPdf(lines: string[]) {
  const content = `BT /F1 11 Tf 72 740 Td 16 TL\n${lines.map((line) => `(${line.replace(/[\\()]/g, "\\$&")}) Tj T*`).join("\n")}\nET`;
  const objects = [
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
    `<< /Length ${content.length} >>\nstream\n${content}\nendstream`,
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
  ];
  let pdf = "%PDF-1.4\n";
  const offsets = objects.map((object, index) => {
    const offset = pdf.length;
    pdf += `${index + 1} 0 obj\n${object}\nendobj\n`;
    return offset;
  });
  const xref = pdf.length;
  pdf += `xref\n0 ${objects.length + 1}\n0000000000 65535 f \n${offsets.map((offset) => `${String(offset).padStart(10, "0")} 00000 n \n`).join("")}`;
  pdf += `trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
  return Buffer.from(pdf, "latin1");
}

test("reads a statement PDF on the device and sends only its text", async ({ page }) => {
  const bookshop = (await readWallet()).plans.employments.find((job) => job.name === "Harbour Bookshop")!;
  const paid = (await reviewPaycheques()).paycheques.find((item) => item.employmentId === bookshop.id && item.payDate <= dayKey())!;
  await openPaycheques(page);
  const bodies: string[] = [];
  page.on("request", (request) => { if (new URL(request.url()).pathname.startsWith("/api/")) bodies.push(request.postData() ?? ""); });
  await page.getByRole("button", { name: "Import pay statement" }).click();
  const dialog = page.getByRole("dialog", { name: "Import pay statement" });
  await dialog.getByRole("combobox", { name: "Employer" }).selectOption(bookshop.id);
  await dialog.getByLabel("Statement PDF").setInputFiles({ name: "statement.pdf", mimeType: "application/pdf", buffer: syntheticPdf(statementText("Harbour Bookshop", paid)) });
  await expect(dialog.getByRole("textbox", { name: "Net pay", exact: true })).toHaveValue("1137.92", { timeout: 15_000 });
  await expect(dialog.getByText("Line 6:", { exact: false })).toContainText("CPP 75.43 1,401.11");
  await dialog.getByRole("checkbox", { name: "Keep year-to-date figures" }).uncheck();
  await dialog.getByRole("button", { name: "Import statement" }).click();
  await expect.poll(async () => (await readWallet()).plans.statements.find((item) => item.employmentId === bookshop.id)).toMatchObject({
    source: "pdf", payDate: paid.payDate, gross: "1376.00",
  });
  const saved = (await readWallet()).plans.statements.find((item) => item.employmentId === bookshop.id)!;
  expect(saved.ytd).toBeUndefined();
  expect(saved.documentHash).toMatch(/^[0-9a-f]{64}$/);
  expect(bodies.some((body) => body.includes("%PDF"))).toBe(false);
  expect(bodies.some((body) => body.includes("Gross pay 1,376.00 25,410.00"))).toBe(true);
});

test("adds another employer with terms and a bonus, both shown in Next paycheques", async ({ page }, info) => {
  const name = `Northside Library ${randomUUID().slice(0, 6)}`;
  await openSample(page);
  await page.getByRole("link", { name: "Work", exact: true }).click();
  await expect(page.getByRole("heading", { name: "Riverside Grocery" })).toBeVisible();
  await expect(page.getByRole("group", { name: "Employers" }).getByRole("button", { name: "Harbour Bookshop" })).toBeVisible();
  await page.getByRole("group", { name: "Employers" }).getByRole("button", { name: "Add employer" }).click();
  const dialog = page.getByRole("dialog", { name: "Add employer" });
  await dialog.getByRole("textbox", { name: "Employer" }).fill(name);
  await dialog.getByRole("textbox", { name: "Hourly rate (CAD)" }).fill("24.00");
  await dialog.getByLabel("A recent period ended on").fill(daysFromToday(-3));
  await dialog.getByRole("spinbutton", { name: "Days until payday" }).fill("5");
  await expect(dialog.locator(".term-value", { hasText: "Basic personal amounts" })).toContainText("Default");
  await dialog.getByText("Tax claims (TD1)").click();
  await expect(dialog.getByText("A second job usually claims 0 (claim code 0)", { exact: false })).toBeVisible();
  await dialog.getByRole("button", { name: "Claim 0 at this job" }).click();
  await expect(dialog.getByRole("textbox", { name: "Federal TD1 total" })).toHaveValue("0.00");
  await dialog.getByText("Other deductions").click();
  await dialog.getByRole("button", { name: "Add deduction" }).click();
  await dialog.getByRole("textbox", { name: "Name" }).fill("Union dues");
  await dialog.getByRole("textbox", { name: "Per cheque (CAD)" }).fill("12.50");
  await capture(page, info.outputPath("terms"), dialog);
  await dialog.getByRole("button", { name: "Add employer" }).click();
  await expect(page.getByRole("heading", { name })).toBeVisible({ timeout: 15_000 });
  const job = (await readWallet()).plans.employments.find((item) => item.name === name)!;
  expect(job).toMatchObject({ federalClaim: "0.00", provincialClaim: "0.00", payDateRule: "exact", vacation: { treatment: "none" },
    deductions: [{ name: "Union dues", kind: "fixed", amount: "12.50", timing: "pretax" }] });

  await page.getByRole("region", { name: "Irregular pay" }).getByRole("button", { name: "Add" }).click();
  const bonus = page.getByRole("dialog", { name: "Add irregular pay" });
  await bonus.getByRole("textbox", { name: "Gross amount (CAD)" }).fill("500.00");
  await bonus.getByLabel("Paid on or after").fill(daysFromToday(7));
  await bonus.getByRole("textbox", { name: "Description" }).fill("Year-end bonus");
  await bonus.getByRole("button", { name: `Add to ${name}` }).click();
  await expect(page.getByRole("region", { name: "Irregular pay" })).toContainText("Year-end bonus", { timeout: 15_000 });
  const cheque = page.locator(".paycheque-list > li").filter({ hasText: "includes irregular pay" });
  await expect(cheque).toBeVisible({ timeout: 15_000 });
  await cheque.locator("summary").first().click();
  await expect(cheque.getByRole("definition").filter({ hasText: "$500.00" }).first()).toBeVisible();
  await expect(cheque.getByText("Bonus and irregular pay")).toBeVisible();
  await expect(cheque.getByText("Union dues · before tax")).toBeVisible();
  await expect(cheque.getByText("Estimate", { exact: true })).toBeVisible();
  await capture(page, info.outputPath("work-employers"));

  await page.getByRole("group", { name: "Employers" }).getByRole("button", { name: "Riverside Grocery" }).click();
  await expect(page.getByRole("heading", { name: "Riverside Grocery" })).toBeVisible();
  const riverside = page.locator(".paycheque-list > li").first();
  await riverside.locator("summary").first().click();
  await expect(riverside.getByText(/Estimated with Alberta \d{4} tables/)).toBeVisible();
  await capture(page, info.outputPath("paycheque-detail"));
});

test("signs out, clears cookies, and stays signed out after reload", async ({ page, context }) => {
  await openSample(page);
  await page.getByRole("button", { name: "Account", exact: true }).click();
  await page.getByRole("button", { name: "Sign out", exact: true }).click();
  await expect(page.getByRole("heading", { name: "Sign in to Barya" })).toBeVisible();
  expect((await context.cookies()).filter(({ name }) => name.startsWith("barya-"))).toEqual([]);
  expect((await page.request.get("/api/me")).status()).toBe(401);
  await expect(page.getByText("This workspace is closed.", { exact: false })).toHaveCount(0);
  await page.reload();
  await expect(page.getByRole("heading", { name: "Sign in to Barya" })).toBeVisible();
});

test("offline sign-out hides the wallet and preserves pending changes for the same account", async ({ page, context }) => {
  await openSample(page);
  const account = (await readWallet()).accounts.find(({ name }) => name === "Everyday Chequing")!;
  const description = `Sign-out draft ${randomUUID()}`;
  await context.setOffline(true);
  await expect(page.getByText("Offline", { exact: true })).toBeVisible();
  await page.getByRole("button", { name: "Add transaction" }).click();
  await page.getByLabel("Description").fill(description);
  await page.getByRole("combobox", { name: "Account", exact: true }).selectOption(account.id);
  await page.getByLabel("Amount (CAD)").fill("1.23");
  await page.getByRole("button", { name: "Save transaction" }).click();
  await page.getByRole("button", { name: "Account", exact: true }).click();
  await page.getByRole("button", { name: "Sign out", exact: true }).click();
  await expect(page.getByRole("heading", { name: "Sign in to Barya" })).toBeVisible();
  await expect(page.getByText("This workspace is closed. Barya could not confirm server sign-out.")).toBeVisible();
  expect((await readWallet()).entries.some((entry) => entry.description === description)).toBe(false);
  await context.setOffline(false);
  await page.reload();
  await expect(page.getByRole("heading", { name: "Sign in to Barya" })).toBeVisible();
  await page.getByRole("button", { name: "Open sample workspace" }).click();
  await expect.poll(async () => (await readWallet()).entries.filter((entry) => entry.description === description).length).toBe(1);
});
