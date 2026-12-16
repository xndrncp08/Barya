"use client";

import { useState, type ReactNode } from "react";
import { ArrowRight, BriefcaseBusiness, CalendarPlus, ChevronRight, Clock3, Gift, Plus, Trash2, Upload } from "lucide-react";
import type { Account, Draft, Earning, Employment, Forecast, ForecastEvent, Paycheck, Plans, Shift } from "@/lib/model";
import { cents, dateLabel, dayKey, money } from "@/lib/money";
import { addDays, daysBetween } from "@/lib/intelligence";
import { Figure, InstrumentLabel, Provenance, Readout, UnitTag } from "../ui/figure";
import { EmptyState, IconButton, Skeleton } from "../ui/controls";
import { useWidth } from "../ui/chart";
import { readCalendar, shiftIdentity, type CalendarShift } from "@/lib/ics";
import { draftOf, employmentOf, openingRateDate, ruleLabel, type TermsDraft } from "@/lib/payroll";
import { Dialog } from "./forms";

type Submit = (draft: Draft) => Promise<void>;

const frequencies: Record<Employment["frequency"], string> = { weekly: "Weekly", biweekly: "Every two weeks", semimonthly: "Twice a month", monthly: "Monthly" };
const payDateRules: Record<TermsDraft["payDateRule"], string> = {
  exact: "Paid on the scheduled date", previous_business_day: "Moved to the previous business day", next_business_day: "Moved to the next business day",
};
const vacationLabels: Record<TermsDraft["vacation"], string> = { none: "None", per_cheque: "Paid on each cheque", accrued: "Accrued for time off" };
const earningKinds: Record<Earning["kind"], string> = { bonus: "Bonus", commission: "Commission", retroactive: "Retroactive pay", other: "Other irregular pay" };
const weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];

export function currentRate(job: Employment) {
  return job.rates?.at(-1)?.amount ?? job.hourlyRate ?? "0.00";
}

export function hours(minutes: number) {
  const whole = Math.floor(minutes / 60);
  const rest = minutes % 60;
  return rest ? `${whole} h ${rest} min` : `${whole} h`;
}

export function shiftMinutes(shift: Pick<Shift, "start" | "end" | "breakMinutes">) {
  const [sh, sm] = shift.start.split(":").map(Number);
  const [eh, em] = shift.end.split(":").map(Number);
  let span = eh * 60 + em - (sh * 60 + sm);
  if (span <= 0) span += 24 * 60;
  return Math.max(0, span - shift.breakMinutes);
}

// Net earnings per worked minute across estimated paycheques, kept as an exact ratio of cents to minutes.
export function earningRate(events: ForecastEvent[]) {
  let net = 0n;
  let minutes = 0n;
  let shifts = 0n;
  for (const { paycheck } of events) {
    if (!paycheck || paycheck.rules === "unsupported") continue;
    const worked = BigInt(paycheck.regularMinutes + paycheck.overtimeMinutes);
    if (worked === 0n) continue;
    net += cents(paycheck.net);
    minutes += worked;
    shifts += BigInt(paycheck.shiftCount);
  }
  return net > 0n && minutes > 0n ? { net, minutes, shifts } : undefined;
}

