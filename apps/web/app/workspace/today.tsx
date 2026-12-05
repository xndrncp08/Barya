"use client";

import { useState } from "react";
import { ArrowRight, BriefcaseBusiness, History, Inbox as InboxIcon } from "lucide-react";
import type { Account, Currency, Entry, Forecast, ForecastEvent, Inbox, Wallet } from "@/lib/model";
import type { Pending } from "@/lib/offline";
import { cents, dateLabel, dayKey, history, money, monthActivity } from "@/lib/money";
import { addDays, beforePayday } from "@/lib/intelligence";
import { AccountRows, BalanceHistory, EntryRows, EventRows } from "./figures";
import { Dialog } from "./forms";
import { ChangeLog } from "./future";
import { attention, decided } from "./inbox";
import { PaychequeRow, shiftMinutes } from "./work";

type Go = (destination: "inbox" | "future" | "work" | "wallet") => void;
type Drill = { kind: "payday" | "cash" | "changes" | "bills" | "in" | "out" | "net" } | { kind: "event"; event: ForecastEvent };
const weekday = (date: string) => new Intl.DateTimeFormat("en-CA", { weekday: "short", timeZone: "UTC" }).format(new Date(`${date}T12:00:00Z`));
const hoursLabel = (minutes: number) => `${Math.floor(minutes / 60)}h${minutes % 60 ? ` ${minutes % 60}m` : ""}`;

