"use client";

import { useState, type ReactNode } from "react";
import { ArrowRight, BriefcaseBusiness, CalendarPlus, Clock3, Trash2, Upload } from "lucide-react";
import type { Account, Draft, Employment, Forecast, ForecastEvent, Plans, Shift } from "@/lib/model";
import { cents, dateLabel, dayKey, money } from "@/lib/money";
import { readCalendar, shiftIdentity, type CalendarShift } from "@/lib/ics";
import { Dialog } from "./forms";

type Submit = (draft: Draft) => Promise<void>;
type Paycheck = NonNullable<ForecastEvent["paycheck"]>;

const frequencies: Record<Employment["frequency"], string> = { weekly: "Weekly", biweekly: "Every two weeks", semimonthly: "Twice a month", monthly: "Monthly" };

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
  const [dialog, setDialog] = useState<"employment" | "shift" | "import">();
  const job = plans.employments[0];
  const deposit = accounts.filter((account) => account.currency === "CAD" && account.kind !== "credit");
  const paycheques = (forecast?.events ?? []).filter((event) => event.kind === "paycheck" && event.sourceId === job?.id);

  if (!job) return <section className="panel work-empty">
    <BriefcaseBusiness size={26} aria-hidden="true" />
    <h2>Connect your work to your money</h2>
    <p>Add your hourly job once. Barya estimates each paycheque from your shifts using published CRA rules, then carries it into your cash forecast.</p>
    {deposit.length ? <EmploymentForm accounts={deposit} submit={submit} /> : <p className="form-note">Add a CAD chequing, savings or cash account first. Pay is deposited there.</p>}
  </section>;

  const today = dayKey();
  const shifts = plans.shifts.filter((shift) => shift.employmentId === job.id);
  const upcoming = shifts.filter((shift) => shift.date >= today);
  const past = shifts.filter((shift) => shift.date < today).reverse().slice(0, 12);
  return <div className="work-layout">
    <section className="work-job">
      <div>
        <p className="eyebrow">Employment</p>
        <h2>{job.name}</h2>
        <p className="muted">{money(cents(currentRate(job)), "CAD")}{job.payType === "salary" ? "/yr" : "/h"} · {frequencies[job.frequency]} · paid {job.payDelayDays} days after each period · Alberta</p>
      </div>
      <div className="work-actions">
        <button className="button button-outline" onClick={() => setDialog("import")}><Upload size={16} /> Import calendar</button>
        <button className="button button-primary" onClick={() => setDialog("shift")}><CalendarPlus size={16} /> Add shift</button>
        <button className="text-button" onClick={() => setDialog("employment")}>Edit job</button>
      </div>
    </section>

    <section className="panel paycheque-panel">
      <header className="panel-header"><h2>Next paycheques</h2><span className="muted">Estimates</span></header>
      {loading && !forecast ? <p className="empty" role="status">Calculating from your shifts…</p> :
        !forecast ? <p className="empty">Connect to Barya to estimate paycheques. The calculation runs on the server so every device agrees.</p> :
        paycheques.length ? <ol className="paycheque-list">{paycheques.map((event) => <PaychequeRow key={event.paycheck!.periodEnd} event={event} />)}</ol> :
        <p className="empty">No paycheques fall in the forecast window yet. Add shifts in a current pay period.</p>}
    </section>

    <section className="panel shift-panel">
      <header className="panel-header"><h2>Shifts</h2><span className="muted">{upcoming.length} upcoming</span></header>
      <ShiftList shifts={upcoming} empty="No upcoming shifts. Add one or import your work calendar." submit={submit} />
      {past.length > 0 && <details className="past-shifts"><summary>Recent shifts</summary><ShiftList shifts={past} submit={submit} /></details>}
    </section>

    <CostInTime events={paycheques} />

    {dialog === "employment" && <Dialog title="Edit job" close={() => setDialog(undefined)}>
      <EmploymentForm accounts={deposit} current={job} submit={async (draft) => { await submit(draft); setDialog(undefined); }} />
    </Dialog>}
    {dialog === "shift" && <Dialog title="Add shift" close={() => setDialog(undefined)}>
      <ShiftForm job={job} submit={async (draft) => { await submit(draft); setDialog(undefined); }} />
    </Dialog>}
    {dialog === "import" && <Dialog title="Import work calendar" close={() => setDialog(undefined)}>
      <CalendarImport job={job} submit={async (draft) => { await submit(draft); }} done={() => setDialog(undefined)} />
    </Dialog>}
  </div>;
}