export function Work({ plans, accounts, forecast, submit, loading }: {
  plans: Plans; accounts: Account[]; forecast?: Forecast; submit: Submit; loading: boolean;
}) {
  const [dialog, setDialog] = useState<"terms" | "employer" | "shift" | "import" | "earning">();
  const [chosen, setChosen] = useState<string>();
  const job = plans.employments.find(({ id }) => id === chosen) ?? plans.employments[0];
  const deposit = accounts.filter((account) => account.currency === "CAD" && account.kind !== "credit");
  const paycheques = (forecast?.events ?? []).filter((event) => event.kind === "paycheck" && event.sourceId === job?.id);
  const close = () => setDialog(undefined);
  const addEmployer = async (draft: Draft) => { await submit(draft); setChosen(draft.employment?.id); close(); };

  if (!job) return <section className="pane work-empty" aria-labelledby="work-empty-heading">
    <EmptyState icon={BriefcaseBusiness} title="Connect your work to your money">
      Add your job once. Barya estimates each paycheque from your shifts using published CRA rules, then carries it into your cash forecast.</EmptyState>
    <h2 id="work-empty-heading" className="visually-hidden">Add a job</h2>
    {deposit.length ? <TermsForm accounts={deposit} submit={addEmployer} /> : <p className="form-note">Add a CAD chequing, savings or cash account first. Pay is deposited there.</p>}
  </section>;

  const today = dayKey();
  const shifts = plans.shifts.filter((shift) => shift.employmentId === job.id);
  const upcoming = shifts.filter((shift) => shift.date >= today);
  const past = shifts.filter((shift) => shift.date < today).reverse().slice(0, 12);
  const earnings = plans.earnings.filter((earning) => earning.employmentId === job.id).sort((a, b) => b.payDate.localeCompare(a.payDate));
  const salary = job.payType === "salary";
  const current = paycheques.find((event) => event.paycheck!.periodEnd >= today)?.paycheck ?? paycheques[0]?.paycheck;
  return <div className="work-layout">
    <div className="employer-switch" role="group" aria-label="Employers">
      {plans.employments.map((employment) => <button key={employment.id} type="button" aria-pressed={employment.id === job.id}
        onClick={() => setChosen(employment.id)}>{employment.name}</button>)}
      <button type="button" className="add-employer" onClick={() => setDialog("employer")}><Plus size={14} strokeWidth={1.5} aria-hidden="true" /> Add employer</button>
    </div>
    <div className="work-sheet">
    <section className="work-job" aria-labelledby="job-heading">
      <div>
        <h2 id="job-heading">{job.name}</h2>
        <p className="job-meta"><Figure value={cents(currentRate(job))} currency="CAD" />{salary ? " a year" : "/h"} · {frequencies[job.frequency]} · paid {job.payDelayDays} days after each period · Alberta</p>
      </div>
      <div className="work-actions">
        <button className="text-button" onClick={() => setDialog("terms")}>Edit terms</button>
        {!salary && <button className="button button-outline" onClick={() => setDialog("import")}><Upload size={16} strokeWidth={1.5} aria-hidden="true" /> Import calendar</button>}
        {!salary && <button className="button button-outline" onClick={() => setDialog("shift")}><CalendarPlus size={16} strokeWidth={1.5} aria-hidden="true" /> Add shift</button>}
      </div>
    </section>

    {current && <PayPeriod pay={current} shifts={shifts} salary={salary} />}

    </div>
    <div className="work-grid">
      <section className="pane paycheque-panel" aria-labelledby="cheques-heading">
        <header className="pane-head"><h2 id="cheques-heading">Next paycheques</h2><UnitTag tone="estimated">Estimates</UnitTag></header>
        {loading && !forecast ? <Skeleton lines={3} label="Calculating from your shifts" /> :
          !forecast ? <EmptyState>Connect to Barya to estimate paycheques. The calculation runs on the server so every device agrees.</EmptyState> :
          paycheques.length ? <ol className="paycheque-list">{paycheques.map((event) => <PaychequeRow key={event.paycheck!.periodEnd} pay={event.paycheck!} job={job} />)}</ol> :
          <EmptyState>{salary ? "No paycheques fall in the forecast window yet." : "No paycheques fall in the forecast window yet. Add shifts in a current pay period."}</EmptyState>}
        <section className={`earning-strip${earnings.length ? "" : " empty-strip"}`} aria-labelledby="earning-heading">
          <header><h3 id="earning-heading">Irregular pay</h3>
            {!earnings.length && <span className="form-note">Bonuses, commission and retroactive pay join the first cheque paid on or after their date.</span>}
            <button className="text-button" onClick={() => setDialog("earning")}><Plus size={14} strokeWidth={1.5} aria-hidden="true" /> Add</button></header>
          {earnings.length > 0 && <EarningList earnings={earnings} submit={submit} />}
        </section>
      </section>
      <CostInTime events={paycheques} />
    </div>

    {!salary && <section className="pane shift-panel" aria-labelledby="shifts-heading">
      <header className="pane-head"><h2 id="shifts-heading">Shifts</h2><InstrumentLabel>{upcoming.length} upcoming</InstrumentLabel></header>
      <ShiftList shifts={upcoming} empty="No upcoming shifts. Add one or import your work calendar." submit={submit} />
      {past.length > 0 && <details className="past-shifts"><summary>Recent shifts</summary><ShiftList shifts={past} submit={submit} /></details>}
    </section>}

    {dialog === "terms" && <Dialog title="Employment terms" close={close} className="dialog-wide">
      <TermsForm key={job.id} accounts={deposit} current={job} submit={async (draft) => { await submit(draft); close(); }} />
    </Dialog>}
    {dialog === "employer" && <Dialog title="Add employer" close={close} className="dialog-wide">
      <TermsForm accounts={deposit} submit={addEmployer} second />
    </Dialog>}
    {dialog === "shift" && <Dialog title="Add shift" close={close}>
      <ShiftForm job={job} submit={async (draft) => { await submit(draft); close(); }} />
    </Dialog>}
    {dialog === "import" && <Dialog title="Import work calendar" close={close}>
      <CalendarImport job={job} submit={async (draft) => { await submit(draft); }} done={close} />
    </Dialog>}
    {dialog === "earning" && <Dialog title="Add irregular pay" close={close}>
      <EarningForm job={job} submit={async (draft) => { await submit(draft); close(); }} />
    </Dialog>}
  </div>;
}

const minutesOf = (time: string) => { const [h, m] = time.split(":").map(Number); return h * 60 + m; };

/**
 * The pay period as a track from its first day to the pay date. Shifts sit at their real times of day:
 * worked shifts are filled, scheduled ones outlined. The period end and the pay date are marked.
 */
