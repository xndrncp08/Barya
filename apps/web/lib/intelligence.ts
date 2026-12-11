import type { Branch, Currency, Draft, Employment, Forecast, Obligation, Plans, Scenario, ScenarioChange, Shift } from "./model";
import { cents, dateLabel, money } from "./money";

const day = 86_400_000;
export function addDays(date: string, days: number) {
  return new Date(Date.parse(`${date}T12:00:00Z`) + days * day).toISOString().slice(0, 10);
}
export function daysBetween(from: string, to: string) {
  return Math.round((Date.parse(`${to}T12:00:00Z`) - Date.parse(`${from}T12:00:00Z`)) / day);
}

/**
 * The lowest projected balance from today until the next estimated paycheque. Bills due on payday are
 * counted before that day's pay arrives, so the estimate errs low. Without a paycheque in the horizon the
 * whole horizon is used.
 */
export function beforePayday(forecast: Forecast) {
  const payday = forecast.events.find((event) => event.kind === "paycheck" && event.date > forecast.anchorDate);
  const through = payday?.date ?? forecast.points.at(-1)?.date ?? forecast.anchorDate;
  const paydays = payday ? forecast.events.filter((event) => event.kind === "paycheck" && event.date === payday.date) : [];
  const pay = paydays.reduce((total, event) => total + cents(event.amount), 0n);
  let lowest = cents(forecast.openingBalance);
  let lowestDate = forecast.anchorDate;
  for (const point of forecast.points) {
    if (point.date > through) break;
    const balance = cents(point.balance) - (point.date === payday?.date ? pay : 0n);
    if (balance < lowest) { lowest = balance; lowestDate = point.date; }
  }
  const events = forecast.events.filter((event) => event.date <= through && !paydays.includes(event));
  return { payday, paydays, lowest, lowestDate, through, events };
}

/** The first occurrence of a bill's schedule on or after a date, matching the server's month-end rule. */
export function nextDue(bill: Pick<Obligation, "cadence" | "firstDue">, onOrAfter: string) {
  if (onOrAfter <= bill.firstDue) return bill.firstDue;
  if (bill.cadence !== "monthly") {
    const step = bill.cadence === "weekly" ? 7 : 14;
    return addDays(bill.firstDue, Math.ceil(daysBetween(bill.firstDue, onOrAfter) / step) * step);
  }
  const [year, month, date] = bill.firstDue.split("-").map(Number);
  for (let k = 0; ; k++) {
    const last = new Date(Date.UTC(year, month + k, 0)).getUTCDate();
    const due = new Date(Date.UTC(year, month - 1 + k, Math.min(date, last))).toISOString().slice(0, 10);
    if (due >= onOrAfter) return due;
  }
}

export const changeNames: Record<ScenarioChange["kind"], string> = {
  purchase: "One-time purchase", income: "One-time deposit", recurring: "Recurring cost or income", job: "New job",
  end_job: "Job ends", raise: "Pay rate change", extra_shifts: "Extra shifts", fewer_shifts: "Fewer shifts",
  weekly_shifts: "Weekly shift pattern", loan: "Financed purchase", bill_change: "Bill change",
};

export type Promotion = { drafts: Draft[]; created: string[]; skipped: string[]; existing: string[] };

/**
 * Turns a scenario into planned records: recurring costs and purchases become bills, a job becomes an
 * employment, a raise a new rate, a bill change a revised bill. Ledger entries are never produced.
 * Records already in the plan are listed as existing and not created again, so promoting twice, on any
 * device, adds nothing, and promoting after an interrupted promotion creates only what is missing.
 */
