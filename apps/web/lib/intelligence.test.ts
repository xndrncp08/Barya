import { test } from "node:test";
import assert from "node:assert/strict";
import { emptyPlans, type Employment, type Forecast, type Obligation, type Plans, type Scenario } from "./model";
import { beforePayday, earlierProjection, logVersion, nextDue, pastForecast, promotion, scale } from "./intelligence";

const point = (date: string, balance: string) => ({ date, balance, change: "0.00" });
const event = (date: string, kind: "paycheck" | "obligation", amount: string) =>
  ({ date, kind, basis: kind === "paycheck" ? "estimated" : "planned", description: kind, amount, sourceId: "00000000-0000-4000-8000-000000000000" }) as const;
const forecast = (overrides: Partial<Forecast> = {}): Forecast => ({
  walletVersion: 9, calculationVersion: "cash-forecast-v1", currency: "CAD", anchorDate: "2026-12-04",
  openingBalance: "100.00", endingBalance: "640.00", lowestBalance: "-20.00",
  points: [point("2026-12-05", "100.00"), point("2026-12-06", "40.00"), point("2026-12-07", "680.00"), point("2026-12-08", "640.00")],
  events: [event("2026-12-06", "obligation", "-60.00"), event("2026-12-07", "paycheck", "700.00"), event("2026-12-07", "obligation", "-60.00"), event("2026-12-08", "obligation", "-40.00")],
  assumptions: [], ...overrides,
});

test("spend before payday counts a payday bill before the pay arrives", () => {
  const window = beforePayday(forecast());
  assert.equal(window.payday?.date, "2026-12-07");
  // 680.00 on payday less 700.00 of pay leaves -20.00, below the 40.00 the day before.
  assert.equal(window.lowest, -2000n);
  assert.equal(window.lowestDate, "2026-12-07");
  assert.deepEqual(window.events.map(({ date }) => date), ["2026-12-06", "2026-12-07"]);
});

test("spend before payday uses the whole horizon without a paycheque", () => {
  const window = beforePayday(forecast({ events: [event("2026-12-06", "obligation", "-60.00")] }));
  assert.equal(window.payday, undefined);
  assert.equal(window.through, "2026-12-08");
  assert.equal(window.lowest, 4000n);
});

test("next due follows the bill's own schedule and month-end rule", () => {
  assert.equal(nextDue({ cadence: "monthly", firstDue: "2026-01-31" }, "2026-02-10"), "2026-02-28");
  assert.equal(nextDue({ cadence: "monthly", firstDue: "2026-01-31" }, "2026-03-01"), "2026-03-31");
  assert.equal(nextDue({ cadence: "biweekly", firstDue: "2026-12-01" }, "2026-12-16"), "2026-12-29");
  assert.equal(nextDue({ cadence: "weekly", firstDue: "2026-12-01" }, "2026-11-01"), "2026-12-01");
});