function PayPeriod({ pay, shifts, salary }: { pay: Paycheck; shifts: Shift[]; salary: boolean }) {
  const [ref, width] = useWidth<HTMLDivElement>();
  const today = dayKey();
  const days = daysBetween(pay.periodStart, pay.payDate) + 1;
  const inPeriod = shifts.filter((shift) => shift.date >= pay.periodStart && shift.date <= pay.periodEnd);
  const worked = inPeriod.filter((shift) => shift.date < today);
  const unit = width / days;
  const x = (date: string, minutes = 0) => (daysBetween(pay.periodStart, date) + minutes / 1440) * unit;
  const endX = x(pay.periodEnd) + unit;
  const nowX = today >= pay.periodStart && today <= pay.payDate ? x(today, new Date().getHours() * 60 + new Date().getMinutes()) : undefined;
  const label = `Pay period ${dateLabel(pay.periodStart, true)} to ${dateLabel(pay.periodEnd, true)}: ${inPeriod.length} shifts, ${worked.length} worked and ${inPeriod.length - worked.length} scheduled, paid ${dateLabel(pay.payDate)}.`;
  const every = unit < 30 ? 2 : 1;
  const deductions = cents(pay.gross) - cents(pay.net);
  const total = pay.regularMinutes + pay.overtimeMinutes;
  return <section className="pane period" aria-labelledby="period-heading">
    <span className="grain" aria-hidden="true" />
    <header className="pane-head"><h2 id="period-heading">Pay period</h2>
      <InstrumentLabel>{dateLabel(pay.periodStart, true)} – {dateLabel(pay.periodEnd, true)} · paid {dateLabel(pay.payDate, true)}</InstrumentLabel></header>
    <div className="period-body">
      <div ref={ref} className="period-track">
        <svg viewBox={`0 0 ${width} 92`} style={{ width: "100%", height: 92 }} role="img" aria-label={label}>
          <rect className="period-span" x={0} y={18} width={endX} height={36} />
          {Array.from({ length: days }, (_, i) => <path key={i} className={i * unit >= endX ? "day-rule after" : "day-rule"} d={`M${i * unit},18V54`} />)}
          {!salary && inPeriod.map((shift) => {
            const start = minutesOf(shift.start);
            let end = minutesOf(shift.end);
            if (end <= start) end += 1440;
            return <rect key={shift.id} className={shift.date < today ? "seg worked" : "seg scheduled"} x={x(shift.date, start)} y={24} width={Math.max(2, (end - start) / 1440 * unit)} height={24} rx={1} />;
          })}
          <path className="period-end" d={`M${endX},10V62`} />
          <g className="pay-marker"><path d={`M${x(pay.payDate) + unit / 2},8V62`} /><path className="pay-diamond" d={`M${x(pay.payDate) + unit / 2},30l6,6l-6,6l-6,-6z`} /></g>
          {nowX !== undefined && <path className="now-rule" d={`M${nowX},12V60`} />}
          {Array.from({ length: days }, (_, i) => {
            const date = addDays(pay.periodStart, i);
            if (i % every && date !== pay.payDate) return null;
            return <text key={i} className={date === pay.payDate ? "axis pay" : "axis"} x={i * unit + unit / 2} y={82} textAnchor="middle">{date === pay.payDate ? "Pay" : Number(date.slice(8))}</text>;
          })}
        </svg>
        <ul className="legend" aria-label="Track legend">
          <li><span className="key key-worked" />Worked</li><li><span className="key key-scheduled" />Scheduled</li>
          <li><span className="key key-pay" />Pay date</li>{nowX !== undefined && <li><span className="key key-now" />Now</li>}
        </ul>
      </div>
      <Readout className="pay-readout" items={[
        { key: "hours", label: "Hours", value: <span className="fig fig-m">{hours(total)}</span>, note: pay.overtimeMinutes ? `incl. ${hours(pay.overtimeMinutes)} overtime` : `${pay.shiftCount} shifts` },
        { key: "gross", label: "Gross", value: <Figure value={cents(pay.gross)} currency="CAD" size="m" /> },
        { key: "deductions", label: "Deductions", value: <Figure value={-deductions} currency="CAD" size="m" />, note: ruleLabel(pay.rules) },
        { key: "net", label: "Net pay", value: <Figure value={cents(pay.net)} currency="CAD" size="m" tone="positive" />, note: <>Estimate · {dateLabel(pay.payDate, true)}</> },
      ]} />
    </div>
  </section>;
}

export function PaychequeRow({ pay, job, open }: { pay: Paycheck; job: Employment; open?: boolean }) {
  const amount = (value: string) => money(cents(value), "CAD");
  const has = (value: string) => cents(value) !== 0n;
  const worked = pay.regularMinutes + pay.overtimeMinutes;
  const moved = pay.scheduledPayDate !== pay.payDate;
  const deductions: [string, string][] = [
    ["CPP", pay.cpp], ["CPP2", pay.cpp2], ["EI", pay.ei], ["Federal tax", pay.federalTax], ["Alberta tax", pay.provincialTax],
    ...pay.deductions.map(({ name, amount: value, timing }): [string, string] => [`${name} · ${timing === "pretax" ? "before tax" : "after tax"}`, value]),
  ];
  return <li>
    <details open={open}>
      <summary>
        <span><strong>{dateLabel(pay.payDate)}</strong><small className="mono">{dateLabel(pay.periodStart, true)} – {dateLabel(pay.periodEnd, true)}{worked ? ` · ${hours(worked)}` : ""}{pay.overtimeMinutes > 0 ? ` incl. ${hours(pay.overtimeMinutes)} overtime` : ""}{has(pay.bonus) ? " · includes irregular pay" : ""}</small></span>
        <span className="paycheque-net"><Figure value={cents(pay.net)} currency="CAD" tone="positive" /><small>Estimate</small></span>
        <ChevronRight className="disclosure-mark" size={16} aria-hidden="true" />
      </summary>
      <dl className="paycheque-breakdown">
        <div><dt>{job.payType === "salary" ? "Salary" : "Wages"}{worked && job.payType !== "salary" ? <small>{hours(worked)}</small> : null}</dt><dd className="figure">{amount(pay.wages)}</dd></div>
        {(has(pay.holidayPay) || pay.holidays.length > 0) && <div><dt>General holiday pay<small>{pay.holidays.join(", ")}</small></dt><dd className="figure">{amount(pay.holidayPay)}</dd></div>}
        {has(pay.vacationPay) && <div><dt>Vacation pay</dt><dd className="figure">{amount(pay.vacationPay)}</dd></div>}
        {has(pay.bonus) && <div><dt>Bonus and irregular pay</dt><dd className="figure">{amount(pay.bonus)}</dd></div>}
        <div className="subtotal"><dt>Gross pay</dt><dd className="figure">{amount(pay.gross)}</dd></div>
        {pay.rules !== "unsupported" && deductions.map(([label, value]) => <div key={label}><dt>{label}</dt><dd className="figure">{has(value) ? "−" : ""}{amount(value)}</dd></div>)}
        <div className="total"><dt>Estimated net</dt><dd className="figure">{amount(pay.net)}</dd></div>
        {has(pay.vacationAccrued) && <div className="aside"><dt>Vacation accrued, not paid</dt><dd className="figure">{amount(pay.vacationAccrued)}</dd></div>}
      </dl>
      <p className="form-note">{moved ? <>Scheduled for {dateLabel(pay.scheduledPayDate, true)}, moved to {dateLabel(pay.payDate, true)} by the employer’s weekend and holiday rule. </> : null}
        {pay.rules === "unsupported" ? "No published payroll rules cover this pay date yet, so deductions are not estimated." :
          `Estimated with ${ruleLabel(pay.rules)} and ${job.federalClaim === undefined ? "basic TD1 claims (claim code 1)" : "your TD1 claim amounts"}. Your employer’s statement is authoritative. `}
        <Provenance items={[["Payroll rules", pay.rules], ["Pay period", `${pay.periodStart} to ${pay.periodEnd}`]]} /></p>
    </details>
  </li>;
}

