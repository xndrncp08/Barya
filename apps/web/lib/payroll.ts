import type { Employment, ParsedStatement, PayStatement } from "./model";
import { cents } from "./money";

type Deduction = NonNullable<Employment["deductions"]>[number];
type Ytd = NonNullable<Employment["ytd"]>;

// Editable employment terms. Every field is a string as typed; employmentOf validates and converts.
export type TermsDraft = {
  name: string;
  accountId: string;
  payType: "hourly" | "salary";
  rates: { from: string; amount: string }[];
  weeklyHours: string;
  frequency: Employment["frequency"];
  periodEnd: string;
  payDelayDays: string;
  payDateRule: NonNullable<Employment["payDateRule"]>;
  vacation: NonNullable<Employment["vacation"]>["treatment"];
  vacationPercent: string;
  holidayEligible: boolean;
  normalDays: number[];
  claims: "basic" | "custom";
  federalClaim: string;
  provincialClaim: string;
  deductions: Deduction[];
  ytd?: Ytd;
};

// A first rate with no stated start applies from the beginning of the supported range.
export const openingRateDate = "2000-01-01";
const amount = /^\d{1,12}(\.\d{1,2})?$/;
const day = /^\d{4}-\d{2}-\d{2}$/;
const within = (value: string, low: bigint, high: bigint) => amount.test(value) && cents(value) >= low && cents(value) <= high;

export function draftOf(job: Employment | undefined, accountId: string): TermsDraft {
  return {
    name: job?.name ?? "",
    accountId: job?.accountId ?? accountId,
    payType: job?.payType ?? "hourly",
    rates: job?.rates?.length ? job.rates.map((rate) => ({ ...rate })) : [{ from: openingRateDate, amount: job?.hourlyRate ?? "" }],
    weeklyHours: job?.weeklyHours ?? "",
    frequency: job?.frequency ?? "biweekly",
    periodEnd: job?.periodEnd ?? "",
    payDelayDays: job ? String(job.payDelayDays) : "",
    payDateRule: job?.payDateRule ?? "exact",
    vacation: job?.vacation?.treatment ?? "none",
    vacationPercent: job?.vacation && job.vacation.treatment !== "none" ? job.vacation.percent : "",
    holidayEligible: job?.holiday?.eligible ?? false,
    normalDays: job?.holiday?.normalDays ?? [],
    claims: job?.federalClaim !== undefined || job?.provincialClaim !== undefined ? "custom" : "basic",
    federalClaim: job?.federalClaim ?? "",
    provincialClaim: job?.provincialClaim ?? "",
    deductions: (job?.deductions ?? []).map((item) => ({ ...item })),
    ytd: job?.ytd && { ...job.ytd },
  };
}

// Mirrors the API's validation so mistakes surface in the form instead of a rejected queued change.
export function employmentOf(draft: TermsDraft, id: string, current?: Employment): Employment | string {
  const name = draft.name.trim();
  if (!name || name.length > 80) return "Enter the employer’s name.";
  const salary = draft.payType === "salary";
  const limit = salary ? 100_000_000_00n : 10_000_00n;
  for (const [index, rate] of draft.rates.entries()) {
    if (!within(rate.amount, 1n, limit)) return salary ? "Enter the annual salary, for example 52000.00." : "Enter the hourly rate, for example 21.50.";
    if (!day.test(rate.from) || rate.from < openingRateDate || (index > 0 && rate.from <= draft.rates[index - 1].from)) {
      return "Each new rate needs an effective date after the previous one.";
    }
  }
  if ((salary || draft.weeklyHours) && !within(draft.weeklyHours, 1n, 168_00n)) return "Enter standard weekly hours between 0.01 and 168.";
  if (!day.test(draft.periodEnd)) return "Enter the end date of a recent pay period.";
  const delay = Number(draft.payDelayDays);
  if (!/^\d{1,2}$/.test(draft.payDelayDays) || delay > 31) return "Enter the days from period end to payday, from 0 to 31.";
  if (draft.vacation !== "none" && !within(draft.vacationPercent, 1n, 20_00n)) return "Enter vacation pay between 0.01 and 20 percent.";
  if (draft.claims === "custom" && (!within(draft.federalClaim, 0n, 100_000_00n) || !within(draft.provincialClaim, 0n, 100_000_00n))) {
    return "Enter both TD1 claim amounts from 0 to 100000.00.";
  }
  for (const item of draft.deductions) {
    if (!item.name.trim() || item.name.trim().length > 60) return "Name each deduction.";
    if (!within(item.amount, 1n, item.kind === "percent" ? 100_00n : 100_000_00n)) {
      return item.kind === "percent" ? `Enter ${item.name.trim()} as a percentage up to 100.` : `Enter a positive amount for ${item.name.trim()}.`;
    }
  }
  if (draft.ytd) {
    if (!day.test(draft.ytd.asOf)) return "Enter the date of the year-to-date figures.";
    if (![draft.ytd.pensionable, draft.ytd.cpp, draft.ytd.cpp2, draft.ytd.ei].every((value) => amount.test(value))) {
      return "Enter every year-to-date figure, using 0.00 where the statement shows none.";
    }
  }
  return {
    id, name, accountId: draft.accountId, payType: draft.payType, rates: draft.rates,
    ...(salary || draft.weeklyHours ? { weeklyHours: draft.weeklyHours } : {}),
    frequency: draft.frequency, periodEnd: draft.periodEnd, payDelayDays: delay, payDateRule: draft.payDateRule,
    vacation: draft.vacation === "none" ? { treatment: "none", percent: "0" } : { treatment: draft.vacation, percent: draft.vacationPercent },
    holiday: { eligible: draft.holidayEligible, normalDays: draft.holidayEligible ? [...draft.normalDays].sort((a, b) => a - b) : [] },
    ...(draft.claims === "custom" ? { federalClaim: draft.federalClaim, provincialClaim: draft.provincialClaim } : {}),
    deductions: draft.deductions.map((item) => ({ ...item, name: item.name.trim() })),
    ...(draft.ytd ? { ytd: draft.ytd } : {}),
    province: "AB", timezone: current?.timezone ?? "America/Edmonton",
  };
}