test("promotion maps each change to planned records and never to ledger entries", () => {
  const job: Employment = { id: "a0000000-0000-4000-8000-000000000001", name: "Riverside", accountId: "acct", payType: "hourly",
    rates: [{ from: "2026-01-01", amount: "21.50" }], frequency: "biweekly", periodEnd: "2026-11-28", payDelayDays: 6, payDateRule: "exact", province: "AB", timezone: "America/Edmonton" };
  const offer: Employment = { ...job, id: "a0000000-0000-4000-8000-000000000002", name: "Harbour", rates: [{ from: "2027-01-04", amount: "24.00" }] };
  const plans = { ...emptyPlans, employments: [job], obligations: [{ id: "bill", name: "Phone", accountId: "acct", amount: "47.00", cadence: "monthly" as const, firstDue: "2026-11-18" }] };
  const scenario: Scenario = { id: "s", name: "Plan", baseVersion: 3, refresh: "live", archived: false, changes: [
    { kind: "recurring", description: "Gym", amount: "45.00", direction: "expense", cadence: "monthly", date: "2027-01-03" },
    { kind: "recurring", description: "Tutoring", amount: "80.00", direction: "income", cadence: "weekly", date: "2027-01-03" },
    { kind: "purchase", description: "Laptop", amount: "1299.00", date: "2027-01-15" },
    { kind: "job", employment: offer, date: "2027-01-04", replaces: job.id },
    { kind: "raise", employmentId: offer.id, amount: "25.50", date: "2027-04-01" },
    { kind: "bill_change", obligationId: "bill", amount: "55.00", date: "2027-02-01" },
    { kind: "loan", amount: "18000.00", date: "2027-01-10", downPayment: "2000.00", annualRate: "6.49", termMonths: 60 },
  ] };
  let next = 0;
  const result = promotion(scenario, plans, "acct", "CAD", () => `id-${++next}`);
  assert.ok(result.drafts.every((draft) => ["obligation", "employment", "retire", "shift"].includes(draft.kind)));
  const bills = result.drafts.flatMap((draft) => draft.obligation ? [draft.obligation] : []);
  assert.deepEqual(bills.find((bill) => bill.name === "Gym"), { id: "id-1", name: "Gym", accountId: "acct", amount: "45.00", cadence: "monthly", firstDue: "2027-01-03" });
  assert.deepEqual(bills.find((bill) => bill.name === "Laptop"), { id: "id-2", name: "Laptop", accountId: "acct", amount: "1299.00", cadence: "monthly", firstDue: "2027-01-15", endsOn: "2027-01-15" });
  // The bill change ends the old schedule and continues it at the new amount on its own due day.
  assert.deepEqual(bills.filter((bill) => bill.name === "Phone").map(({ amount, firstDue, endsOn }) => [amount, firstDue, endsOn]),
    [["47.00", "2026-11-18", "2027-01-31"], ["55.00", "2027-02-18", undefined]]);
  const jobs = result.drafts.flatMap((draft) => draft.employment ? [draft.employment] : []);
  assert.deepEqual(jobs.find((item) => item.id === offer.id)?.rates, [{ from: "2027-01-04", amount: "24.00" }, { from: "2027-04-01", amount: "25.50" }]);
  assert.equal(jobs.find((item) => item.id === job.id)?.endDate, "2027-01-03");
  assert.equal(result.skipped.length, 2);

  // Promoting again after the records synced creates nothing; every line is reported as already planned.
  const byId = <T extends { id: string }>(base: T[], next: T[]) => [...base.filter((item) => !next.some((n) => n.id === item.id)), ...next];
  const promoted: Plans = { ...plans, employments: byId(plans.employments, jobs), obligations: byId<Obligation>(plans.obligations, bills),
    shifts: [...plans.shifts, ...result.drafts.flatMap((draft) => draft.shifts ?? [])] };
  const again = promotion(scenario, promoted, "acct", "CAD", () => `id-${++next}`);
  assert.deepEqual(again.drafts, []);
  assert.deepEqual(again.created, []);
  assert.equal(again.existing.length, result.created.length);
});

test("scale maps exact amounts to pixels with zero in the domain", () => {
  const { y, min, max, ticks } = scale([50_000n, 150_000n], 10, 110);
  assert.equal(min, 0n);
  assert.equal(max, 150_000n);
  assert.equal(y(150_000n), 10);
  assert.equal(y(0n), 110);
  assert.equal(y(75_000n), 60);
  assert.deepEqual(ticks, [0n, 50_000n, 100_000n, 150_000n]);
  assert.equal(scale([-5_000n, 5_000n], 0, 100).y(0n), 50);
});

test("an earlier version's projection is rebuilt from the comparison", () => {
  const current = forecast({ comparison: {
    fromVersion: 4, endingBalance: "0.00", endingChange: "0.00", openingChange: "10.00", causes: [],
    changes: [{ date: "2026-12-07", kind: "paycheck", description: "Pay", before: "650.00", after: "700.00", change: "50.00" }],
  } });
  assert.deepEqual(earlierProjection(current).map(({ balance }) => balance), [9000n, 9000n, 3000n, 62_000n, 58_000n]);
});

test("the version log keeps one entry per day and finds a forecast at least a week old", () => {
  let log = logVersion([], "2026-11-01", 3);
  log = logVersion(log, "2026-11-01", 4);
  log = logVersion(log, "2026-11-20", 7);
  log = logVersion(log, "2026-12-01", 9);
  assert.deepEqual(log, [["2026-11-01", 3], ["2026-11-20", 7], ["2026-12-01", 9]]);
  assert.deepEqual(pastForecast(log, "2026-12-04"), ["2026-11-01", 3]);
  assert.equal(pastForecast(log, "2026-11-05"), undefined);
});