function EarningList({ earnings, submit }: { earnings: Earning[]; submit: Submit }) {
  const [removing, setRemoving] = useState<string>();
  if (!earnings.length) return <p className="empty">Bonuses, commission and retroactive pay join the first cheque paid on or after their date.</p>;
  return <ul className="bill-list">{earnings.map((earning) => <li key={earning.id}>
    <Gift size={16} strokeWidth={1.5} aria-hidden="true" className="muted" />
    <div><strong>{earning.description || earningKinds[earning.kind]}</strong><small>{earningKinds[earning.kind]} · {dateLabel(earning.payDate)}</small></div>
    <Figure value={cents(earning.amount)} currency="CAD" />
    {removing === earning.id ?
      <button className="text-button danger" onClick={() => void submit({ kind: "retire", retire: { kind: "earning", id: earning.id } }).then(() => setRemoving(undefined))}>Confirm remove</button> :
      <IconButton label={`Remove ${earning.description || earningKinds[earning.kind]}`} icon={Trash2} onClick={() => setRemoving(earning.id)} />}
  </li>)}</ul>;
}

function EarningForm({ job, submit }: { job: Employment; submit: Submit }) {
  const [error, setError] = useState("");
  return <form className="stack-form" onSubmit={async (event) => {
    event.preventDefault();
    const data = Object.fromEntries(new FormData(event.currentTarget)) as Record<string, string>;
    if (!/^\d{1,12}(\.\d{1,2})?$/.test(data.amount) || cents(data.amount) <= 0n) return setError("Enter the gross amount, for example 500.00.");
    try {
      await submit({ kind: "earning", earning: { id: crypto.randomUUID(), employmentId: job.id, kind: data.kind as Earning["kind"],
        payDate: data.payDate, amount: data.amount, ...(data.description.trim() ? { description: data.description.trim() } : {}) } });
    } catch (failure) { setError(failure instanceof Error ? failure.message : "Barya could not save this payment."); }
  }}>
    <div className="field-grid">
      <Field label="Type"><select name="kind" defaultValue="bonus">{Object.entries(earningKinds).map(([value, label]) => <option key={value} value={value}>{label}</option>)}</select></Field>
      <Field label="Gross amount (CAD)"><input name="amount" inputMode="decimal" required placeholder="0.00" /></Field>
      <Field label="Paid on or after" note="Joins the first cheque from this date"><input name="payDate" type="date" required defaultValue={dayKey()} /></Field>
      <Field label="Description" note="Optional"><input name="description" maxLength={80} placeholder="e.g. Holiday bonus" /></Field>
    </div>
    <p className="form-note">Taxed with the CRA bonus method on that cheque, so withholding can be higher than on regular pay.</p>
    {error && <p className="field-error" role="alert">{error}</p>}
    <button className="button button-primary">Add to {job.name} <ArrowRight size={17} /></button>
  </form>;
}

function ShiftList({ shifts, empty, submit }: { shifts: Shift[]; empty?: string; submit: Submit }) {
  const [removing, setRemoving] = useState<string>();
  if (!shifts.length) return empty ? <p className="empty">{empty}</p> : null;
  return <ul className="shift-list">{shifts.map((shift) => <li key={shift.id}>
    <time dateTime={shift.date}><span>{new Intl.DateTimeFormat("en-CA", { weekday: "short", timeZone: "UTC" }).format(new Date(`${shift.date}T12:00:00Z`))}</span>{dateLabel(shift.date, true)}</time>
    <div><strong className="mono">{shift.start}–{shift.end}</strong><small>{hours(shiftMinutes(shift))} paid{shift.breakMinutes ? ` · ${shift.breakMinutes} min break` : ""}{shift.source !== "manual" ? " · imported" : ""}</small></div>
    {removing === shift.id ?
      <button className="text-button danger" onClick={() => void submit({ kind: "retire", retire: { kind: "shift", id: shift.id } }).then(() => setRemoving(undefined))}>Confirm remove</button> :
      <IconButton label={`Remove shift on ${dateLabel(shift.date)}`} icon={Trash2} onClick={() => setRemoving(shift.id)} />}
  </li>)}</ul>;
}


