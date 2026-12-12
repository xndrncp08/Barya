"use client";
import { GravityLink } from "./gravity";
import { GoalOutcomes } from "./goals";

import { useEffect, useState } from "react";
import { keepPreviousData, useQuery } from "@tanstack/react-query";
import { Save } from "lucide-react";
import { api, type Branch, type Currency, type DecisionResult, type Draft, type MultiverseResult, type Scenario, type ScenarioChange, type Wallet } from "@/lib/model";
import { cents, dateLabel, dayKey, money } from "@/lib/money";
import { addDays, impactOf, jobOffer } from "@/lib/intelligence";
import { Figure, InstrumentLabel, Provenance, UnitTag } from "../ui/figure";
import { ChartFrame } from "../ui/chart";
import { EmptyState, Skeleton } from "../ui/controls";

type Submit = (draft: Draft) => Promise<void>;
type Template = "purchase" | "job" | "move" | "vehicle" | "fewer" | "extra";
const templates: { key: Template; title: string }[] = [
  { key: "purchase", title: "Can I afford this purchase?" },
  { key: "job", title: "Accept a job offer" },
  { key: "move", title: "Move out" },
  { key: "vehicle", title: "Finance or pay cash for a vehicle" },
  { key: "fewer", title: "Work fewer hours" },
  { key: "extra", title: "Take an extra shift" },
];
const blurbs: Record<Template, string> = {
  purchase: "A one-time cost on a date", job: "Pay, shifts and a start date", move: "Rent, deposit and running costs",
  vehicle: "Financing against paying cash", fewer: "Drop weekdays from a job", extra: "One more shift and its pay",
};
const weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const amount = /^\d{1,11}(\.\d{1,2})?$/;
type Option = DecisionResult["options"][number];
type Outcome = { walletVersion: number; baseline: Branch; options: Option[]; notes: string[] };
type Request = { path: "decisions/evaluate"; body: object } | { path: "multiverse/evaluate"; body: { currency: Currency; anchorDate: string; days: number; draft: Scenario }; name: string; changes: ScenarioChange[] };

/** Builds the evaluation for a template, or explains what is missing. */
function request(template: Template, f: Record<string, string>, days: number[], currency: Currency, today: string, jobId: string): Request | string {
  const base = { currency, anchorDate: today };
  const need = (...names: string[]) => names.find((name) => !amount.test(f[name] ?? ""));
  switch (template) {
    case "purchase":
      if (need("price")) return "Enter the price.";
      return { path: "decisions/evaluate", body: { ...base, decision: { kind: "purchase", description: f.what || "Purchase", date: f.date, amount: f.price } } };
    case "vehicle":
      if (need("price", "rate")) return "Enter the price and the annual rate.";
      return { path: "decisions/evaluate", body: { ...base, decision: { kind: "loan", description: f.what || "Vehicle", date: f.date, amount: f.price,
        ...(f.down ? { downPayment: f.down } : {}), annualRate: f.rate, termMonths: Number(f.term) }, ...(f.costs ? { monthlyCosts: f.costs } : {}) } };
    case "move":
      if (need("rent")) return "Enter the monthly rent.";
      return { path: "decisions/evaluate", body: { ...base, decision: { kind: "recurring", description: f.what || "Rent", date: f.date, amount: f.rent, direction: "expense", cadence: "monthly" },
        ...(f.deposit ? { deposit: f.deposit } : {}), ...(f.costs ? { monthlyCosts: f.costs } : {}) } };
    case "fewer":
      if (!f.job || !days.length) return "Choose the job and the days you would stop working.";
      return { path: "decisions/evaluate", body: { ...base, decision: { kind: "fewer_shifts", description: "Fewer shifts", employmentId: f.job, weekdays: days, date: f.date } } };
    case "extra":
      if (!f.job) return "Choose the job.";
      return { path: "decisions/evaluate", body: { ...base, decision: { kind: "extra_shifts", description: "Extra shift", employmentId: f.job,
        shifts: [{ id: "", employmentId: f.job, date: f.date, start: f.start, end: f.end, breakMinutes: Number(f.breakMinutes) || 0, source: "manual" }] } } };
    case "job": {
      if (!f.employer.trim() || need("pay") || !f.account) return "Enter the employer, the pay and the account it is paid into.";
      const salary = f.payType === "salary";
      if (!salary && !days.length) return "Choose the days you would work.";
      const employment = jobOffer({ id: jobId, name: f.employer.trim(), accountId: f.account, payType: salary ? "salary" : "hourly", rate: f.pay, weeklyHours: f.hours, start: f.date });
      // An hourly offer pays only for worked shifts, so the offer includes its weekly pattern.
      const changes: ScenarioChange[] = [{ kind: "job", description: `Job at ${employment.name}`, date: f.date, employment, ...(f.replaces ? { replaces: f.replaces } : {}) },
        ...(salary ? [] : [{ kind: "weekly_shifts", description: `${employment.name} shifts`, employmentId: jobId, weekdays: days, date: f.date, start: f.start, end: f.end, breakMinutes: Number(f.breakMinutes) || 0 } as ScenarioChange])];
      return { path: "multiverse/evaluate", name: `Accept ${employment.name}`, changes,
        body: { ...base, days: 365, draft: { id: jobId, name: `Accept ${employment.name}`, baseVersion: 0, refresh: "live", archived: false, changes } } };
    }
  }
}

