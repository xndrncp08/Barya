import { test } from "node:test";
import assert from "node:assert/strict";
import { emptyPlans, type Wallet } from "./model";
import { cents, dayLabel, history, money, monthActivity, proseDates } from "./money";

test("formats exact amounts and rejects sub-cent input", () => {
  assert.equal(cents("-0.01"), -1n);
  assert.equal(money(-1n, "CAD"), "-$0.01");
  assert.equal(money(900719925474099399n, "CAD"), "$9,007,199,254,740,993.99");
  assert.throws(() => cents("0.001"), RangeError);
});

test("historical cash excludes credit, includes transfers and reversals on their own dates", () => {
  const wallet: Wallet = {
    version: 3,
    plans: emptyPlans,
    accounts: [
      { id: "cash", name: "Cash", kind: "cash", currency: "CAD", balance: "90.00" },
      { id: "credit", name: "Card", kind: "credit", currency: "CAD", balance: "10.00" },
    ],
    entries: [
      { id: "1", accountId: "cash", kind: "income", amount: "100.00", description: "Pay", currency: "CAD", date: "2026-03-07" },
      { id: "2", accountId: "cash", kind: "expense", amount: "10.00", description: "Lunch", currency: "CAD", date: "2026-03-08" },
      { id: "3", accountId: "cash", counterpartyId: "credit", kind: "transfer", amount: "10.00", description: "Card", currency: "CAD", date: "2026-03-09" },
      { id: "4", accountId: "cash", kind: "reversal", amount: "10.00", description: "Correction", currency: "CAD", date: "2026-03-10", reversalOf: "2" },
    ],
  };
  assert.deepEqual(history(wallet, "CAD", 4, "2026-03-10").map(({ balance }) => balance), [10000n, 9000n, 8000n, 9000n]);
  assert.deepEqual(monthActivity(wallet, "CAD", "2026-03-10"), { inflow: 10000n, outflow: 0n });
});

test("server prose reads its dates as people write them", () => {
  assert.equal(dayLabel("2026-11-20", "2026-12-05"), "Fri Nov 20");
  assert.equal(dayLabel("2027-01-04", "2026-12-05"), "Mon Jan 4 2027");
  assert.equal(proseDates("paycheque due 2026-11-20 and 2027-01-04.", "2026-12-05"), "paycheque due Fri Nov 20 and Mon Jan 4 2027.");
  assert.equal(proseDates("version 2026-13-45 stays", "2026-12-05"), "version 2026-13-45 stays");
});
