import { expect, test } from "@playwright/test";
import { randomUUID } from "node:crypto";
import { addDays } from "../lib/intelligence";
import { dayKey } from "../lib/money";
import { axe, backend, openSample, readWallet, remoteChange } from "./support";

test("goals replay offline, appear in the feed and compare funding without ledger entries", async ({ page, context }) => {
  const cash = (await readWallet()).accounts.find((item) => item.kind === "chequing" && item.currency === "CAD")!;
  await remoteChange({ kind: "income", accountId: cash.id, amount: "25000.00", date: dayKey(), description: "Goals funding fixture" });
  const before = await readWallet();
  const name = process.env.BARYA_GOALS_SHARED ?? `Reserve ${randomUUID().slice(0, 6)}`;
  await openSample(page);
  await page.getByRole("link", { name: "Future", exact: true }).click();
  await page.getByRole("link", { name: "Goals", exact: true }).click();
  await expect(page.getByRole("heading", { name: "Savings goals" })).toBeVisible();
  await page.evaluate(async () => { await navigator.serviceWorker.ready; });
  await expect.poll(() => page.evaluate(async () => !!await (await caches.open("barya-workspace-v1")).match("/workspace"))).toBe(true);
  await context.setOffline(true);
  await page.getByRole("button", { name: "New goal" }).click();
  let editor = page.getByRole("dialog", { name: "New savings goal" });
  await editor.getByLabel("Goal name").fill(name);
  await editor.getByLabel("Target (CAD)").fill("120.00");
  await editor.getByLabel("Deadline").fill(addDays(dayKey(), 30));
  await editor.getByLabel("Weekly contribution (CAD)").fill("60.00");
  await editor.getByRole("button", { name: "Save goal" }).click();

  const goal = page.getByRole("region", { name, exact: true });
  await expect(goal.getByText("Waiting to sync")).toBeVisible();
  expect((await readWallet()).plans.goals?.find((item) => item.name === name)).toBeUndefined();
  await context.setOffline(false);
  const chart = goal.getByRole("slider", { name: `${name} funding trajectory` });
  await expect(chart).toBeVisible({ timeout: 15000 });
  await context.setOffline(true);
  await page.reload();
  await expect(chart).toBeVisible({ timeout: 10000 });
  await context.setOffline(false);
  const posted = await readWallet();
  const record = posted.plans.goals!.find((item) => item.name === name)!;
  expect(posted.entries).toEqual(before.entries);
  const feed = await (await backend(`/v1/wallet/feed?after=${before.version}`)).json();
  expect(feed.planChanges).toBeGreaterThanOrEqual(1);
  expect(feed.plans.goals).toContainEqual(record);

  await goal.getByRole("button", { name: "Edit goal" }).click();
  editor = page.getByRole("dialog", { name: "Edit goal" });
  await editor.getByLabel("Weekly contribution (CAD)").fill("120.00");
  await editor.getByRole("button", { name: "Compare strategy" }).click();
  const comparison = page.getByRole("dialog", { name: "Compare funding in Multiverse" });
  await expect(comparison.getByText(/→/)).toContainText("$120.00 projected");
  expect((await readWallet()).version).toBe(posted.version);
  await comparison.getByRole("button", { name: "Save to Multiverse" }).click();
  await expect.poll(async () => (await readWallet()).plans.scenarios.some((item) => item.goal?.id === record.id)).toBe(true);
  const saved = await readWallet();
  const strategy = saved.plans.scenarios.find((item) => item.goal?.id === record.id)!.goal!;
  const decision = await backend("/v1/decisions/evaluate", { currency: "CAD", anchorDate: dayKey(), goal: strategy,
    decision: { kind: "purchase", description: "Large hypothetical purchase", date: addDays(dayKey(), 1), amount: "28000.00" } });
  expect(decision.ok).toBe(true);
  const result = await decision.json();
  expect(result.baseline.goals[0].projected).toBe("120.00");
  expect(result.options[0].branch.goals[0].projected).toBe("0.00");
  expect(result.options[0].branch.goalOverride).toEqual(strategy);
  expect((await readWallet()).version).toBe(saved.version);
  await page.goto("/workspace#decisions");
  await page.getByLabel("Savings strategy").selectOption({ label: `${name} strategy` });
  await page.getByLabel("Price (CAD)").fill("28000.00");
  await expect(page.locator(".goal-outcomes")).toContainText("$0.00 projected");
  await page.goto("/workspace#goals");

  await remoteChange({ kind: "goal", goal: { ...record, name: `${name} updated` } });
  await expect(page.getByRole("region", { name: `${name} updated`, exact: true })).toBeVisible({ timeout: 15000 });
  expect((await readWallet()).entries).toEqual(before.entries);
});

test("web reads a goal created by the native app", async ({ page }, info) => {
  test.skip(!process.env.BARYA_GOALS_SHARED, "Run after the paired native goals test.");
  await openSample(page);
  await page.goto("/workspace#goals");
  const goal = page.getByRole("region", { name: "Simulator reserve", exact: true });
  await expect(goal.getByRole("slider", { name: "Simulator reserve funding trajectory" })).toBeVisible();
  expect((await readWallet()).plans.goals?.find(({ name }) => name === "Simulator reserve")).toMatchObject({
    target: "200.00", strategy: "weekly", amount: "50.00",
  });
  expect(await axe(page)).toEqual([]);
  await page.screenshot({ path: info.outputPath("goals-desktop.png"), fullPage: true, animations: "disabled" });
  await page.setViewportSize({ width: 390, height: 844 });
  await expect.poll(() => page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(390);
  await page.screenshot({ path: info.outputPath("goals-phone.png"), fullPage: true, animations: "disabled" });
});
