import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { writeFile } from "node:fs/promises";
import { chromium, expect } from "@playwright/test";

const [url, report] = process.argv.slice(2);
const minor = (value) => { const [whole, fraction = ""] = value.replace("-", "").split("."); return BigInt(whole + (fraction + "00").slice(0, 2)) * (value.startsWith("-") ? -1n : 1n); };
const wire = (value) => `${value / 100n}.${String(value % 100n).padStart(2, "0")}`;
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
  async function autopilot(body) {
    const response = await post("autopilot/run", { anchorDate: today, ...body });
    assert.equal(response.status(), 200, await response.text());
    return response.json();
  }

  await change({ kind: "account", name: "Autopilot pair", accountKind: "chequing", currency: "CAD", date: today, amount: "0.00" });
  const accountId = (await wallet()).accounts.find((a) => a.name === "Autopilot pair").id;
  await change({ kind: "income", accountId, amount: "1234.55", date: today, description: "Pair bonus" });
  const baseline = await autopilot({ dryRun: true });
  const savingsBefore = minor(baseline.envelopes.find((e) => e.name === "Savings")?.amount ?? "0.00");
  const before = await wallet();
  await writeFile(report + "/browser-ready", "ready\n");

  const ruleRuns = (result, id) => result.history.filter((run) => run.automationId === id);
  await expect.poll(async () => (await autopilot({ dryRun: true })).history.some((run) => run.automation === "Pair savings"), { timeout: 180_000 }).toBe(true);
  const state = await autopilot({ dryRun: true });
  const rule = state.rules.find((r) => r.name === "Pair savings");
  assert.equal(rule.enabled, true);
  assert.equal(rule.since, 0);
  assert.equal(rule.trigger.kind, "transaction_recorded");
  assert.deepEqual(rule.conditions, [{ field: "description", op: "contains", value: "Pair bonus" }]);
  // The server stores amounts in canonical form (10 becomes 10.00), so compare minor units.
  assert.deepEqual(rule.actions.map((a) => ({ ...a, amount: minor(a.amount) })), [{ kind: "allocate", envelope: "Savings", mode: "percent", amount: 1000n }]);

  // 10% of the recorded income, rounded half up to the cent, computed from the ledger entry.
  const entry = before.entries.find((e) => e.description === "Pair bonus");
  const amount = minor(entry.amount);
  const expected = ((amount < 0n ? -amount : amount) * 1000n + 5000n) / 10000n;
  const runs = ruleRuns(state, rule.id);
  assert.equal(runs.length, 1);
  assert.deepEqual(runs[0].records.map((r) => [r.kind, r.envelope, r.amount]), [["allocation", "Savings", wire(expected)]]);
  assert.equal(minor(state.envelopes.find((e) => e.name === "Savings").amount), savingsBefore + expected);
  console.log(`iOS created, previewed and ran "Pair savings": one allocation of ${wire(expected)} to Savings, matching 10% of ${entry.amount}.`);

  for (const body of [{}, {}, { automationId: rule.id }]) {
    const again = await autopilot(body);
    assert.equal(again.runs.filter((run) => run.automationId === rule.id).length, 0);
  }
  const settled = await autopilot({ dryRun: true });
  assert.equal(ruleRuns(settled, rule.id).length, 1);
  assert.equal(minor(settled.envelopes.find((e) => e.name === "Savings").amount), savingsBefore + expected);
  const unchanged = await wallet();
  assert.deepEqual(unchanged.entries, before.entries);
  assert.deepEqual(unchanged.accounts, before.accounts);
  console.log("Three more real runs added nothing: the event ran the rule once, the envelope held, and ledger entries and balances are unchanged.");

  const checked = (await wallet()).version;
  await page.goto(url + "#autopilot");
  const row = page.locator(".rule-list li").filter({ hasText: "Pair savings" });
  await expect(row.getByText("Enabled")).toBeVisible({ timeout: 30_000 });
  await expect(page.locator(".autopilot-envelopes").getByText("Savings")).toBeVisible();
  const editing = (await wallet()).version;
  if (editing !== checked) {
    const feed = await (await page.request.get(new URL(`/api/wallet/feed?after=${checked}`, url).href, { headers })).json();
    console.log(`The wallet moved from version ${checked} to ${editing} before the edit: ${JSON.stringify({ entries: feed.entries?.length, planChanges: feed.planChanges, accounts: feed.accounts?.length })}`);
  }
  await row.getByRole("button", { name: "Edit" }).click();
  const dialog = page.getByRole("dialog", { name: "Edit rule" });
  await dialog.getByRole("textbox", { name: "Rule name" }).fill("Pair savings web");
  await dialog.getByRole("button", { name: "Save rule" }).click();
  await dialog.waitFor({ state: "hidden" });
  // A stale browser copy is asked to review; applying to the latest ledger is the person's choice.
  const review = page.getByRole("button", { name: "Apply to latest ledger" });
  if (await review.waitFor({ state: "visible", timeout: 5_000 }).then(() => true, () => false)) {
    console.log(`The browser's copy was behind (server version ${(await wallet()).version}); applying the edit to the latest ledger.`);
    await review.click();
  }
  await expect.poll(async () => (await autopilot({ dryRun: true })).rules.find((r) => r.id === rule.id).name, { timeout: 30_000 }).toBe("Pair savings web");
  const renamed = page.locator(".rule-list li").filter({ hasText: "Pair savings web" });
  await renamed.getByRole("button", { name: "Turn off" }).click();
  await expect.poll(async () => {
    const latest = (await autopilot({ dryRun: true })).rules.find((r) => r.id === rule.id);
    return `${latest.name}:${latest.enabled}`;
  }, { timeout: 30_000 }).toBe("Pair savings web:false");
  await page.screenshot({ path: report + "/browser-autopilot.png", fullPage: true });
  const final = await wallet();
  assert.deepEqual(final.entries, before.entries);
  assert.deepEqual(final.accounts, before.accounts);
  console.log("The browser renamed the rule and turned it off; iOS must show the change. The ledger is unchanged.");
} catch (failure) {
  await page.screenshot({ path: report + "/browser-failure.png", fullPage: true }).catch(() => undefined);
  throw failure;
} finally { await browser.close(); }