export function Today({ wallet, currency, forecast, forecastNote, inbox, queue, go, chooseEntry, acknowledge, reconcile }: {
  wallet: Wallet; currency: Currency; forecast?: Forecast; forecastNote: string; inbox?: Inbox; queue: Pending[]; go: Go;
  chooseEntry: (entry: Entry) => void; acknowledge: () => void; reconcile: (account: Account) => void;
}) {
  const [drill, setDrill] = useState<Drill>();
  const today = dayKey();
  const cash = history(wallet, currency, 1, today)[0].balance;
  const activity = monthActivity(wallet, currency, today);
  const entries = [...wallet.entries].sort((a, b) => b.date.localeCompare(a.date));
  const month = entries.filter((entry) => entry.currency === currency && entry.date.slice(0, 7) === today.slice(0, 7) && entry.date <= today);
  const window = forecast && beforePayday(forecast);
  const paycheques = forecast?.events.filter((event) => event.kind === "paycheck").slice(0, 3) ?? [];
  const bills = forecast?.events.filter((event) => event.kind === "obligation" && event.date <= addDays(today, 14)) ?? [];
  const owed = bills.reduce((total, event) => total - cents(event.amount), 0n);
  const findings = decided(inbox, queue).filter((finding) => finding.status === "open").slice(0, 3);
  const count = attention(inbox, queue);
  const jobs = new Map(wallet.plans.employments.map((job) => [job.id, job]));
  const week = wallet.plans.shifts.filter((shift) => shift.date >= today && shift.date <= addDays(today, 6))
    .sort((a, b) => `${a.date}${a.start}`.localeCompare(`${b.date}${b.start}`));
  const worked = week.reduce((total, shift) => total + shiftMinutes(shift), 0);
  const comparison = forecast?.comparison;
  const changed = comparison && cents(comparison.endingChange);
  const show = (event: ForecastEvent) => {
    const entry = event.kind === "scheduled" ? wallet.entries.find(({ id }) => id === event.sourceId) : undefined;
    if (entry) { setDrill(undefined); chooseEntry(entry); } else setDrill({ kind: "event", event });
  };

  return <div className="briefing">
    <section className="brief-hero" aria-labelledby="payday-heading">
      <div className="brief-lead">
        <h2 id="payday-heading" className="brief-kicker"><span className="hero-dot" /> Before payday <span className="estimate-tag">Estimate</span></h2>
        {window ? <>
          <button className="lead-figure" onClick={() => setDrill({ kind: "payday" })} aria-describedby="payday-sentence">
            <span className={`figure ${window.lowest < 0n ? "short" : ""}`}>{money(window.lowest, currency)}</span><ArrowRight size={22} aria-hidden="true" />
          </button>
          <p className="lead-sentence" id="payday-sentence">{window.lowest < 0n ? "Cash is projected to fall below zero" : "is the most you can spend"} before {window.payday
            ? <>your next paycheque on <strong>{weekday(window.payday.date)}, {dateLabel(window.payday.date, true)}</strong></>
            : <>the end of the {forecast!.points.length}-day forecast</>}{window.lowest < 0n ? "." : " without going below zero."}</p>
          <p className="lead-method">Method: the lowest projected balance from today through {window.payday ? "payday, counting bills due that day before the pay arrives" : "the forecast horizon"}. Posted cash, planned bills and estimated pay; spending you haven’t recorded isn’t included.</p>
        </> : <p className="lead-sentence">{forecastNote}</p>}
      </div>
      <div className="brief-cash">
        <button className="cash-figure" onClick={() => setDrill({ kind: "cash" })}><span>Cash today</span><strong className="figure">{money(cash, currency)}</strong></button>
        <BalanceHistory wallet={wallet} currency={currency} />
      </div>
    </section>

    {comparison && <section className="since" aria-labelledby="since-heading">
      <History size={18} aria-hidden="true" />
      <div><h2 id="since-heading">Since your last visit</h2>
        <p>Your projected balance on {dateLabel(forecast!.points.at(-1)!.date, true)} {changed === 0n ? "is unchanged" : changed! > 0n ? `rose by ${money(changed!, currency)}` : `fell by ${money(-changed!, currency)}`} across {comparison.causes.length} {comparison.causes.length === 1 ? "change" : "changes"}.</p></div>
      <button className="text-button" onClick={() => setDrill({ kind: "changes" })}>See what changed <ArrowRight size={16} /></button>
    </section>}

    <div className="brief-columns">
      <div className="brief-main">
        <section className="brief-section" aria-labelledby="income-heading">
          <header><h2 id="income-heading">Coming in</h2><span>Estimated paycheques</span></header>
          {paycheques.length ? <ul className="brief-rows">{paycheques.map((event) => <li key={`${event.sourceId}-${event.date}`}>
            <button onClick={() => setDrill({ kind: "event", event })}><time dateTime={event.date}>{weekday(event.date)} <strong>{dateLabel(event.date, true)}</strong></time>
              <span>{jobs.get(event.sourceId)?.name ?? event.description}<small>{event.paycheck ? `${hoursLabel(event.paycheck.regularMinutes + event.paycheck.overtimeMinutes)} worked` : "Estimate"}</small></span>
              <strong className="figure positive">+{money(cents(event.amount), currency)}</strong></button>
          </li>)}</ul> : <p className="brief-empty">{forecast ? <>No paycheques in the forecast. <button className="inline-link" onClick={() => go("work")}>Add shifts in Work</button></> : forecastNote}</p>}
        </section>

        <section className="brief-section" aria-labelledby="bills-heading">
          <header><h2 id="bills-heading">Going out</h2><button className="text-button" onClick={() => setDrill({ kind: "bills" })} disabled={!bills.length}>
            <span className="figure">{money(owed, currency)}</span> in 14 days</button></header>
          {bills.length ? <ul className="brief-rows">{bills.map((event) => <li key={`${event.sourceId}-${event.date}`}>
            <button onClick={() => setDrill({ kind: "event", event })}><time dateTime={event.date}>{weekday(event.date)} <strong>{dateLabel(event.date, true)}</strong></time>
              <span>{event.description}<small>Planned bill</small></span>
              <strong className="figure">{money(cents(event.amount), currency)}</strong></button>
          </li>)}</ul> : <p className="brief-empty">{forecast ? "No bills are due in the next two weeks." : forecastNote}</p>}
        </section>

        <section className="brief-section" aria-labelledby="unusual-heading">
          <header><h2 id="unusual-heading">Unusual</h2><span>Sentinel findings</span></header>
          {findings.length ? <ul className="brief-rows findings">{findings.map((finding) => <li key={finding.fingerprint} className={`severity-${finding.severity}`}>
            <button onClick={() => go("inbox")}><span className="severity-mark" aria-hidden="true" />
              <span>{finding.title}<small>{finding.why}</small></span>
              {finding.impact && <strong className={`figure ${cents(finding.impact) < 0n ? "negative" : ""}`}>{money(cents(finding.impact), "CAD")}</strong>}</button>
          </li>)}</ul> : <p className="brief-empty">{inbox ? "Nothing unusual in your ledger or plans." : "Checking your ledger…"}</p>}
        </section>

        <section className="brief-section" aria-labelledby="month-heading">
          <header><h2 id="month-heading">This month</h2><button className="text-button" onClick={() => go("wallet")}>Ledger <ArrowRight size={15} /></button></header>
          <div className="month-figures">
            {([["in", "Income", activity.inflow], ["out", "Spending", activity.outflow], ["net", "Net movement", activity.inflow - activity.outflow]] as const).map(([kind, label, value]) =>
              <button key={kind} onClick={() => setDrill({ kind })}><span>{label}</span><strong className={`figure ${kind === "in" ? "positive" : ""}`}>{money(value, currency)}</strong></button>)}
          </div>
          <EntryRows entries={entries.slice(0, 5)} accounts={wallet.accounts} choose={chooseEntry} />
        </section>
      </div>

      <aside className="brief-side">
        <button className="attention" onClick={() => go("inbox")}>
          <span className="attention-count figure">{inbox ? count : "–"}</span>
          <span><strong>{count === 1 ? "Decision needs you" : "Decisions need you"}</strong><small>Findings, paycheques to confirm and sync conflicts</small></span>
          <InboxIcon size={18} aria-hidden="true" />
        </button>
        <section className="brief-section" aria-labelledby="schedule-heading">
          <header><h2 id="schedule-heading">Work this week</h2><span className="figure">{week.length ? hoursLabel(worked) : ""}</span></header>
          {week.length ? <ol className="agenda">{week.map((shift) => <li key={shift.id}>
            <time dateTime={shift.date}><span>{weekday(shift.date)}</span><strong>{shift.date.slice(8)}</strong></time>
            <span>{jobs.get(shift.employmentId)?.name ?? "Shift"}<small className="figure">{shift.start}–{shift.end}{shift.breakMinutes ? ` · ${shift.breakMinutes} min break` : ""}</small></span>
          </li>)}</ol> : <p className="brief-empty">No shifts in the next seven days.</p>}
          <button className="text-button" onClick={() => go("work")}><BriefcaseBusiness size={15} /> Open Work</button>
        </section>
        <section className="brief-section" aria-labelledby="accounts-heading">
          <header><h2 id="accounts-heading">Accounts</h2></header>
          <AccountRows accounts={wallet.accounts} reconcile={reconcile} />
        </section>
      </aside>
    </div>

    {drill && <Dialog title={drillTitle(drill)} close={() => setDrill(undefined)}>
      <div className="drill">
        {drill.kind === "payday" && window && <>
          <p className="drill-figure figure">{money(window.lowest, currency)}</p>
          <p className="form-note">Lowest projected cash on {dateLabel(window.lowestDate)}{window.payday ? `, before the ${dateLabel(window.payday.date)} paycheque of ${money(window.paydays.reduce((total, event) => total + cents(event.amount), 0n), currency)}` : ""}. Opening cash {money(cents(forecast!.openingBalance), currency)} on {dateLabel(forecast!.anchorDate)} from ledger version {forecast!.walletVersion}.</p>
          <h3>Until payday</h3>
          <EventRows events={window.events} currency={currency} open={show} />
          {window.paydays.length > 0 && <><h3>Then</h3><EventRows events={window.paydays} currency={currency} open={show} /></>}
        </>}
        {drill.kind === "cash" && <>
          <p className="form-note">Cash, chequing and savings in {currency}, from posted ledger entries through today.</p>
          <AccountRows accounts={wallet.accounts.filter((account) => account.currency === currency && account.kind !== "credit")} />
          <h3>Latest entries</h3>
          <EntryRows entries={entries.filter((entry) => entry.currency === currency).slice(0, 8)} accounts={wallet.accounts} choose={(entry) => { setDrill(undefined); chooseEntry(entry); }} />
        </>}
        {(drill.kind === "in" || drill.kind === "out" || drill.kind === "net") && <EntryRows accounts={wallet.accounts} choose={(entry) => { setDrill(undefined); chooseEntry(entry); }}
          entries={month.filter((entry) => drill.kind === "net" || entry.kind === (drill.kind === "in" ? "income" : "expense"))} />}
        {drill.kind === "bills" && <EventRows events={bills} currency={currency} open={show} />}
        {drill.kind === "changes" && forecast?.comparison && <ChangeLog forecast={forecast} acknowledge={() => { acknowledge(); setDrill(undefined); }} />}
        {drill.kind === "event" && <EventDetail event={drill.event} wallet={wallet} currency={currency} go={go} />}
      </div>
    </Dialog>}
  </div>;
}