export function DecisionLab({ owner, wallet, currency, offline, payday, submit }: {
  owner: string; wallet: Wallet; currency: Currency; offline: boolean; payday?: string; submit: Submit;
}) {
  const today = dayKey();
  const jobs = wallet.plans.employments;
  const paying = wallet.accounts.filter((account) => account.currency === "CAD" && account.kind !== "credit");
  const [template, setTemplate] = useState<Template>("purchase");
  const [jobId] = useState(() => crypto.randomUUID());
  const [fields, setFields] = useState<Record<string, string>>({
    what: "", price: "", date: addDays(today, 7), down: "", rate: "6.49", term: "60", costs: "", rent: "", deposit: "",
    job: jobs[0]?.id ?? "", start: "09:00", end: "17:00", breakMinutes: "30", employer: "", payType: "hourly", pay: "", hours: "40",
    account: paying[0]?.id ?? "", replaces: "",
  });
  const [days, setDays] = useState<number[]>([1, 3, 5]);
  const [saved, setSaved] = useState<string[]>([]);
  const alternatives = currency === "CAD" ? wallet.plans.scenarios.filter((item) => item.goal && !item.archived) : [];
  const [strategy, setStrategy] = useState("");
  const goal = alternatives.find((item) => item.id === strategy)?.goal;
  const inputPlan = request(template, fields, days, currency, today, jobId);
  const built = !goal || typeof inputPlan !== "object" ? inputPlan
    : inputPlan.path === "decisions/evaluate" ? { ...inputPlan, body: { ...inputPlan.body, goal } }
    : { ...inputPlan, body: { ...inputPlan.body, draft: { ...inputPlan.body.draft, goal } } };
  // Recalculate a moment after typing stops; the previous result stays visible meanwhile.
  const [settled, setSettled] = useState(built);
  const key = JSON.stringify(built);
  useEffect(() => {
    const timer = window.setTimeout(() => setSettled(JSON.parse(key)), 450);
    return () => window.clearTimeout(timer);
  }, [key]);
  const ready = typeof settled === "object" ? settled : undefined;
  const result = useQuery({
    queryKey: ["decision", owner, wallet.version, ready],
    enabled: !!ready && !offline,
    placeholderData: keepPreviousData,
    // Changing parameters drops this query; TanStack aborts the stale request through its signal.
    queryFn: async ({ signal }): Promise<Outcome> => {
      if (ready!.path === "decisions/evaluate") return api<DecisionResult>(ready!.path, { owner, signal, body: ready!.body });
      const evaluated = await api<MultiverseResult>(ready!.path, { owner, signal, body: ready!.body });
      const branch = evaluated.branches[0];
      return { walletVersion: evaluated.walletVersion, baseline: evaluated.baseline, notes: ["Results compare the same 365-day projection with and without the offer. Nothing is saved until you keep it as a scenario."],
        options: [{ name: ready!.name, changes: ready!.changes, branch, impact: impactOf(evaluated.baseline, branch, today, payday) }] };
    },
  });
  // The current plan, drawn before any decision is entered.
  const base = useQuery({
    queryKey: ["decision-base", owner, currency, today, wallet.version],
    enabled: !offline,
    queryFn: ({ signal }) => api<MultiverseResult>("multiverse/evaluate", { owner, signal, body: { currency, anchorDate: today, days: 365 } }),
  });
  const set = (name: string) => (event: { target: { value: string } }) => setFields({ ...fields, [name]: event.target.value });
  const input = (name: string, label: string, props: React.InputHTMLAttributes<HTMLInputElement> = {}) =>
    <label>{label}<input value={fields[name]} onChange={set(name)} {...props} /></label>;
  const money$ = { inputMode: "decimal" as const, placeholder: "0.00" };
  const jobPicker = <label>Job<select value={fields.job} onChange={set("job")}>{jobs.map((job) => <option key={job.id} value={job.id}>{job.name}</option>)}</select></label>;
  const dayPicker = (legend: string) => <fieldset className="decision-days"><legend>{legend}</legend><div className="day-picker">{weekdays.map((name, day) =>
    <button key={name} type="button" aria-pressed={days.includes(day)} onClick={() => setDays(days.includes(day) ? days.filter((item) => item !== day) : [...days, day].sort())}>{name}</button>)}</div></fieldset>;
  const stale = result.isPlaceholderData || (typeof built === "object" && JSON.stringify(built) !== JSON.stringify(settled));

  return <div className="decision-lab">
    <div className="decision-input">
    <nav className="decision-templates" aria-label="Decisions">{templates.map(({ key, title }) =>
      <button key={key} type="button" aria-pressed={template === key} onClick={() => setTemplate(key)}><span>{title}</span><small>{blurbs[key]}</small></button>)}</nav>

    <form className="stack-form decision-form" aria-label={templates.find(({ key }) => key === template)!.title} onSubmit={(event) => event.preventDefault()}>
      {template === "purchase" && <div className="field-grid">{input("what", "What", { placeholder: "e.g. Laptop" })}{input("price", `Price (${currency})`, money$)}{input("date", "When", { type: "date" })}</div>}
      {template === "vehicle" && <div className="field-grid">
        {input("what", "Vehicle", { placeholder: "e.g. Used hatchback" })}{input("price", `Price (${currency})`, money$)}
        {input("down", `Down payment (${currency})`, money$)}{input("rate", "Annual rate (%)", { inputMode: "decimal" })}
        {input("term", "Term (months)", { type: "number", min: 1, max: 120 })}{input("costs", `Insurance, fuel and upkeep per month (${currency})`, money$)}
        {input("date", "Buy on", { type: "date" })}</div>}
      {template === "move" && <div className="field-grid">
        {input("what", "Place", { placeholder: "e.g. Apartment downtown" })}{input("rent", `Monthly rent (${currency})`, money$)}
        {input("deposit", `Deposit (${currency})`, money$)}{input("costs", `Utilities and other monthly costs (${currency})`, money$)}
        {input("date", "Move on", { type: "date" })}</div>}
      {template === "fewer" && <>{jobs.length ? <div className="field-grid">{jobPicker}{input("date", "Starting", { type: "date" })}</div> : <p className="empty">Add a job in Work first.</p>}{dayPicker("Stop working on")}</>}
      {template === "extra" && (jobs.length ? <div className="field-grid">{jobPicker}{input("date", "Date", { type: "date" })}{input("start", "Start", { type: "time" })}{input("end", "End", { type: "time" })}
        {input("breakMinutes", "Unpaid break (min)", { type: "number", min: 0, max: 720 })}</div> : <p className="empty">Add a job in Work first.</p>)}
      {template === "job" && <>
        <div className="field-grid">
          {input("employer", "Employer", { maxLength: 80 })}
          <label>Pay<select value={fields.payType} onChange={set("payType")}><option value="hourly">Hourly</option><option value="salary">Salary</option></select></label>
          {input("pay", fields.payType === "salary" ? "Annual salary (CAD)" : "Hourly rate (CAD)", money$)}
          {fields.payType === "salary" && input("hours", "Weekly hours", { inputMode: "decimal" })}
          {input("date", "Start date", { type: "date" })}
          <label>Paid into<select value={fields.account} onChange={set("account")}>{paying.map((account) => <option key={account.id} value={account.id}>{account.name}</option>)}</select></label>
          <label>Replaces<select value={fields.replaces} onChange={set("replaces")}><option value="">Keep current jobs</option>{jobs.map((job) => <option key={job.id} value={job.id}>{job.name}</option>)}</select></label>
        </div>
        {fields.payType === "hourly" && <>{dayPicker("Weekly shifts on")}<div className="field-grid">{input("start", "Start", { type: "time" })}{input("end", "End", { type: "time" })}
          {input("breakMinutes", "Unpaid break (min)", { type: "number", min: 0, max: 720 })}</div></>}
        <p className="form-note">Estimated as an Alberta job paid every two weeks, five days after each period, with basic TD1 claims.</p>
      </>}
      {alternatives.length > 0 && <label>Savings strategy<select value={goal ? strategy : ""} onChange={(event) => setStrategy(event.target.value)}>
        <option value="">Current goals</option>{alternatives.map((item) => <option key={item.id} value={item.id}>{item.name}</option>)}
      </select></label>}
      {typeof built === "string" && <p className="form-note" role="status">{built}</p>}
    </form>
    </div>

    <section className="decision-result" aria-labelledby="decision-heading" aria-busy={result.isFetching}>
      <h2 id="decision-heading" className="visually-hidden">Impact</h2>
      <DecisionChart baseline={result.data?.baseline ?? base.data?.baseline} options={result.data?.options ?? []} currency={currency} />
      {offline ? <p className="empty">Reconnect to evaluate decisions. They run on Barya’s server so every device agrees.</p> :
        result.isError ? <p className="field-error" role="alert">{result.error.message}</p> :
        !result.data ? (ready ? <Skeleton lines={4} label="Evaluating against your plan" /> : <EmptyState>The line is your current plan for the next year. Fill in the decision to draw it as a branch and measure the difference.</EmptyState>) : <>
          {stale && <p className="form-note" role="status">Recalculating…</p>}
          {!stale && result.data.options.map(o => <div key={o.name}>{o.name} <GravityLink baseline={result.data!.baseline} branch={o.branch} currency={currency} /></div>)}
          {result.data.options.map((option) => <Impact key={option.name} option={option} currency={currency} saved={saved.includes(option.name)} save={async () => {
            await submit({ kind: "scenario", scenario: { id: crypto.randomUUID(), name: option.name.slice(0, 80), baseVersion: result.data!.walletVersion, refresh: "live", archived: false, changes: option.changes, goal: option.branch.goalOverride } });
            setSaved([...saved, option.name]);
          }} />)}
          <details className="assumptions"><summary>Assumptions and notes</summary>
            <ul>{[...result.data.notes, ...result.data.baseline.assumptions, ...(result.data.options[0]?.branch.assumptions.filter((line) => !result.data!.baseline.assumptions.includes(line)) ?? [])].map((line) => <li key={line}>{line}</li>)}</ul>
            <Provenance items={[["Ledger version", `v${result.data.walletVersion}`], ["Calculation", "multiverse-v1"]]} /></details>
        </>}
    </section>
  </div>;
}

