import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { writeFile } from "node:fs/promises";
import { chromium, expect } from "@playwright/test";

const [url, report] = process.argv.slice(2);
const browser = await chromium.launch();
const page = await browser.newPage();
try {
  await page.goto(url);
  await page.getByRole("button", { name: "Open sample workspace" }).click();
  await page.getByRole("heading", { name: "Today", exact: true }).waitFor();
  const me = await (await page.request.get(new URL("/api/me", url).href)).json();
  const headers = { origin: new URL(url).origin, "x-barya-user": me.id };
  const post = (path, data) => page.request.post(new URL("/api/" + path, url).href, { headers, data });
  async function wallet() {
    const response = await page.request.get(new URL("/api/wallet", url).href, { headers });
    assert.equal(response.status(), 200);
    return response.json();
  }
  async function change(draft) {
    for (let attempt = 0; attempt < 3; attempt++) {
      const response = await post("wallet/mutations", { id: randomUUID(), expectedVersion: (await wallet()).version, ...draft });
      if (response.ok()) return;
      assert.equal(response.status(), 409, await response.text());
    }
    throw new Error("The sample wallet stayed busy.");
  }
  const today = await page.evaluate(() => { const d = new Date(); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`; });
  const day = (offset) => { const d = new Date(today + "T12:00:00Z"); d.setUTCDate(d.getUTCDate() + offset); return d.toISOString().slice(0, 10); };
  const scenario = (name, changes) => ({ id: randomUUID(), name, baseVersion: 0, refresh: "live", archived: false, changes });
  await change({ kind: "scenario", scenario: scenario("Pair promotion", [
    { kind: "recurring", description: "Gym", amount: "45.00", direction: "expense", cadence: "monthly", date: day(10) },
    { kind: "recurring", description: "Tutoring", amount: "80.00", direction: "income", cadence: "weekly", date: day(10) },
    { kind: "purchase", description: "Laptop", amount: "1299.00", date: day(20) },
    { kind: "loan", description: "Car", amount: "18000.00", date: day(30), downPayment: "2000.00", annualRate: "6.49", termMonths: 60 },
  ]) });
  await change({ kind: "scenario", scenario: scenario("Pair web promotion", [
    { kind: "recurring", description: "Streaming", amount: "16.99", direction: "expense", cadence: "monthly", date: day(5) },
  ]) });

  // The browser promotes one scenario through its own confirmation dialog.
  await page.goto(url + "#multiverse");
  await page.getByRole("button", { name: /^Pair web promotion/ }).click();
  await page.getByRole("button", { name: "Promote to plan" }).click();
  const dialog = page.getByRole("dialog", { name: "Promote to plan" });
  await dialog.getByRole("button", { name: "Confirm and create 1 record" }).click();
  const named = (plans, name) => plans.obligations.filter((bill) => bill.name === name);
  await expect.poll(async () => named((await wallet()).plans, "Streaming").length, { timeout: 30_000 }).toBe(1);
  const before = await wallet();
  await writeFile(report + "/browser-ready", "ready\n");

  await expect.poll(async () => { const plans = (await wallet()).plans; return named(plans, "Gym").length + named(plans, "Laptop").length; }, { timeout: 180_000 }).toBe(2);
  const after = await wallet();
  const paying = after.accounts.find((account) => account.id === named(after.plans, "Gym")[0].accountId);
  assert.equal(paying.currency, "CAD");
  assert.notEqual(paying.kind, "credit");
  const strip = ({ id, ...bill }) => bill;
  assert.deepEqual(strip(named(after.plans, "Gym")[0]), { name: "Gym", accountId: paying.id, amount: "45.00", cadence: "monthly", firstDue: day(10) });
  assert.deepEqual(strip(named(after.plans, "Laptop")[0]), { name: "Laptop", accountId: paying.id, amount: "1299.00", cadence: "monthly", firstDue: day(20), endsOn: day(20) });
  assert.equal(named(after.plans, "Tutoring").length + named(after.plans, "Car").length, 0);
  assert.deepEqual(after.plans.scenarios, before.plans.scenarios);
  assert.deepEqual(after.entries, before.entries);
  assert.deepEqual(after.accounts, before.accounts);
  console.log("iOS promoted “Pair promotion” into exactly one Gym and one Laptop bill with exact amounts; income and the loan stayed hypothetical.");

  await page.goto(url + "#multiverse");
  await page.getByRole("button", { name: /^Pair promotion/ }).click();
  await page.getByRole("button", { name: "Promote to plan" }).click();
  await expect(dialog.getByRole("heading", { name: "Already in your plan" })).toBeVisible({ timeout: 30_000 });
  await expect(dialog.getByText("Everything this scenario plans is already in your plan.")).toBeVisible();
  await expect(dialog.getByRole("button", { name: "Confirm and create 0 records" })).toBeDisabled();
  await page.screenshot({ path: report + "/browser-promotion.png", fullPage: true });
  await expect.poll(async () => { const plans = (await wallet()).plans; return [named(plans, "Gym").length, named(plans, "Laptop").length, named(plans, "Streaming").length].join(); }, { timeout: 60_000 }).toBe("1,1,1");
  console.log("The browser finds iOS's records already planned and offers nothing to create; no promotion was duplicated and the ledger is unchanged.");
} catch (failure) {
  await page.screenshot({ path: report + "/browser-failure.png", fullPage: true }).catch(() => undefined);
  throw failure;
} finally { await browser.close(); }
