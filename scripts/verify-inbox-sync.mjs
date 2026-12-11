import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { writeFile } from "node:fs/promises";
import { chromium, expect } from "@playwright/test";

const [url, report] = process.argv.slice(2);
const browser = await chromium.launch();
try {
  const page = await browser.newPage();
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
  async function inbox() {
    const response = await post("inbox", { anchorDate: today });
    assert.equal(response.status(), 200);
    return response.json();
  }

  // Three weekly cheques relative to today: two overdue, one matched by a candidate deposit.
  const job = randomUUID();
  await change({ kind: "account", name: "Inbox pair", accountKind: "chequing", currency: "CAD", date: day(-30), amount: "0.00" });
  const accountId = (await wallet()).accounts.find((a) => a.name === "Inbox pair").id;
  await change({ kind: "employment", employment: {
    id: job, accountId, name: "Pair fixture", province: "AB", timezone: "America/Edmonton", payType: "salary", frequency: "weekly",
    periodEnd: day(-21), payDelayDays: 0, payDateRule: "exact", startDate: day(-20), endDate: today, rates: [{ from: day(-20), amount: "52000.00" }], weeklyHours: "40",
  } });
  const review = await (await post("paycheques/review", { anchorDate: today })).json();
  const due = review.paycheques.find((p) => p.employmentId === job && p.payDate === today);
  await change({ kind: "income", accountId, amount: due.expectedNet, date: today, description: "Pair fixture payroll" });
  const missing = (await inbox()).findings.filter((f) => f.rule === "missing_paycheque" && f.status === "open" && f.title.includes("Pair fixture"));
  assert.ok(missing.length >= 2, JSON.stringify(missing.map((f) => f.title)));
  const before = await wallet();
  await writeFile(report + "/browser-ready", "ready\n");

  const mine = (current) => current.findings.filter((f) => f.rule === "missing_paycheque" && f.title.includes("Pair fixture"));
  await expect.poll(async () => mine(await inbox()).filter((f) => f.status === "dismissed").length, { timeout: 180_000 }).toBe(1);
  const dismissed = mine(await inbox()).find((f) => f.status === "dismissed");
  console.log(`iOS dismissed "${dismissed.title}" and the server inbox reports it.`);

  await page.goto(url + "#inbox");
  const closed = page.locator("details.inbox-closed");
  await closed.locator("summary").click();
  await expect(closed.getByText(/Pair fixture/).first()).toBeVisible({ timeout: 30_000 });
  const open = page.locator("li.finding").filter({ hasText: "Pair fixture" }).first();
  const toggle = open.locator("button.finding-toggle");
  if (await toggle.getAttribute("aria-expanded") !== "true") await toggle.click();
  await open.getByRole("button", { name: "Snooze 7 days" }).click();
  await expect.poll(async () => mine(await inbox()).filter((f) => f.status === "snoozed").length, { timeout: 30_000 }).toBe(1);
  const snoozed = mine(await inbox()).find((f) => f.status === "snoozed");
  assert.equal(snoozed.snoozedUntil, day(7));
  await page.screenshot({ path: report + "/browser-inbox.png", fullPage: true });
  console.log(`The browser showed the dismissal and snoozed "${snoozed.title}" until ${snoozed.snoozedUntil}.`);

  const after = await wallet();
  assert.deepEqual(after.entries, before.entries);
  assert.deepEqual(after.accounts, before.accounts);
  console.log("Inbox decisions synchronized in both directions; ledger entries and balances are unchanged.");
} finally { await browser.close(); }