function Impact({ option, currency, saved, save }: { option: Option; currency: Currency; saved: boolean; save: () => Promise<void> }) {
  const { impact } = option;
  const signed = (value: string) => <Figure value={cents(value)} currency={currency} signed tone="auto" />;
  const hours = impact.workMinutes ? `${Math.floor(impact.workMinutes / 60)}h ${impact.workMinutes % 60}m` : "Not available";
  return <article className="decision-option" aria-label={option.name}>
    <header><h3>{option.name}</h3><UnitTag tone="hypothetical">What-if</UnitTag>
      <button className="button button-outline" disabled={saved} onClick={() => void save()}><Save size={16} strokeWidth={1.5} aria-hidden="true" />{saved ? "Saved as scenario" : "Save as scenario"}</button></header>
    <dl className="impact-grid">
      <div><dt>Immediately</dt><dd>{signed(impact.immediate)}</dd></div>
      <div><dt>{impact.paydayDate ? `Before payday (${dateLabel(impact.paydayDate, true)})` : "Before payday"}</dt><dd>{impact.paydayDate ? signed(impact.beforePayday) : "No paycheque ahead"}</dd></div>
      <div><dt>In 30 days</dt><dd>{signed(impact.day30)}</dd></div>
      <div><dt>In 90 days</dt><dd>{signed(impact.day90)}</dd></div>
      <div><dt>In a year</dt><dd>{signed(impact.day365)}</dd></div>
      <div><dt>Working time (first 30 days)</dt><dd className="figure">{hours}</dd></div>
      <div><dt>Days below zero</dt><dd className="figure">{impact.shortfallDays > 0 ? `+${impact.shortfallDays}` : impact.shortfallDays}{impact.shortfallAfter ? ` · from ${dateLabel(impact.shortfallAfter, true)}` : ""}</dd></div>
      <div><dt>Runway</dt><dd className="figure">{impact.runwayDaysBefore} → {impact.runwayDaysAfter} days</dd></div>
    </dl>
    <GoalOutcomes projected={option.branch.goals} />
    <p className="form-note">Ending cash {money(cents(option.branch.metrics.endingBalance), currency)} · lowest {money(cents(option.branch.metrics.lowestBalance), currency)}{cents(option.branch.metrics.debt) > 0n ? ` · debt ${money(cents(option.branch.metrics.debt), currency)} at a year` : ""}.</p>
    <ul className="decision-changes">{option.changes.map((change, index) => <li key={index}>{change.description || change.kind}</li>)}</ul>
  </article>;
}