function Field({ label, children, note }: { label: string; children: ReactNode; note?: ReactNode }) {
  return <label>{label}{children}{note && <small className="muted">{note}</small>}</label>;
}

// One advanced term, closed by default; the summary states the current value and whether it is the default.
function Term({ title, value, isDefault, children }: { title: string; value: string; isDefault?: boolean; children: ReactNode }) {
  return <details className="term">
    <summary><span>{title}</span><span className="term-value">{value}{isDefault && <small>Default</small>}</span><ChevronRight size={16} aria-hidden="true" /></summary>
    <div className="term-body">{children}</div>
  </details>;
}

function Choice<T extends string>({ name, value, options, change }: { name: string; value: T; options: Record<T, string>; change: (value: T) => void }) {
  return <div className="choice-list">{(Object.entries(options) as [T, string][]).map(([key, label]) =>
    <label key={key}><input type="radio" name={name} checked={value === key} onChange={() => change(key)} />{label}</label>)}</div>;
}

function TermsForm({ accounts, current, submit, second }: { accounts: Account[]; current?: Employment; submit: Submit; second?: boolean }) {
  const [draft, setDraft] = useState(() => draftOf(current, accounts[0]?.id ?? ""));
  const [rate, setRate] = useState({ from: "", amount: "" });
  const [error, setError] = useState("");
  const set = (patch: Partial<TermsDraft>) => setDraft((value) => ({ ...value, ...patch }));
  const salary = draft.payType === "salary";
  const latest = draft.rates.at(-1)!;
  const unit = salary ? " a year" : "/h";
  const setDeduction = (index: number, patch: Partial<TermsDraft["deductions"][number]>) =>
    set({ deductions: draft.deductions.map((item, at) => at === index ? { ...item, ...patch } : item) });
  const setYtd = (patch: Partial<NonNullable<TermsDraft["ytd"]>>) => set({ ytd: { ...draft.ytd!, ...patch } });

  return <form className="stack-form terms-form" noValidate onSubmit={async (event) => {
    event.preventDefault();
    const employment = employmentOf(draft, current?.id ?? crypto.randomUUID(), current);
    if (typeof employment === "string") return setError(employment);
    setError("");
    try { await submit({ kind: "employment", employment }); }
    catch (failure) { setError(failure instanceof Error ? failure.message : "Barya could not save these terms."); }
  }}>
    <Field label="Employer"><input value={draft.name} onChange={(event) => set({ name: event.target.value })} maxLength={80} placeholder="e.g. Riverside Grocery" /></Field>
    <div className="kind-picker" role="group" aria-label="Pay type">
      {(["hourly", "salary"] as const).map((type) => <button key={type} type="button" aria-pressed={draft.payType === type} onClick={() => set({ payType: type })}>{type === "hourly" ? "Hourly" : "Salary"}</button>)}
    </div>
    <div className="field-grid">
      <Field label={salary ? "Annual salary (CAD)" : "Hourly rate (CAD)"}><input inputMode="decimal" value={latest.amount} placeholder="0.00"
        onChange={(event) => set({ rates: [...draft.rates.slice(0, -1), { ...latest, amount: event.target.value.trim() }] })} /></Field>
      {salary && <Field label="Weekly hours" note="Standard hours in your contract"><input inputMode="decimal" value={draft.weeklyHours} placeholder="e.g. 37.5" onChange={(event) => set({ weeklyHours: event.target.value.trim() })} /></Field>}
      <Field label="Paid into"><select value={draft.accountId} onChange={(event) => set({ accountId: event.target.value })}>{accounts.map((account) => <option key={account.id} value={account.id}>{account.name}</option>)}</select></Field>
      <Field label="Pay frequency"><select value={draft.frequency} onChange={(event) => set({ frequency: event.target.value as TermsDraft["frequency"] })}>{Object.entries(frequencies).map(([value, label]) => <option key={value} value={value}>{label}</option>)}</select></Field>
      <Field label="A recent period ended on" note="Any past pay period end date"><input type="date" value={draft.periodEnd} onChange={(event) => set({ periodEnd: event.target.value })} /></Field>
      <Field label="Days until payday" note="From period end to deposit"><input type="number" min={0} max={31} value={draft.payDelayDays} placeholder="e.g. 6" onChange={(event) => set({ payDelayDays: event.target.value })} /></Field>
    </div>

    <div className="terms">
      <p className="eyebrow">More terms</p>
      <Term title="Pay date on weekends and holidays" value={payDateRules[draft.payDateRule]} isDefault={draft.payDateRule === "exact"}>
        <Choice name="payDateRule" value={draft.payDateRule} options={payDateRules} change={(payDateRule) => set({ payDateRule })} />
        <p className="form-note">Holidays are Alberta general holidays. Check your employer’s pay calendar.</p>
      </Term>
      <Term title="Rate history" value={draft.rates.length === 1 ? "One rate" : `${draft.rates.length} rates`}>
        <ol className="rate-list">{draft.rates.map((item, index) => <li key={`${item.from}-${index}`}>
          <span>{item.from === openingRateDate ? "From the start" : `From ${dateLabel(item.from)}`}</span>
          <strong className="figure">{/^\d+(\.\d{1,2})?$/.test(item.amount) ? `${money(cents(item.amount), "CAD")}${unit}` : "Not entered"}</strong>
          {draft.rates.length > 1 && <button type="button" className="icon-button" aria-label={`Remove the rate from ${item.from}`} onClick={() => set({ rates: draft.rates.filter((_, at) => at !== index) })}><Trash2 size={15} /></button>}
        </li>)}</ol>
        <div className="field-grid">
          <Field label="New rate effective"><input type="date" value={rate.from} onChange={(event) => setRate({ ...rate, from: event.target.value })} /></Field>
          <Field label={salary ? "New annual salary" : "New hourly rate"}><input inputMode="decimal" value={rate.amount} placeholder="0.00" onChange={(event) => setRate({ ...rate, amount: event.target.value.trim() })} /></Field>
        </div>
        <button type="button" className="button button-outline" disabled={!rate.from || !rate.amount} onClick={() => {
          if (rate.from <= latest.from) return setError("A new rate takes effect after the latest one.");
          setError("");
          set({ rates: [...draft.rates, rate] });
          setRate({ from: "", amount: "" });
        }}><Plus size={16} /> Add rate</button>
        <p className="form-note">{salary ? "Salary uses the rate in effect on each period end." : "Hourly pay uses the rate in effect on each day worked."}</p>
      </Term>
      <Term title="Vacation pay" value={draft.vacation === "none" ? "None" : `${vacationLabels[draft.vacation]} · ${draft.vacationPercent || "?"}%`} isDefault={draft.vacation === "none"}>
        <Choice name="vacation" value={draft.vacation} options={vacationLabels} change={(vacation) => set({ vacation })} />
        {draft.vacation !== "none" && <Field label="Percent of wages" note="Alberta’s minimum is 4%, or 6% after five years. Use the rate on your statement."><input inputMode="decimal" value={draft.vacationPercent} placeholder="e.g. 4" onChange={(event) => set({ vacationPercent: event.target.value.trim() })} /></Field>}
      </Term>
      {!salary && <Term title="General holidays" value={draft.holidayEligible ? `Eligible · ${draft.normalDays.length} normal days` : "Not eligible"} isDefault={!draft.holidayEligible}>
        <label className="check"><input type="checkbox" checked={draft.holidayEligible} onChange={(event) => set({ holidayEligible: event.target.checked })} />Eligible for Alberta general holiday pay</label>
        <p className="form-note">Usually after working for the employer on 30 days in the past 12 months.</p>
        {draft.holidayEligible && <div className="day-picker" role="group" aria-label="Normal work days">{weekdays.map((name, index) =>
          <button key={name} type="button" aria-pressed={draft.normalDays.includes(index)} onClick={() => set({
            normalDays: draft.normalDays.includes(index) ? draft.normalDays.filter((day) => day !== index) : [...draft.normalDays, index],
          })}>{name}</button>)}</div>}
        {draft.holidayEligible && <p className="form-note">A holiday on a normal work day earns an average day’s wage, plus 1.5× for hours worked.</p>}
      </Term>}
      <Term title="Tax claims (TD1)" value={draft.claims === "basic" ? "Basic personal amounts" : `Federal ${draft.federalClaim || "?"} · Alberta ${draft.provincialClaim || "?"}`} isDefault={draft.claims === "basic"}>
        <Choice name="claims" value={draft.claims} options={{ basic: "Basic personal amounts (claim code 1)", custom: "Amounts from my TD1 forms" }} change={(claims) => set({ claims })} />
        {draft.claims === "custom" && <div className="field-grid">
          <Field label="Federal TD1 total"><input inputMode="decimal" value={draft.federalClaim} placeholder="0.00" onChange={(event) => set({ federalClaim: event.target.value.trim() })} /></Field>
          <Field label="Alberta TD1AB total"><input inputMode="decimal" value={draft.provincialClaim} placeholder="0.00" onChange={(event) => set({ provincialClaim: event.target.value.trim() })} /></Field>
        </div>}
        <p className="form-note">A second job usually claims 0 (claim code 0), because the basic amounts are already claimed at your main job.
          {" "}<button type="button" className="inline-link" onClick={() => set({ claims: "custom", federalClaim: "0.00", provincialClaim: "0.00" })}>Claim 0 at this job</button></p>
      </Term>
      <Term title="Other deductions" value={draft.deductions.length ? `${draft.deductions.length} per cheque` : "None"} isDefault={!draft.deductions.length}>
        {draft.deductions.map((item, index) => <fieldset key={index} className="deduction-row">
          <legend className="visually-hidden">Deduction {index + 1}</legend>
          <Field label="Name"><input value={item.name} maxLength={60} placeholder="e.g. Union dues" onChange={(event) => setDeduction(index, { name: event.target.value })} /></Field>
          <Field label={item.kind === "percent" ? "Percent of gross" : "Per cheque (CAD)"}><input inputMode="decimal" value={item.amount} placeholder="0.00" onChange={(event) => setDeduction(index, { amount: event.target.value.trim() })} /></Field>
          <Field label="Amount type"><select value={item.kind} onChange={(event) => setDeduction(index, { kind: event.target.value as "fixed" })}><option value="fixed">Fixed amount</option><option value="percent">Percent of gross</option></select></Field>
          <Field label="Taken"><select value={item.timing} onChange={(event) => setDeduction(index, { timing: event.target.value as "pretax" })}><option value="pretax">Before tax</option><option value="posttax">After tax</option></select></Field>
          <button type="button" className="text-button danger" onClick={() => set({ deductions: draft.deductions.filter((_, at) => at !== index) })}><Trash2 size={15} /> Remove</button>
        </fieldset>)}
        {draft.deductions.length < 10 && <button type="button" className="button button-outline" onClick={() => set({ deductions: [...draft.deductions, { name: "", kind: "fixed", amount: "", timing: "pretax" }] })}><Plus size={16} /> Add deduction</button>}
        <p className="form-note">Before-tax deductions, such as a registered pension or union dues, lower taxable income only.</p>
      </Term>
      <Term title="Year-to-date figures" value={draft.ytd ? `From a statement${draft.ytd.asOf ? ` on ${dateLabel(draft.ytd.asOf, true)}` : ""}` : "Estimated from Barya’s cheques"} isDefault={!draft.ytd}>
        {draft.ytd ? <>
          <div className="field-grid">
            <Field label="As of pay date"><input type="date" value={draft.ytd.asOf} onChange={(event) => setYtd({ asOf: event.target.value })} /></Field>
            <Field label="Gross earnings YTD"><input inputMode="decimal" value={draft.ytd.pensionable} placeholder="0.00" onChange={(event) => setYtd({ pensionable: event.target.value.trim() })} /></Field>
            <Field label="CPP YTD"><input inputMode="decimal" value={draft.ytd.cpp} placeholder="0.00" onChange={(event) => setYtd({ cpp: event.target.value.trim() })} /></Field>
            <Field label="CPP2 YTD"><input inputMode="decimal" value={draft.ytd.cpp2} placeholder="0.00" onChange={(event) => setYtd({ cpp2: event.target.value.trim() })} /></Field>
            <Field label="EI YTD"><input inputMode="decimal" value={draft.ytd.ei} placeholder="0.00" onChange={(event) => setYtd({ ei: event.target.value.trim() })} /></Field>
          </div>
          <button type="button" className="text-button danger" onClick={() => set({ ytd: undefined })}>Stop using these figures</button>
        </> : <button type="button" className="button button-outline" onClick={() => set({ ytd: { asOf: "", pensionable: "", cpp: "", cpp2: "", ei: "" } })}><Plus size={16} /> Enter from a pay statement</button>}
        <p className="form-note">Year-to-date CPP and EI stop deductions at the annual maximums. They replace Barya’s running estimate for later cheques this year.</p>
      </Term>
    </div>
    {error && <p className="field-error" role="alert">{error}</p>}
    <button className="button button-primary">{current ? "Save terms" : second ? "Add employer" : "Add job"} <ArrowRight size={17} /></button>
  </form>;
}

