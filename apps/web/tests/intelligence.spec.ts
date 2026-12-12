import { expect, test, type Page } from "@playwright/test";
import { randomUUID } from "node:crypto";
import type { Forecast, Inbox, PaychequeReview } from "../lib/model";
import { cents, dayKey, money, proseDates } from "../lib/money";
import { axe, backend, capture, openSample, readWallet, remoteChange } from "./support";

const inboxDay = "2026-09-25";

async function readInbox() {
  const response = await backend("/v1/inbox", { anchorDate: inboxDay });
  expect(response.ok).toBeTruthy();
  return response.json() as Promise<Inbox>;
}

async function readForecast(days = 60) {
  const response = await backend("/v1/forecast", { currency: "CAD", anchorDate: dayKey(), days });
  expect(response.ok).toBeTruthy();
  return response.json() as Promise<Forecast>;
}

async function open(page: Page, hash: string) {
  await openSample(page);
  await page.goto(`/workspace#${hash}`);
}

test("Today drills from each figure to its source records", async ({ page }, info) => {
  await openSample(page);
  const briefing = page.getByRole("region", { name: /before payday/i });
  await briefing.getByText("How this is calculated").click();
  await expect(briefing.getByText(/lowest projected balance from today/)).toBeVisible();
  expect(await axe(page)).toEqual([]);
  await capture(page, info.outputPath("today"));

  await briefing.getByRole("button", { name: /\$/ }).first().click();
  const payday = page.getByRole("dialog", { name: "Before payday" });
  await expect(payday.getByText(/Lowest projected cash on/)).toBeVisible();
  await expect(payday.getByRole("heading", { name: "Then" })).toBeVisible();
  await payday.getByRole("button", { name: "Close dialog" }).click();

  const ahead = page.getByRole("region", { name: "Next 14 days" });
  await ahead.getByRole("button", { name: /Paycheque/ }).first().click();
  const cheque = page.getByRole("dialog", { name: "Paycheque estimate" });
  await expect(cheque.getByText("Estimated net", { exact: true })).toBeVisible();
  await expect(cheque.getByText("Gross pay")).toBeVisible();
  await cheque.getByRole("button", { name: "Close dialog" }).click();

  await page.getByRole("region", { name: "This month" }).getByRole("button", { name: /^Spending/ }).click();
  const spending = page.getByRole("dialog", { name: "Spending this month" });
  await expect(spending.getByRole("table")).toBeVisible();
  await spending.getByRole("button", { name: "Close dialog" }).click();

  await page.getByRole("button", { name: /Decisions? needs? you/ }).click();
  await expect(page).toHaveURL(/#inbox$/);
});

test("the payday chart keeps the plot in place while scrubbing with reduced motion", async ({ page }) => {
  await page.emulateMedia({ colorScheme: "dark", reducedMotion: "reduce" });
  await page.setViewportSize({ width: 390, height: 844 });
  const forecast = await readForecast();
  await openSample(page);
  const slider = page.getByRole("slider", { name: "Cash until payday" });
  await slider.scrollIntoViewIfNeeded();
  const before = await slider.boundingBox();
  expect(before).not.toBeNull();
  await slider.press("Home");
  await expect(slider).toHaveAttribute("aria-valuenow", "0");
  const amount = money(cents(forecast.openingBalance), "CAD");
  await expect(slider).toHaveAttribute("aria-valuetext", /projected/);
  const tooltip = slider.locator(".chart-tooltip");
  await expect(tooltip).toBeVisible();
  await expect(tooltip).toContainText(amount);
  expect((await slider.boundingBox())?.height).toBe(before?.height);
  await slider.press("End");
  const end = await slider.getAttribute("aria-valuemax");
  await expect(slider).toHaveAttribute("aria-valuenow", end!);
  await slider.press("ArrowLeft");
  await expect(slider).toHaveAttribute("aria-valuenow", String(Number(end) - 1));
  await expect(slider.locator(".chart-reveal")).toHaveCSS("animation-name", "none");

  await page.mouse.move(before!.x + before!.width * 0.7, before!.y + before!.height / 2);
  await page.mouse.down();
  await page.mouse.move(before!.x + before!.width + 30, before!.y + before!.height / 2);
  await expect(slider).toHaveAttribute("aria-valuenow", end!);
  await page.mouse.up();
  expect((await slider.boundingBox())?.height).toBe(before?.height);
});

test("Inbox dismisses and snoozes findings, which persist after reload", async ({ page }, info) => {
  // Three fixed weekly cheques: two overdue, one matched by a candidate deposit.
  await page.clock.setFixedTime(new Date(inboxDay + "T12:00:00"));
  const job = randomUUID();
  await remoteChange({ kind: "account", name: "Inbox fixture", accountKind: "chequing", currency: "CAD", date: "2026-09-01", amount: "0.00" });
  const accountId = (await readWallet()).accounts.find(a => a.name === "Inbox fixture")!.id;
  await remoteChange({ kind: "employment", employment: {
    id: job, accountId, name: "September fixture", province: "AB", timezone: "America/Edmonton",
    payType: "salary", frequency: "weekly", periodEnd: "2026-09-04", payDelayDays: 0, payDateRule: "exact",
    startDate: "2026-09-05", endDate: "2026-09-25", rates: [{ from: "2026-09-05", amount: "52000.00" }], weeklyHours: "40",
  } });
  const review = await backend("/v1/paycheques/review", { anchorDate: inboxDay });
  expect(review.ok).toBeTruthy();
  const due = ((await review.json()) as PaychequeReview).paycheques.find(p => p.employmentId === job && p.payDate === inboxDay)!;
  await remoteChange({ kind: "income", accountId, amount: due.expectedNet, date: inboxDay, description: "September fixture payroll" });
  const missing = (await readInbox()).findings.filter((finding) => finding.rule === "missing_paycheque" && finding.status === "open" && finding.title.includes("September fixture"));
  expect(missing.length).toBeGreaterThanOrEqual(2);
  await open(page, "inbox");
  const critical = page.getByRole("region", { name: /Needs action/ });
  await expect(critical.getByRole("button", { name: proseDates(missing[0].title) })).toBeVisible();
  await expect(critical.getByText("Why it matters")).toBeVisible();
  await expect(page.getByRole("region", { name: "Paycheques to confirm" }).locator(".review-row").filter({ hasText: "September fixture" }).getByText("Strong match")).toBeVisible();
  expect(await axe(page)).toEqual([]);
  await capture(page, info.outputPath("inbox"));

  const first = critical.getByRole("listitem").filter({ hasText: proseDates(missing[0].title) }).first();
  await first.getByRole("button", { name: "It was not paid" }).click();
  await expect(critical.getByRole("button", { name: proseDates(missing[0].title) })).toHaveCount(0);
  const second = critical.getByRole("listitem").filter({ hasText: proseDates(missing[1].title) }).first();
  await second.getByRole("button", { name: proseDates(missing[1].title) }).click();
  await second.getByRole("button", { name: "Snooze 7 days" }).click();
  await expect(critical.getByRole("button", { name: proseDates(missing[1].title) })).toHaveCount(0);
  const statuses = async () => Object.fromEntries((await readInbox()).findings.map((finding) => [finding.fingerprint, finding.status]));
  await expect.poll(async () => [(await statuses())[missing[0].fingerprint], (await statuses())[missing[1].fingerprint]], { timeout: 15_000 }).toEqual(["dismissed", "snoozed"]);

  await page.reload();
  await expect(page.getByRole("navigation", { name: "Today views" }).getByRole("link", { name: /Inbox/ })).toHaveAttribute("aria-current", "page");
  const closed = page.locator(".inbox-closed");
  await closed.getByText("Dismissed and snoozed").click();
  await expect(closed.getByText(proseDates(missing[0].title))).toBeVisible();
  await expect(closed.getByText(/Snoozed until/)).toBeVisible();
});

test("Chronos zooms, scrubs into the future and inspects a day's events", async ({ page }, info) => {
  const payday = (await readForecast(30)).events.find((event) => event.kind === "paycheck")!;
  await open(page, "chronos");
  const timeline = page.getByRole("slider", { name: "Chronos timeline" });
  await expect(timeline).toBeVisible();
  await page.getByRole("group", { name: "Zoom" }).getByRole("button", { name: "1Y" }).click();
  await expect(timeline).toHaveAttribute("aria-valuemax", /^7\d\d$/);
  await page.getByRole("group", { name: "Zoom" }).getByRole("button", { name: "30D" }).click();
  await expect(timeline).toHaveAttribute("aria-valuemax", "60");

  // Pointer scrubbing, then the keyboard: T returns to today and arrows step a day at a time.
  const box = (await timeline.boundingBox())!;
  await page.mouse.click(box.x + box.width * .1, box.y + box.height / 2);
  await expect(page.getByRole("heading", { name: "Posted that day" })).toBeVisible();
  await timeline.press("t");
  await expect(timeline).toHaveAttribute("aria-valuenow", "30");
  const ahead = Math.round((Date.parse(payday.date) - Date.parse(dayKey())) / 86_400_000);
  for (let i = 0; i < ahead; i++) await timeline.press("ArrowRight");
  await expect(timeline).toHaveAttribute("aria-valuetext", /1 event|\d events/);
  const inspector = page.getByRole("region", { name: "Expected that day" });
  await inspector.getByRole("button", { name: new RegExp(payday.description) }).click();
  await expect(page.getByRole("dialog", { name: "Paycheque estimate" }).getByText("Estimated net", { exact: true })).toBeVisible();
  await page.getByRole("button", { name: "Close dialog" }).click();
  await page.getByRole("button", { name: "Replay last month" }).click();
  await expect(page.getByRole("button", { name: "Stop" })).toBeVisible();
  await capture(page, info.outputPath("chronos"));
});

test("Multiverse creates, forks and compares branches, then promotes one to planned records", async ({ page }, info) => {
  const tag = randomUUID().slice(0, 6);
  const before = await readWallet();
  await open(page, "multiverse");
  const addScenario = async (name: string) => {
    const dialog = page.getByRole("dialog", { name: "New scenario" });
    await dialog.getByRole("textbox", { name: "Scenario name" }).fill(name);
    await dialog.getByRole("button", { name: "Save" }).click();
    await expect(page.getByRole("heading", { name, exact: true })).toBeVisible({ timeout: 15_000 });
  };
  const addChange = async (fill: (dialog: ReturnType<Page["getByRole"]>) => Promise<void>) => {
    await page.getByRole("button", { name: "Add change" }).click();
    const dialog = page.getByRole("dialog", { name: "Add change" });
    await fill(dialog);
    await dialog.getByRole("button", { name: "Save change" }).click();
    await expect(dialog).toHaveCount(0, { timeout: 15_000 });
  };

  await page.getByRole("button", { name: "New scenario" }).click();
  await addScenario(`Gym ${tag}`);
  await addChange(async (dialog) => {
    await dialog.getByRole("combobox", { name: "Change" }).selectOption("recurring");
    await dialog.getByRole("textbox", { name: "Description" }).fill(`Gym ${tag}`);
    await dialog.getByRole("textbox", { name: "Amount (CAD)" }).fill("45.00");
  });
  await expect(page.getByText(new RegExp(`Gym ${tag} · \\$45\\.00 monthly`))).toBeVisible({ timeout: 15_000 });

  await page.getByRole("button", { name: "Fork" }).click();
  const fork = page.getByRole("dialog", { name: "Fork scenario" });
  await fork.getByRole("textbox", { name: "Scenario name" }).fill(`Gym and bike ${tag}`);
  await fork.getByRole("button", { name: "Save" }).click();
  await expect(page.getByRole("heading", { name: `Gym and bike ${tag}`, exact: true })).toBeVisible({ timeout: 15_000 });
  await addChange(async (dialog) => {
    await dialog.getByRole("textbox", { name: "Description" }).fill(`Bike ${tag}`);
    await dialog.getByRole("textbox", { name: "Amount (CAD)" }).fill("640.00");
  });
  await expect.poll(async () => (await readWallet()).plans.scenarios.find((item) => item.name === `Gym and bike ${tag}`)?.changes.length).toBe(2);
  const saved = (await readWallet()).plans.scenarios;
  const parent = saved.find((item) => item.name === `Gym ${tag}`)!;
  expect(saved.find((item) => item.name === `Gym and bike ${tag}`)).toMatchObject({ parentId: parent.id, refresh: "live" });

  const table = page.getByRole("table");
  await expect(table.getByRole("columnheader", { name: `Gym ${tag}`, exact: true })).toBeVisible({ timeout: 15_000 });
  await expect(table.getByRole("columnheader", { name: `Gym and bike ${tag}` })).toBeVisible();
  await expect(table.getByRole("row", { name: /Ending cash/ }).getByRole("cell")).toHaveCount(3);
  expect(await axe(page)).toEqual([]);
  await capture(page, info.outputPath("multiverse"));

  await page.getByRole("button", { name: "Promote to plan" }).click();
  const promote = page.getByRole("dialog", { name: "Promote to plan" });
  await expect(promote.getByText(`Bill “Gym ${tag}”: $45.00 monthly`, { exact: false })).toBeVisible();
  await expect(promote.getByText(`One-time bill “Bike ${tag}”: $640.00`, { exact: false })).toBeVisible();
  expect((await readWallet()).plans.obligations.some((bill) => bill.name === `Bike ${tag}`)).toBe(false);
  await promote.getByRole("button", { name: "Confirm and create 2 records" }).click();
  await expect(page.getByRole("heading", { name: /^Projected cash on/ })).toBeVisible();
  await expect(page.locator(".bill-list").getByText(`Bike ${tag}`)).toBeVisible({ timeout: 15_000 });
  await expect(page.locator(".bill-list").getByText(`Gym ${tag}`)).toBeVisible();
  const after = await readWallet();
  const bike = after.plans.obligations.find((bill) => bill.name === `Bike ${tag}`)!;
  expect(bike.endsOn).toBe(bike.firstDue);
  expect(after.entries.length).toBe(before.entries.length);
});

test("Decision Lab compares financing a vehicle with paying cash and saves an option", async ({ page }, info) => {
  await open(page, "decisions");
  await page.getByRole("button", { name: "Finance or pay cash for a vehicle" }).click();
  const form = page.getByRole("form", { name: "Finance or pay cash for a vehicle" });
  await form.getByRole("textbox", { name: "Price (CAD)" }).fill("18000.00");
  await form.getByRole("textbox", { name: "Down payment (CAD)" }).fill("2000.00");
  await form.getByRole("textbox", { name: /Insurance, fuel/ }).fill("180.00");
  const finance = page.getByRole("article", { name: "Finance" });
  const cash = page.getByRole("article", { name: "Pay cash" });
  await expect(finance).toBeVisible({ timeout: 15_000 });
  await expect(cash.getByText("In a year")).toBeVisible();
  await expect(finance.getByText(/debt \$/)).toBeVisible();
  await expect(cash.getByText("Runway")).toBeVisible();
  await page.getByText("Assumptions and notes").click();
  await expect(page.getByText(/Nothing is saved until you keep it as a scenario/)).toBeVisible();
  await capture(page, info.outputPath("decisions"));
  await finance.getByRole("button", { name: "Save as scenario" }).click();
  await expect(finance.getByRole("button", { name: "Saved as scenario" })).toBeDisabled();
  await expect.poll(async () => (await readWallet()).plans.scenarios.find((item) => item.name === "Finance")?.changes.map(({ kind }) => kind)).toEqual(["loan", "recurring"]);
});

test("Autopilot previews a rule, runs it once and reports the envelope", async ({ page }, info) => {
  const tag = randomUUID().slice(0, 6);
  const entries = (await readWallet()).entries.length;
  await open(page, "autopilot");
  await expect(page.getByText("Autopilot never moves money", { exact: false })).toBeVisible();
  await page.getByRole("button", { name: "New rule" }).click();
  const editor = page.getByRole("dialog", { name: "New rule" });
  await editor.getByRole("textbox", { name: "Rule name" }).fill(`Treats ${tag}`);
  await editor.getByRole("combobox", { name: "Trigger" }).selectOption("transaction_recorded");
  await editor.getByRole("checkbox", { name: "Include events already in my ledger" }).check();
  await editor.getByRole("button", { name: "Add condition" }).click();
  await editor.getByRole("textbox", { name: "Value" }).fill("Driftwood");
  await editor.getByRole("textbox", { name: "Envelope" }).fill(`Treats ${tag}`);
  await editor.getByRole("combobox", { name: "As" }).selectOption("fixed");
  await editor.getByRole("textbox", { name: "Amount (CAD)" }).fill("2.00");
  await capture(page, info.outputPath("autopilot-editor"), editor);
  await editor.getByRole("button", { name: "Save rule" }).click();
  const rule = page.getByRole("region", { name: "Rules" }).getByRole("listitem").filter({ hasText: `Treats ${tag}` });
  await expect(rule.getByText("Off")).toBeVisible({ timeout: 15_000 });

  // The rule previews while it is still off; nothing is enabled until the person confirms.
  await rule.getByRole("button", { name: "Preview" }).click();
  const review = page.getByRole("region", { name: `Dry run: Treats ${tag}` });
  await expect(review.getByText("it runs 1 time now", { exact: false })).toBeVisible({ timeout: 15_000 });
  await expect(review.getByText(`Treats ${tag}: $2.00`)).toBeVisible();
  await capture(page, info.outputPath("autopilot"));
  await expect(rule.getByText("Off")).toBeVisible();
  await review.getByRole("button", { name: "Enable and run" }).click();
  await expect(page.getByText(/Autopilot ran 1 time/)).toBeVisible({ timeout: 15_000 });
  const history = page.getByRole("region", { name: "History" });
  await expect(history.getByText("Succeeded").first()).toBeVisible();
  await expect(history.getByText("Driftwood Coffee").first()).toBeVisible();
  await expect(page.getByRole("region", { name: "Envelopes" }).getByText("$2.00")).toBeVisible({ timeout: 15_000 });
  expect((await readWallet()).entries.length).toBe(entries);

  await rule.getByRole("button", { name: "Turn off" }).click();
  await expect(rule.getByText("Off")).toBeVisible({ timeout: 15_000 });
});