export function promotion(scenario: Scenario, plans: Plans, accountId: string, currency: Currency, id = () => crypto.randomUUID()): Promotion {
  const created: string[] = [];
  const skipped: string[] = [];
  const existing: string[] = [];
  const bills: Obligation[] = [];
  const shifts: Shift[] = [];
  const retired: string[] = [];
  const jobs = new Map(plans.employments.map((job) => [job.id, job]));
  const changed = new Set<string>();
  const amount = (value: string) => money(cents(value), currency);
  const updateJob = (job: Employment, line: string) => { jobs.set(job.id, job); changed.add(job.id); created.push(line); };
  const same = (a: string, b: string) => cents(a) === cents(b);
  const addBill = (bill: Obligation, line: string) => {
    const found = plans.obligations.some((item) => item.name === bill.name && item.accountId === bill.accountId && item.cadence === bill.cadence
      && same(item.amount, bill.amount) && item.firstDue === bill.firstDue && (item.endsOn ?? "") === (bill.endsOn ?? ""));
    if (found) existing.push(line); else { bills.push(bill); created.push(line); }
  };
  for (const change of scenario.changes) {
    const label = change.description?.trim() || changeNames[change.kind];
    const job = change.employmentId ? jobs.get(change.employmentId) : undefined;
    switch (change.kind) {
      case "recurring":
        if (change.direction === "income") { skipped.push(`${label}: recurring income stays hypothetical until it is deposited.`); break; }
        addBill({ id: id(), name: label, accountId, amount: change.amount!, cadence: change.cadence!, firstDue: change.date!, ...(change.until ? { endsOn: change.until } : {}) },
          `Bill “${label}”: ${amount(change.amount!)} ${change.cadence} from ${dateLabel(change.date!)}${change.until ? ` until ${dateLabel(change.until)}` : ""}`);
        break;
      case "purchase":
        addBill({ id: id(), name: label, accountId, amount: change.amount!, cadence: "monthly", firstDue: change.date!, endsOn: change.date! },
          `One-time bill “${label}”: ${amount(change.amount!)} on ${dateLabel(change.date!)}`);
        break;
      case "job": {
        const start = change.date ?? change.employment!.startDate;
        const line = `Employment “${change.employment!.name}”${start ? ` starting ${dateLabel(start)}` : ""}`;
        if (plans.employments.some((item) => item.id === change.employment!.id)) existing.push(line);
        else updateJob({ ...change.employment!, ...(start ? { startDate: start } : {}) }, line);
        const replaced = change.replaces ? jobs.get(change.replaces) : undefined;
        if (replaced && start) {
          const ends = `“${replaced.name}” ends ${dateLabel(addDays(start, -1))}`;
          if (replaced.endDate === addDays(start, -1)) existing.push(ends); else updateJob({ ...replaced, endDate: addDays(start, -1) }, ends);
        }
        break;
      }
      case "raise":
        if (!job) { skipped.push(`${label}: the employment is no longer in your plan.`); break; }
        if (job.rates?.some((rate) => rate.from === change.date && same(rate.amount, change.amount!))) {
          existing.push(`“${job.name}” pay rate ${amount(change.amount!)}${job.payType === "salary" ? " a year" : "/h"} from ${dateLabel(change.date!)}`);
          break;
        }
        updateJob({ ...job, rates: [...(job.rates ?? []).filter((rate) => rate.from !== change.date), { from: change.date!, amount: change.amount! }]
          .sort((a, b) => a.from.localeCompare(b.from)) }, `“${job.name}” pay rate ${amount(change.amount!)}${job.payType === "salary" ? " a year" : "/h"} from ${dateLabel(change.date!)}`);
        break;
      case "end_job": {
        if (!job) { skipped.push(`${label}: the employment is no longer in your plan.`); break; }
        const ends = `“${job.name}” ends ${dateLabel(addDays(change.date!, -1))}`;
        if (job.endDate === addDays(change.date!, -1)) existing.push(ends); else updateJob({ ...job, endDate: addDays(change.date!, -1) }, ends);
        break;
      }
      case "bill_change": {
        const bill = plans.obligations.find((item) => item.id === change.obligationId);
        if (!bill) { skipped.push(`${label}: the bill is no longer in your plan.`); break; }
        const from = change.date!;
        if (from <= bill.firstDue) {
          if (change.amount) addBill({ ...bill, amount: change.amount }, `Bill “${bill.name}” becomes ${amount(change.amount)}`);
          else { retired.push(bill.id); created.push(`Bill “${bill.name}” is removed`); }
          break;
        }
        // shortcut: a bill already ended at this change counts as promoted, so a continuation lost to an interrupted promotion is not recreated; record the continuation on the scenario if that ever matters.
        if (bill.endsOn === addDays(from, -1)) {
          existing.push(change.amount ? `Bill “${bill.name}” changes to ${amount(change.amount)}` : `Bill “${bill.name}” ends ${dateLabel(addDays(from, -1))}`);
          break;
        }
        bills.push({ ...bill, endsOn: addDays(from, -1) });
        if (!change.amount) { created.push(`Bill “${bill.name}” ends ${dateLabel(addDays(from, -1))}`); break; }
        const firstDue = nextDue(bill, from);
        if (!bill.endsOn || bill.endsOn >= firstDue) bills.push({ ...bill, id: id(), amount: change.amount, firstDue });
        created.push(`Bill “${bill.name}” changes to ${amount(change.amount)} from ${dateLabel(firstDue)}`);
        break;
      }
      case "extra_shifts":
        if (!job) { skipped.push(`${label}: the employment is no longer in your plan.`); break; }
      {
        const planned = (change.shifts ?? []).filter((shift) => !plans.shifts.some((item) => item.employmentId === job.id && item.date === shift.date
          && item.start === shift.start && item.end === shift.end && item.breakMinutes === shift.breakMinutes));
        const count = (n: number) => `${n} planned ${n === 1 ? "shift" : "shifts"} at “${job.name}”`;
        if ((change.shifts?.length ?? 0) > planned.length) existing.push(count((change.shifts?.length ?? 0) - planned.length));
        if (planned.length) {
          for (const shift of planned) shifts.push({ ...shift, id: id(), employmentId: job.id, source: "manual" });
          created.push(count(planned.length));
        }
        break;
      }
      default:
        skipped.push(`${label}: ${changeNames[change.kind].toLowerCase()} has no planned record; it stays in the scenario.`);
    }
  }
  const drafts: Draft[] = [
    ...[...changed].map((key): Draft => ({ kind: "employment", employment: jobs.get(key)! })),
    ...bills.map((obligation): Draft => ({ kind: "obligation", obligation })),
    ...retired.map((key): Draft => ({ kind: "retire", retire: { kind: "obligation", id: key } })),
    ...(shifts.length ? [{ kind: "shift", shifts } as Draft] : []),
  ];
  return { drafts, created, skipped, existing };
}

