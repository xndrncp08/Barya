import assert from "node:assert/strict";
import { writeFile } from "node:fs/promises";
import { chromium, expect } from "@playwright/test";

const [url, report] = process.argv.slice(2);
const browser = await chromium.launch();
try {
  const page = await browser.newPage();
  await page.goto(url);
  await page.getByRole("button", { name: "Open sample workspace" }).click();
  await page.getByRole("heading", { name: "Today", exact: true }).waitFor();
  await page.goto(url + "#multiverse");
  await page.getByRole("heading", { name: "Branches" }).waitFor();
  const me = await (await page.request.get(new URL("/api/me", url).href)).json();
  async function wallet() {
    const response = await page.request.get(new URL("/api/wallet", url).href, { headers: { "x-barya-user": me.id } });
    assert.equal(response.status(), 200);
    return response.json();
  }
  const before = await wallet();
  await writeFile(report + "/browser-ready", "ready\n");
  const row = page.getByRole("button", { name: /^Native scenario/ });
  await row.waitFor({ timeout: 180_000 });
  await row.click();
  await page.getByRole("button", { name: "Add change" }).click();
  const change = page.getByRole("dialog", { name: "Add change" });
  await change.getByRole("combobox", { name: "Change" }).selectOption("recurring");
  await change.getByRole("textbox", { name: "Description" }).fill("Transit pass");
  await change.getByRole("textbox", { name: /Amount/ }).fill("57.83");
  await change.getByRole("button", { name: "Save change" }).click();
  await change.waitFor({ state: "hidden" });
  await page.getByRole("button", { name: "Rename" }).click();
  const rename = page.getByRole("dialog", { name: "Rename scenario" });
  await rename.getByRole("textbox", { name: "Scenario name" }).fill("Browser revision");
  await rename.getByRole("combobox", { name: "Evaluate" }).selectOption("pinned");
  await rename.getByRole("button", { name: "Save" }).click();
  await page.getByLabel("Show archived").check();
  const copyRow = page.getByRole("button", { name: /^Copy of Browser revision/ });
  await copyRow.waitFor({ timeout: 120_000 });
  await copyRow.click();
  await expect(page.getByRole("button", { name: "Restore" })).toBeVisible({ timeout: 30_000 });
  const after = await wallet();
  const src = after.plans.scenarios.find(s => s.name === "Browser revision");
  const copy = after.plans.scenarios.find(s => s.name === "Copy of Browser revision");
  assert.equal(copy.archived, true);
  assert.equal(src.archived, false);
  assert.notEqual(copy.id, src.id);
  assert.equal(copy.baseVersion, before.version);
  assert.equal(copy.baseVersion, src.baseVersion);
  assert.equal(copy.refresh, "pinned");
  assert.deepEqual(copy.changes, src.changes);
  assert.deepEqual(copy.changes.map(c => [c.kind, c.amount]), [["purchase", "18.42"], ["recurring", "57.83"]]);
  const projection = await page.request.post(new URL("/api/multiverse/evaluate", url).href, {
    headers: { origin: new URL(url).origin, "x-barya-user": me.id },
    data: { anchorDate: src.changes[0].date, currency: "CAD", days: 90, scenarioIds: [src.id, copy.id] },
  });
  assert.equal(projection.status(), 200);
  const { branches, baseline } = await projection.json();
  assert.equal(branches[0].evaluatedAt, before.version);
  assert.equal(branches[1].evaluatedAt, before.version);
  assert.deepEqual(branches[0].points, branches[1].points);
  assert.deepEqual(branches[0].assumptions, branches[1].assumptions);
  assert.notEqual(baseline.metrics.endingBalance, branches[0].metrics.endingBalance);
  assert.deepEqual(after.entries, before.entries);
  assert.deepEqual(after.accounts, before.accounts);
  const forkRow = page.getByRole("button", { name: /^Fork of Browser revision/ });
  await forkRow.waitFor({ timeout: 60_000 });
  await forkRow.click();
  const child = (await wallet()).plans.scenarios.find(s => s.name === "Fork of Browser revision");
  assert.equal(child.parentId, src.id);
  assert.equal(child.refresh, src.refresh);
  assert.equal(child.baseVersion, src.baseVersion);
  assert.deepEqual(child.changes, src.changes);
  await page.getByRole("button", { name: "Remove Native purchase" }).click();
  await expect(page.getByRole("button", { name: "Remove Native purchase" })).toHaveCount(0);
  await expect.poll(async () => (await wallet()).plans.scenarios.find(s => s.id === child.id).changes.length).toBe(1);
  const final = await wallet();
  assert.deepEqual(final.plans.scenarios.find(s => s.id === src.id), src);
  assert.deepEqual(final.entries, before.entries);
  assert.deepEqual(final.accounts, before.accounts);
  console.log("The native fork inherited its pinned parent. Editing the child in the browser preserved the parent and ledger.");
  console.log("Native creation, browser edit, native comparison, duplication and archive synchronized. Pinned assumptions, ledger and balances verified.");
} finally { await browser.close(); }