function PaychequeRow({ event }: { event: ForecastEvent }) {
  const pay = event.paycheck as Paycheck;
  const rows: [string, string][] = [
    ["Gross", pay.gross], ["CPP", pay.cpp], ["CPP2", pay.cpp2], ["EI", pay.ei],
    ["Federal tax", pay.federalTax], ["Alberta tax", pay.provincialTax],
  ];
  return <li>
    <details>
      <summary>
        <span><strong>{dateLabel(pay.payDate)}</strong><small>{dateLabel(pay.periodStart, true)} – {dateLabel(pay.periodEnd, true)} · {hours(pay.regularMinutes + pay.overtimeMinutes)}{pay.overtimeMinutes > 0 ? ` incl. ${hours(pay.overtimeMinutes)} overtime` : ""}</small></span>
        <strong className="figure positive">{money(cents(pay.net), "CAD")}</strong>
      </summary>
      <dl className="paycheque-breakdown">
        {rows.map(([label, value], index) => <div key={label}><dt>{label}</dt><dd className="figure">{index ? "−" : ""}{money(cents(value), "CAD")}</dd></div>)}
        {cents(pay.vacationPay) > 0n && <div><dt>Includes vacation pay</dt><dd className="figure">{money(cents(pay.vacationPay), "CAD")}</dd></div>}
        <div className="total"><dt>Estimated net</dt><dd className="figure">{money(cents(pay.net), "CAD")}</dd></div>
      </dl>
      <p className="form-note">{pay.rules === "unsupported" ? "No published payroll rules cover this pay date yet, so deductions are not estimated." : `Rules ${pay.rules}, claim code 1. Your employer's statement is authoritative.`}</p>
    </details>
  </li>;
}

function ShiftList({ shifts, empty, submit }: { shifts: Shift[]; empty?: string; submit: Submit }) {
  const [removing, setRemoving] = useState<string>();
  if (!shifts.length) return empty ? <p className="empty">{empty}</p> : null;
  return <ul className="shift-list">{shifts.map((shift) => <li key={shift.id}>
    <time dateTime={shift.date}><span>{new Intl.DateTimeFormat("en-CA", { weekday: "short", timeZone: "UTC" }).format(new Date(`${shift.date}T12:00:00Z`))}</span>{dateLabel(shift.date, true)}</time>
    <div><strong className="figure">{shift.start}–{shift.end}</strong><small>{hours(shiftMinutes(shift))} paid{shift.breakMinutes ? ` · ${shift.breakMinutes} min break` : ""}{shift.source !== "manual" ? " · imported" : ""}</small></div>
    {removing === shift.id ?
      <button className="text-button danger" onClick={() => void submit({ kind: "retire", retire: { kind: "shift", id: shift.id } }).then(() => setRemoving(undefined))}>Confirm remove</button> :
      <button className="icon-button" aria-label={`Remove shift on ${dateLabel(shift.date)}`} onClick={() => setRemoving(shift.id)}><Trash2 size={16} /></button>}
  </li>)}</ul>;
}

function Field({ label, children, note }: { label: string; children: ReactNode; note?: string }) {
  return <label>{label}{children}{note && <small className="muted">{note}</small>}</label>;
}