function ShiftForm({ job, submit }: { job: Employment; submit: Submit }) {
  const [preview, setPreview] = useState({ start: "09:00", end: "17:00", breakMinutes: 30 });
  return <form className="stack-form" onChange={(event) => {
    const data = new FormData(event.currentTarget);
    setPreview({ start: String(data.get("start")), end: String(data.get("end")), breakMinutes: Number(data.get("break")) || 0 });
  }} onSubmit={(event) => {
    event.preventDefault();
    const data = new FormData(event.currentTarget);
    void submit({ kind: "shift", shifts: [{ id: crypto.randomUUID(), employmentId: job.id, date: String(data.get("date")),
      start: String(data.get("start")), end: String(data.get("end")), breakMinutes: Number(data.get("break")) || 0, source: "manual" }] });
  }}>
    <div className="field-grid">
      <Field label="Date"><input name="date" type="date" required defaultValue={dayKey()} /></Field>
      <Field label="Unpaid break (min)"><input name="break" type="number" min={0} max={720} defaultValue={30} /></Field>
      <Field label="Start"><input name="start" type="time" required defaultValue="09:00" /></Field>
      <Field label="End" note="Earlier than start means overnight"><input name="end" type="time" required defaultValue="17:00" /></Field>
    </div>
    <p className="form-note"><Clock3 size={14} aria-hidden="true" /> {hours(shiftMinutes(preview))} paid · about {money(cents(currentRate(job)) * BigInt(shiftMinutes(preview)) / 60n, "CAD")} before deductions</p>
    <button className="button button-primary">Add shift <ArrowRight size={17} /></button>
  </form>;
}