export type FieldName = ParsedStatement["fields"][number]["name"];
export const statementFields: [FieldName, string][] = [
  ["employer", "Employer on statement"], ["payDate", "Pay date"], ["periodStart", "Period start"], ["periodEnd", "Period end"], ["hours", "Hours"],
  ["overtimeHours", "Overtime hours"], ["vacationPay", "Vacation pay"], ["holidayPay", "Holiday pay"], ["gross", "Gross pay"], ["cpp", "CPP"], ["cpp2", "CPP2"], ["ei", "EI"], ["federalTax", "Federal tax"],
  ["provincialTax", "Alberta tax"], ["incomeTax", "Income tax (combined)"], ["otherDeductions", "Other deductions"], ["net", "Net pay"],
];
const dates = new Set<FieldName>(["payDate", "periodStart", "periodEnd"]);
export type YtdFields = { pensionable: string; cpp: string; cpp2: string; ei: string };

// Builds the statement the user reviewed. Blank optional fields were not on the statement and stay absent.
export function statementOf(input: {
  id: string; employmentId: string; source: "pdf" | "manual"; documentHash?: string;
  values: Partial<Record<FieldName, string>>; ytd?: YtdFields;
}): PayStatement | string {
  const values = Object.fromEntries(Object.entries(input.values).map(([key, value]) => [key, value?.trim() ?? ""]).filter(([, value]) => value)) as Partial<Record<FieldName, string>>;
  for (const [field, label] of statementFields) {
    const value = values[field];
    if (!value) {
      if (field === "payDate" || field === "periodEnd" || field === "gross" || field === "net") return `Enter the ${label.toLowerCase()} from the statement.`;
      continue;
    }
    if (field === "employer") {
      if (Array.from(value).length > 120 || /\p{Cc}/u.test(value)) return "Enter an employer name of up to 120 characters.";
      continue;
    }
    if (dates.has(field) ? !day.test(value) : !amount.test(value)) return `${label} must be ${dates.has(field) ? "a date" : "an amount with up to two decimals, without commas"}.`;
  }
  if (cents(values.net!) > cents(values.gross!)) return "Net pay cannot exceed gross pay.";
  if (values.incomeTax && (values.federalTax || values.provincialTax)) return "Keep either combined tax or the separate tax lines.";
  const deductions = (["cpp", "cpp2", "ei", "federalTax", "provincialTax", "incomeTax", "otherDeductions"] as const)
    .reduce((sum, key) => sum + cents(values[key] ?? "0"), 0n);
  if (cents(values.gross!) - deductions !== cents(values.net!)) return "Gross minus deductions must equal net pay. Check each amount, including other deductions.";
  if (input.ytd && !Object.values(input.ytd).every((value) => amount.test(value.trim()))) {
    return "Enter each year-to-date figure you keep, using 0.00 where the statement shows none.";
  }
  return {
    id: input.id, employmentId: input.employmentId, source: input.source,
    ...(input.documentHash ? { documentHash: input.documentHash } : {}),
    ...values,
    payDate: values.payDate!, periodEnd: values.periodEnd!, gross: values.gross!, net: values.net!,
    ...(input.ytd ? { ytd: { asOf: values.payDate!, pensionable: input.ytd.pensionable.trim(), cpp: input.ytd.cpp.trim(), cpp2: input.ytd.cpp2.trim(), ei: input.ytd.ei.trim() } } : {}),
  };
}

export async function sha256Hex(text: string) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

/** A payroll rule set as people read it: "ca-ab-2026-01" is "Alberta 2026 tables". */
export function ruleLabel(rules: string) {
  const match = /^ca-ab-(\d{4})-\d{2}(-projected)?$/.exec(rules);
  if (!match) return rules === "unsupported" ? "No published tables" : rules;
  return `Alberta ${match[1]} tables${match[2] ? " (projected)" : ""}`;
}
