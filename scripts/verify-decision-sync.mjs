import assert from "node:assert/strict";
import { writeFile } from "node:fs/promises";
import { chromium, expect } from "@playwright/test";

const [url, report] = process.argv.slice(2);
const cents = (value) => value === undefined ? undefined : Math.round(Number(value) * 100);
// Amounts compare in minor units: iOS sends 18000 where the web sends 18000.00.
const normal = (changes) => changes.map(({ amount, downPayment, ...rest }) => ({ ...rest, amount: cents(amount), downPayment: cents(downPayment) }));
const browser = await chromium.launch();
try {
  const page = await browser.newPage();
  await page.goto(url);
  await page.getByRole("button", { name: "Open sample workspace" }).click();
  await page.getByRole("heading", { name: "Today", exact: true }).waitFor();
  const me = await (await page.request.get(new URL("/api/me", url).href)).json();
  const headers = { origin: new URL(url).origin, "x-barya-user": me.id };
  async function wallet() {
    const response = await page.request.get(new URL("/api/wallet", url).href, { headers });
    assert.equal(response.status(), 200);
    return response.json();
  }
  const before = await wallet();
  await writeFile(report + "/browser-ready", "ready\n");

  await expect.poll(async () => (await wallet()).plans.scenarios.some((s) => s.name === "Finance"), { timeout: 180_000 }).toBe(true);
  const native = (await wallet()).plans.scenarios.find((s) => s.name === "Finance");
  const date = native.changes[0].date;
  // The request the web Decision Lab sends for the same vehicle.
  const today = await page.evaluate(() => { const d = new Date(); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`; });
  const decided = await page.request.post(new URL("/api/decisions/evaluate", url).href, { headers, data: {
    currency: "CAD", anchorDate: today, monthlyCosts: "180.00",
    decision: { kind: "loan", description: "Vehicle", date, amount: "18000.00", downPayment: "2000.00", annualRate: "6.49", termMonths: 60 },
  } });
  assert.equal(decided.status(), 200);
  const web = await decided.json();
  const finance = web.options.find((o) => o.name === "Finance");
  assert.deepEqual(normal(native.changes), normal(finance.changes));
  const replay = await page.request.post(new URL("/api/multiverse/evaluate", url).href, { headers,
    data: { currency: "CAD", anchorDate: today, days: 365, scenarioIds: [native.id] } });
  assert.equal(replay.status(), 200);
  const branch = (await replay.json()).branches[0];
  assert.deepEqual(branch.points, finance.branch.points);
  assert.deepEqual(branch.metrics, finance.branch.metrics);
  console.log("The native Finance option holds the changes the web request produces, and evaluates to the same 365-day projection.");

  await page.goto(url + "#multiverse");
  await page.getByRole("button", { name: /^Finance/ }).waitFor({ timeout: 60_000 });
  await page.goto(url + "#decisions");
  await page.getByRole("button", { name: "Finance or pay cash for a vehicle" }).click();
  const form = page.getByRole("form", { name: "Finance or pay cash for a vehicle" });
  await form.getByRole("textbox", { name: "Price (CAD)" }).fill("18000.00");
  await form.getByRole("textbox", { name: "Down payment (CAD)" }).fill("2000.00");
  await form.getByRole("textbox", { name: /Insurance, fuel/ }).fill("180.00");
  await form.getByLabel("Buy on").fill(date);
  const cash = page.getByRole("article", { name: "Pay cash" });
  await expect(cash).toBeVisible({ timeout: 15_000 });
  await expect(cash.getByText("In a year")).toBeVisible();
  await cash.getByRole("button", { name: "Save as scenario" }).click();
  await expect.poll(async () => (await wallet()).plans.scenarios.some((s) => s.name === "Pay cash"), { timeout: 30_000 }).toBe(true);
  const after = await wallet();
  assert.deepEqual(after.entries, before.entries);
  assert.deepEqual(after.accounts, before.accounts);
  await page.screenshot({ path: report + "/browser-decisions.png", fullPage: true });
  console.log("iOS saved Finance and the browser saved Pay cash from Decision Lab; the ledger and balances are unchanged.");
} finally { await browser.close(); }