function drillTitle(drill: Drill) {
  if (drill.kind === "event") return drill.event.kind === "paycheck" ? "Paycheque estimate" : drill.event.description;
  return { payday: "Before payday", cash: "Cash today", changes: "What changed", bills: "Bills in 14 days", in: "Income this month", out: "Spending this month", net: "This month’s entries" }[drill.kind];
}

export function EventDetail({ event, wallet, currency, go }: { event: ForecastEvent; wallet: Wallet; currency: Currency; go: (destination: "future" | "work") => void }) {
  const job = wallet.plans.employments.find(({ id }) => id === event.sourceId);
  const bill = wallet.plans.obligations.find(({ id }) => id === event.sourceId);
  if (event.paycheck && job) return <>
    <ol className="paycheque-list drill-paycheque"><PaychequeRow pay={event.paycheck} job={job} open /></ol>
    <button className="text-button" onClick={() => go("work")}>Open {job.name} in Work <ArrowRight size={15} /></button>
  </>;
  return <div className="entry-detail">
    <span className="figure">{money(cents(event.amount), currency)}</span>
    <dl>
      <div><dt>Date</dt><dd>{dateLabel(event.date)}</dd></div>
      {bill && <><div><dt>Bill</dt><dd>{bill.name}</dd></div><div><dt>Repeats</dt><dd>{bill.cadence === "monthly" ? "Monthly" : bill.cadence === "biweekly" ? "Every two weeks" : "Weekly"}{bill.endsOn ? ` until ${dateLabel(bill.endsOn)}` : ""}</dd></div>
        <div><dt>Paid from</dt><dd>{wallet.accounts.find(({ id }) => id === bill.accountId)?.name ?? "Account"}</dd></div></>}
      <div><dt>Basis</dt><dd>{event.basis === "planned" ? "Planned record" : event.basis === "estimated" ? "Estimate" : event.basis === "confirmed" ? "Posted entry" : "Hypothetical"}</dd></div>
    </dl>
    {bill && <button className="button button-outline" onClick={() => go("future")}>Manage bills <ArrowRight size={16} /></button>}
  </div>;
}