/** The current plan for a year, dashed; each evaluated option is a dotted hypothetical branch over it. */
function DecisionChart({ baseline, options, currency }: { baseline?: Branch; options: Option[]; currency: Currency }) {
  const [cursor, setCursor] = useState(0);
  if (!baseline) return <Skeleton lines={5} label="Projecting your current plan" />;
  const dates = baseline.points.map(({ date }) => date);
  const index = Math.min(cursor, dates.length - 1);
  const lines = [{ id: "baseline", label: "Current plan", values: baseline.points.map(({ balance }) => cents(balance)), line: "dashed" as const },
    ...options.map((option, i) => {
      const byDate = new Map(option.branch.points.map(({ date, balance }) => [date, cents(balance)]));
      return { id: option.name, label: option.name, values: dates.map((date) => byDate.get(date)), line: "dotted" as const, tone: "hypothetical" as const, dash: ["1.5 3", "6 3"][i] };
    })];
  return <div className="decision-chart">
    <div className="chart-readout">
      <InstrumentLabel>{dateLabel(dates[index])}</InstrumentLabel>
      {lines.map((line) => line.values[index] !== undefined && <span key={line.id} className={line.id === "baseline" ? "inst" : "inst hypothetical"}>{line.label} <Figure value={line.values[index]!} currency={currency} tone={line.id === "baseline" ? undefined : "hypothetical"} /></span>)}
    </div>
    <ChartFrame label="Current plan and options" dates={dates} currency={currency} index={index} onIndex={setCursor} today={0} height={240} compactHeight={180} series={lines}
      valueText={(i) => lines.map((line) => `${line.label} ${line.values[i] === undefined ? "–" : money(line.values[i]!, currency)}`).join(", ")} />
  </div>;
}