/** A minimal Alberta employment for a job offer; the period starts on the start date. */
export function jobOffer(input: { id: string; name: string; accountId: string; payType: "hourly" | "salary"; rate: string; weeklyHours?: string; start: string }): Employment {
  return {
    id: input.id, name: input.name, accountId: input.accountId, payType: input.payType, rates: [{ from: input.start, amount: input.rate }],
    ...(input.payType === "salary" ? { weeklyHours: input.weeklyHours || "40" } : {}),
    frequency: "biweekly", periodEnd: addDays(input.start, 13), payDelayDays: 5, payDateRule: "exact", startDate: input.start,
    province: "AB", timezone: "America/Edmonton",
  };
}

/** Maps exact minor-unit values to SVG pixels. Zero is always in the domain so shortfalls read honestly. */
export function scale(values: bigint[], top: number, bottom: number) {
  let min = 0n;
  let max = 0n;
  for (const value of values) { if (value < min) min = value; if (value > max) max = value; }
  if (max === min) max = min + 10_000n;
  const span = max - min;
  const y = (value: bigint) => top + Number((max - value) * 1_000_000n / span) / 1_000_000 * (bottom - top);
  // Gridlines at a round step: 1, 2 or 5 times a power of ten, in minor units.
  let step = 100n;
  for (let magnitude = 100n; span / step > 4n; magnitude *= 10n) {
    step = [magnitude, magnitude * 2n, magnitude * 5n, magnitude * 10n].find((candidate) => span / candidate <= 4n) ?? magnitude * 10n;
  }
  const ticks: bigint[] = [];
  for (let tick = (min / step) * step; tick <= max; tick += step) if (tick >= min) ticks.push(tick);
  return { min, max, y, ticks };
}