function CalendarImport({ job, submit, done }: { job: Employment; submit: Submit; done: () => void }) {
  const [found, setFound] = useState<{ shifts: CalendarShift[]; skipped: number; unreadableZones: number }>();
  const [chosen, setChosen] = useState<Set<string>>(new Set());
  const [breakMinutes, setBreakMinutes] = useState(30);
  const [status, setStatus] = useState("");
  const today = dayKey();
  return <div className="stack-form">
    <p className="form-note">Choose an .ics file exported from your schedule, such as a Dayforce calendar subscription saved to a file. Barya reads it on this device and never asks for your employer password.</p>
    <label>Calendar file<input type="file" accept=".ics,text/calendar" onChange={async (event) => {
      const file = event.target.files?.[0];
      if (!file) return;
      if (file.size > 2_000_000) return setStatus("Choose a calendar file under 2 MB.");
      const read = readCalendar(await file.text(), job.timezone);
      const recent = read.shifts.filter((shift) => shift.date >= shiftDay(today, -42));
      setFound({ shifts: recent, skipped: read.skipped + read.shifts.length - recent.length, unreadableZones: read.unreadableZones });
      setChosen(new Set(recent.map(({ uid }) => uid)));
      setStatus("");
    }} /></label>
    {found && <>
      <Field label="Unpaid break for shifts over 5 hours (min)"><input type="number" min={0} max={120} value={breakMinutes} onChange={(event) => setBreakMinutes(Number(event.target.value) || 0)} /></Field>
      {found.shifts.length ? <ul className="import-list">{found.shifts.map((shift) => <li key={shift.uid}><label>
        <input type="checkbox" checked={chosen.has(shift.uid)} onChange={(event) => {
          const next = new Set(chosen);
          if (event.target.checked) next.add(shift.uid); else next.delete(shift.uid);
          setChosen(next);
        }} />
        <span><strong>{dateLabel(shift.date)}</strong> {shift.start}–{shift.end}<small>{shift.summary}</small></span>
      </label></li>)}</ul> : <p className="empty">No timed events from the last six weeks onward were found.</p>}
      {found.skipped > 0 && <p className="form-note">{found.skipped} all-day, repeating, cancelled or older events were left out.</p>}
      {found.unreadableZones > 0 && <p className="field-error">{found.unreadableZones} events use a time zone this browser cannot read. Add them manually.</p>}
      <button className="button button-primary" disabled={!chosen.size || status === "Importing…"} onClick={async () => {
        setStatus("Importing…");
        const picked = found.shifts.filter(({ uid }) => chosen.has(uid));
        const shifts = await Promise.all(picked.map(async (shift) => ({
          id: await shiftIdentity(job.id, shift.uid), employmentId: job.id, date: shift.date, start: shift.start, end: shift.end,
          breakMinutes: shift.minutes > 300 ? breakMinutes : 0, source: "ics" as const, sourceUid: shift.uid,
        })));
        for (let index = 0; index < shifts.length; index += 100) await submit({ kind: "shift", shifts: shifts.slice(index, index + 100) });
        setStatus(`${shifts.length} ${shifts.length === 1 ? "shift" : "shifts"} queued. Re-importing the same file updates them instead of duplicating.`);
        setTimeout(done, 1200);
      }}>Import {chosen.size} {chosen.size === 1 ? "shift" : "shifts"} <ArrowRight size={17} /></button>
    </>}
    {status && <p role="status" className="form-note">{status}</p>}
  </div>;
}