function EmploymentForm({ accounts, current, submit }: { accounts: Account[]; current?: Employment; submit: Submit }) {
  const [error, setError] = useState("");
  return <form className="stack-form" onSubmit={async (event) => {
    event.preventDefault();
    const data = Object.fromEntries(new FormData(event.currentTarget)) as Record<string, string>;
    setError("");
    if (!/^\d{1,5}(\.\d{1,2})?$/.test(data.rate) || cents(data.rate) <= 0n) return setError("Enter your hourly rate, for example 21.50.");
    if (!/^\d{1,2}(\.\d{1,2})?$/.test(data.vacation || "0")) return setError("Enter vacation pay as a percentage, for example 4.");
    try {
      await submit({ kind: "employment", employment: {
        ...current, id: current?.id ?? crypto.randomUUID(), name: data.name.trim(), accountId: data.accountId, payType: "hourly",
        rates: [...(current?.rates ?? []).slice(0, -1), { from: current?.rates?.at(-1)?.from ?? "2000-01-01", amount: data.rate }],
        frequency: data.frequency as Employment["frequency"], periodEnd: data.periodEnd, payDelayDays: Number(data.delay),
        payDateRule: current?.payDateRule ?? "exact",
        vacation: Number(data.vacation || 0) > 0 ? { treatment: "per_cheque", percent: data.vacation } : { treatment: "none", percent: "0" },
        province: "AB", timezone: current?.timezone ?? "America/Edmonton",
      } });
    } catch (failure) { setError(failure instanceof Error ? failure.message : "Barya could not save this job."); }
  }}>
    <Field label="Employer"><input name="name" required maxLength={80} defaultValue={current?.name} placeholder="e.g. Riverside Grocery" /></Field>
    <div className="field-grid">
      <Field label="Hourly rate (CAD)"><input name="rate" inputMode="decimal" required defaultValue={current && currentRate(current)} placeholder="0.00" /></Field>
      <Field label="Paid into"><select name="accountId" defaultValue={current?.accountId}>{accounts.map((account) => <option key={account.id} value={account.id}>{account.name}</option>)}</select></Field>
      <Field label="Pay frequency"><select name="frequency" defaultValue={current?.frequency ?? "biweekly"}>{Object.entries(frequencies).map(([value, label]) => <option key={value} value={value}>{label}</option>)}</select></Field>
      <Field label="A recent period ended on" note="Any past pay period end date"><input name="periodEnd" type="date" required defaultValue={current?.periodEnd} /></Field>
      <Field label="Days until payday" note="From period end to deposit"><input name="delay" type="number" min={0} max={31} required defaultValue={current?.payDelayDays ?? 6} /></Field>
      <Field label="Vacation pay %" note="Paid on each cheque, if any"><input name="vacation" inputMode="decimal" defaultValue={current?.vacation?.treatment === "per_cheque" ? current.vacation.percent : ""} placeholder="0" /></Field>
    </div>
    <p className="form-note">Estimates use Alberta and federal rules with the basic personal amounts (TD1 claim code 1).</p>
    {error && <p className="field-error" role="alert">{error}</p>}
    <button className="button button-primary">{current ? "Save job" : "Add job"} <ArrowRight size={17} /></button>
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

function CostInTime({ events }: { events: ForecastEvent[] }) {
  const [price, setPrice] = useState("");
  const [commute, setCommute] = useState("");
  const rate = earningRate(events);
  const valid = /^\d{1,9}(\.\d{1,2})?$/.test(price) && cents(price) > 0n;
  const commuteValid = commute === "" || /^\d{1,5}(\.\d{1,2})?$/.test(commute);
  let result: ReactNode = <p className="muted">Enter a price to see what it costs in working time.</p>;
  if (!rate) result = <p className="muted">Add shifts in an upcoming pay period to measure purchases in working time.</p>;
  else if (valid && commuteValid) {
    const net = rate.net - (commute ? cents(commute) * rate.shifts : 0n);
    if (net <= 0n) result = <p className="field-error">Work costs exceed estimated net pay for these shifts.</p>;
    else {
      const minutes = (cents(price) * rate.minutes + net - 1n) / net;
      const perShift = rate.shifts > 0n ? rate.minutes / rate.shifts : 0n;
      const tenths = perShift > 0n ? (minutes * 10n + perShift / 2n) / perShift : 0n;
      result = <div className="time-cost" aria-live="polite">
        <strong className="figure">{hours(Number(minutes))}</strong>
        <span>of work{perShift > 0n ? `, about ${tenths / 10n}.${tenths % 10n} shifts` : ""}</span>
      </div>;
    }
  }
  return <section className="panel time-panel">
    <header className="panel-header"><h2>Cost in time</h2></header>
    <div className="stack-form">
      {rate && <p className="form-note">Your estimated take-home is {money(rate.net * 60n / rate.minutes, "CAD")} per hour worked, after CPP, EI and income tax.</p>}
      <div className="field-grid">
        <Field label="Price (CAD)"><input inputMode="decimal" value={price} onChange={(event) => setPrice(event.target.value.trim())} placeholder="e.g. 249.99" /></Field>
        <Field label="Work costs per shift" note="Transit, parking, fuel"><input inputMode="decimal" value={commute} onChange={(event) => setCommute(event.target.value.trim())} placeholder="0.00" /></Field>
      </div>
      {result}
    </div>
  </section>;
}