/**
 * Rebuilds what an earlier wallet version projected, from a forecast with a comparison: each point moves
 * back by the opening change and every changed event dated on or before it.
 */
export function earlierProjection(forecast: Forecast) {
  const comparison = forecast.comparison;
  const changes = new Map<string, bigint>();
  for (const change of comparison?.changes ?? []) changes.set(change.date, (changes.get(change.date) ?? 0n) + cents(change.change));
  let shift = comparison ? cents(comparison.openingChange) : 0n;
  const result = [{ date: forecast.anchorDate, balance: cents(forecast.openingBalance) - shift }];
  for (const point of forecast.points) {
    shift += changes.get(point.date) ?? 0n;
    result.push({ date: point.date, balance: cents(point.balance) - shift });
  }
  return result;
}

/** The forecast versions this device has seen, one per day, so a past projection can be checked. */
export type VersionLog = [string, number][];
export function logVersion(log: VersionLog, date: string, version: number): VersionLog {
  const last = log.at(-1);
  if (last && (last[0] === date || last[1] === version)) return log;
  return [...log, [date, version] as [string, number]].slice(-400);
}
/** The oldest recorded forecast at least a week old and within the 120-day forecast limit. */
export function pastForecast(log: VersionLog, today: string) {
  return log.find(([date]) => date <= addDays(today, -7) && date >= addDays(today, -120));
}

export function balanceOn(points: Branch["points"], opening: bigint, date: string) {
  let value = opening;
  for (const point of points) {
    if (point.date > date) break;
    value = cents(point.balance);
  }
  return value;
}

/** An exact minor-unit amount in the API's decimal form. */
export function wire(minor: bigint) {
  const absolute = minor < 0n ? -minor : minor;
  return `${minor < 0n ? "-" : ""}${absolute / 100n}.${String(absolute % 100n).padStart(2, "0")}`;
}

type Impact = { immediate: string; beforePayday: string; paydayDate?: string; day30: string; day90: string; day365: string; workMinutes: number;
  shortfallBefore?: string; shortfallAfter?: string; shortfallDays: number; runwayDaysBefore: number; runwayDaysAfter: number };

/**
 * Differences between two branches of one Multiverse evaluation, measured the way Decision Lab reports
 * them. Used when a decision needs more than one change, such as a job offer with its shift pattern.
 */
export function impactOf(baseline: Branch, option: Branch, anchor: string, payday?: string): Impact {
  const diff = (date: string) => wire(balanceOn(option.points, 0n, date) - balanceOn(baseline.points, 0n, date));
  const first = option.points.find((point, i) => point.balance !== baseline.points[i]?.balance)?.date ?? addDays(anchor, 1);
  return {
    immediate: diff(first), beforePayday: payday ? diff(addDays(payday, -1)) : "0.00", ...(payday ? { paydayDate: payday } : {}),
    day30: diff(addDays(anchor, 30)), day90: diff(addDays(anchor, 90)), day365: diff(addDays(anchor, 365)), workMinutes: 0,
    ...(baseline.metrics.firstShortfall ? { shortfallBefore: baseline.metrics.firstShortfall } : {}),
    ...(option.metrics.firstShortfall ? { shortfallAfter: option.metrics.firstShortfall } : {}),
    shortfallDays: option.metrics.shortfallDays - baseline.metrics.shortfallDays,
    runwayDaysBefore: baseline.metrics.runwayDays, runwayDaysAfter: option.metrics.runwayDays,
  };
}
