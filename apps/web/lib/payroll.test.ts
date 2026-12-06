import { test } from "node:test";
import assert from "node:assert/strict";
import { draftOf, employmentOf, ruleLabel, sha256Hex, statementOf } from "./payroll";

const account = "024d3af1-5379-49aa-9d89-ec8dc2869f08";
const id = "77b41ecb-21b7-4978-80d4-6dfad79e001e";

test("a basic hourly job sends defaults as absent terms, never invented claims", () => {
  const draft = { ...draftOf(undefined, account), name: " Riverside ", periodEnd: "2026-11-21", payDelayDays: "6" };
  draft.rates[0].amount = "21.50";
  const job = employmentOf(draft, id);
  assert.ok(typeof job === "object");
  assert.equal(job.name, "Riverside");
  assert.deepEqual(job.rates, [{ from: "2000-01-01", amount: "21.50" }]);
  assert.deepEqual(job.vacation, { treatment: "none", percent: "0" });
  assert.equal(job.federalClaim, undefined);
  assert.equal(job.weeklyHours, undefined);
  assert.equal(job.ytd, undefined);
});

test("advanced terms validate like the API", () => {
  const base = { ...draftOf(undefined, account), name: "Studio", periodEnd: "2026-11-21", payDelayDays: "5", payType: "salary" as const };
  base.rates[0].amount = "52000";
  assert.match(String(employmentOf(base, id)), /weekly hours/);
  const salary = { ...base, weeklyHours: "37.5", rates: [{ from: "2000-01-01", amount: "52000" }, { from: "2000-01-01", amount: "54000" }] };
  assert.match(String(employmentOf(salary, id)), /effective date after/);
  salary.rates[1].from = "2026-07-01";
  const second = { ...salary, claims: "custom" as const, federalClaim: "0", provincialClaim: "0", normalDays: [5, 1], holidayEligible: true };
  const job = employmentOf(second, id);
  assert.ok(typeof job === "object");
  assert.equal(job.federalClaim, "0");
  assert.deepEqual(job.holiday, { eligible: true, normalDays: [1, 5] });
  assert.match(String(employmentOf({ ...second, deductions: [{ name: "Pension", kind: "percent", amount: "101", timing: "pretax" }] }, id)), /percentage/);
  assert.match(String(employmentOf({ ...second, vacation: "accrued", vacationPercent: "25" }, id)), /20 percent/);
});

test("a reviewed statement keeps only the figures that were on it", () => {
  const values = { payDate: "2026-11-27", periodEnd: "2026-11-21", gross: "1376.00", net: "1137.92", cpp: "75.43", otherDeductions: "162.65", cpp2: " " };
  const statement = statementOf({ id, employmentId: account, source: "manual", values });
  assert.ok(typeof statement === "object");
  assert.match(String(statementOf({ id, employmentId: account, source: "manual", values: { ...values, otherDeductions: "162.64" } })), /Gross minus deductions/);
  assert.equal(statement.cpp2, undefined);
  assert.equal(statement.ytd, undefined);
  assert.match(String(statementOf({ id, employmentId: account, source: "pdf", values: { ...values, net: "2000.00" } })), /cannot exceed/);
  assert.match(String(statementOf({ id, employmentId: account, source: "pdf", values: { ...values, gross: "1,376.00" } })), /without commas/);
  const ytd = { pensionable: "25410.00", cpp: "1401.11", cpp2: "", ei: "414.33" };
  assert.match(String(statementOf({ id, employmentId: account, source: "pdf", values, ytd })), /year-to-date/);
  const kept = statementOf({ id, employmentId: account, source: "pdf", values, ytd: { ...ytd, cpp2: "0.00" } });
  assert.ok(typeof kept === "object");
  assert.deepEqual(kept.ytd, { asOf: "2026-11-27", pensionable: "25410.00", cpp: "1401.11", cpp2: "0.00", ei: "414.33" });
});

test("document hashes are lowercase SHA-256 hex", async () => {
  assert.equal(await sha256Hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
});

test("rule sets have human labels", () => {
  assert.equal(ruleLabel("ca-ab-2026-01"), "Alberta 2026 tables");
  assert.equal(ruleLabel("ca-ab-2028-01-projected"), "Alberta 2028 tables (projected)");
  assert.equal(ruleLabel("unsupported"), "No published tables");
});