function shiftDay(day: string, days: number) {
  const date = new Date(`${day}T12:00:00Z`);
  date.setUTCDate(date.getUTCDate() + days);
  return date.toISOString().slice(0, 10);
}

/** Cost in time: a price measured in hours and shifts of estimated take-home pay. */
function CostInTime({ events }: { events: ForecastEvent[] }) {
  const [typed, setPrice] = useState("");
  const [commute, setCommute] = useState("");
  const rate = earningRate(events);
  // An example price keeps the instrument readable before anything is typed; it is labelled as an example.
  const example = !typed;
  const price = typed || "120.00";
  const valid = /^\d{1,9}(\.\d{1,2})?$/.test(price) && cents(price) > 0n;
  const commuteValid = commute === "" || /^\d{1,5}(\.\d{1,2})?$/.test(commute);
  let result: ReactNode = <p className="time-hint">Enter a price to see what it costs in working time.</p>;
  if (!rate) result = <p className="time-hint">Add shifts in an upcoming pay period to measure purchases in working time.</p>;
  else if (valid && commuteValid) {
    const net = rate.net - (commute ? cents(commute) * rate.shifts : 0n);
    if (net <= 0n) result = <p className="field-error">Work costs exceed estimated net pay for these shifts.</p>;
    else {
      const minutes = (cents(price) * rate.minutes + net - 1n) / net;
      const perShift = rate.shifts > 0n ? rate.minutes / rate.shifts : 0n;
      const tenths = perShift > 0n ? (minutes * 10n + perShift / 2n) / perShift : 0n;
      result = <div className="time-cost" aria-live="polite">
        {example && <span className="unit">Example · {money(cents(price), "CAD")}</span>}
        <strong className="fig fig-xl">{hours(Number(minutes))}</strong>
        <span>of work{perShift > 0n ? <>, about <strong className="fig">{`${tenths / 10n}.${tenths % 10n}`}</strong> shifts</> : ""}</span>
      </div>;
    }
  }
  return <section className="pane time-panel" aria-labelledby="time-heading">
    <details>
    <summary className="pane-head"><h2 id="time-heading">Cost in time</h2>{rate && <InstrumentLabel>{money(rate.net * 60n / rate.minutes, "CAD")} take-home per hour</InstrumentLabel>}</summary>
    <div className="time-body">
      <div className="time-inputs">
        <Field label="Price (CAD)"><input className="time-price" inputMode="decimal" value={typed} onChange={(event) => setPrice(event.target.value.trim())} placeholder="120.00" /></Field>
        <Field label="Work costs per shift" note="Transit, parking, fuel"><input className="time-price" inputMode="decimal" value={commute} onChange={(event) => setCommute(event.target.value.trim())} placeholder="0.00" /></Field>
      </div>
      {result}
      {rate && <p className="form-note">Take-home is estimated net pay after CPP, EI and income tax, across the paycheques in the forecast.</p>}
    </div>
    </details>
  </section>;
}
