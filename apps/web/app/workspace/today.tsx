"use client";

import { useState } from "react";
import { ArrowRight, BriefcaseBusiness, ChevronRight, Clock3, History, TrendingUp, Wallet as WalletIcon } from "lucide-react";
import type { Account, Currency, Entry, Forecast, ForecastEvent, Inbox, Shift, Wallet } from "@/lib/model";
import type { Pending } from "@/lib/offline";
import { cents, dateLabel, dayKey, dayLabel, history, money, monthActivity, proseDates } from "@/lib/money";
import { addDays, beforePayday, daysBetween } from "@/lib/intelligence";
import { Figure, InstrumentLabel, Provenance, Readout, UnitTag } from "../ui/figure";
import { CountingFigure } from "../ui/counting";
import { OrbitTrace } from "../ui/orbit";
import { ChartFrame, type ChartMarker } from "../ui/chart";
import { EmptyState } from "../ui/controls";
import { AccountRows, EntryRows, EventRows, basisNames, eventNames, markOf } from "./figures";
import { Dialog } from "./forms";
import { ChangeLog, causeNames } from "./future";
import { attention, decided } from "./inbox";
import { PaychequeRow, shiftMinutes } from "./work";

type Go = (destination: "inbox" | "future" | "work" | "wallet") => void;
type Drill = { kind: "payday" | "cash" | "changes" | "bills" | "in" | "out" | "net" } | { kind: "event"; event: ForecastEvent };
const hoursLabel = (minutes: number) => `${Math.floor(minutes / 60)}h${minutes % 60 ? ` ${minutes % 60}m` : ""}`;

export function Today({ wallet, currency, forecast, forecastNote, forecastPending, inbox, queue, go, chooseEntry, acknowledge, reconcile, addAccount }: {
  wallet: Wallet; currency: Currency; forecast?: Forecast; forecastNote: string; forecastPending: boolean; inbox?: Inbox; queue: Pending[]; go: Go;
  chooseEntry: (entry: Entry) => void; acknowledge: () => void; reconcile: (account: Account) => void; addAccount: () => void;
}) {
  if (!wallet.accounts.length) return <div className="today"><Setup wallet={wallet} go={go} addAccount={addAccount} /></div>;
  return <Overview wallet={wallet} currency={currency} forecast={forecast} forecastNote={forecastNote} forecastPending={forecastPending} inbox={inbox} queue={queue} go={go}
    chooseEntry={chooseEntry} acknowledge={acknowledge} reconcile={reconcile} />;
}

/** A new wallet's first steps; Today's instrument means little until an account holds a balance. */
function Setup({ wallet, go, addAccount }: { wallet: Wallet; go: Go; addAccount: () => void }) {
  const steps = [
    { title: "Add an account and its balance", detail: "Chequing, savings, cash or a credit card. The opening balance starts your ledger.", done: wallet.accounts.length > 0, action: "Add account", run: addAccount },
    { title: "Add your work", detail: "Your employer, pay rate and pay schedule, so Barya can estimate each paycheque.", done: wallet.plans.employments.length > 0, action: "Open Work", run: () => go("work") },
    { title: "See where your cash is heading", detail: "The forecast combines your balance, paycheques and bills for the weeks ahead.", done: false, action: "Open Future", run: () => go("future") },
  ];
  return <section className="pane setup" aria-labelledby="setup-heading">
    <p className="eyebrow">Welcome to Barya</p>
    <h2 id="setup-heading">Set up your wallet</h2>
    <p className="setup-lede">Three steps connect your money, your work and the time ahead. Nothing is shared with a bank; you enter what Barya needs.</p>
    <ol className="setup-steps">{steps.map((step, index) => <li key={step.title} className={step.done ? "done" : undefined}>
      <span className="setup-index" aria-hidden="true">{step.done ? "✓" : index + 1}</span>
      <div><strong>{step.title}</strong><small>{step.detail}</small></div>
      <button className={index === 0 ? "button button-primary" : "button button-outline"} onClick={step.run}>{step.action}</button>
    </li>)}</ol>
  </section>;
}

function Overview({ wallet, currency, forecast, forecastNote, forecastPending, inbox, queue, go, chooseEntry, acknowledge, reconcile }: {
  wallet: Wallet; currency: Currency; forecast?: Forecast; forecastNote: string; forecastPending: boolean; inbox?: Inbox; queue: Pending[]; go: Go;
  chooseEntry: (entry: Entry) => void; acknowledge: () => void; reconcile: (account: Account) => void;
}) {
  const [drill, setDrill] = useState<Drill>();
  const today = dayKey();
  const cash = history(wallet, currency, 1, today)[0].balance;
  const activity = monthActivity(wallet, currency, today);
  const entries = [...wallet.entries].sort((a, b) => b.date.localeCompare(a.date));
  const month = entries.filter((entry) => entry.currency === currency && entry.date.slice(0, 7) === today.slice(0, 7) && entry.date <= today);
  const window = forecast && beforePayday(forecast);
  const nextPay = forecast?.events.find((event) => event.kind === "paycheck");
  const bills = forecast?.events.filter((event) => event.kind === "obligation" && event.date <= addDays(today, 14)) ?? [];
  const owed = bills.reduce((total, event) => total - cents(event.amount), 0n);
  const findings = decided(inbox, queue).filter((finding) => finding.status === "open").slice(0, 4);
  const count = attention(inbox, queue);
  const jobs = new Map(wallet.plans.employments.map((job) => [job.id, job]));
  const shifts = wallet.plans.shifts.filter((shift) => shift.date >= today && shift.date <= addDays(today, 13));
  const comparison = forecast?.comparison;
  const changed = comparison && cents(comparison.endingChange);
  const upcoming = forecast?.events.filter((event) => event.date <= addDays(today, 14)) ?? [];
  // When nothing lowers cash before payday, the low point is today's cash; show when instead of repeating it.
  const lowIsCash = !!window && window.lowest === cash;
  const show = (event: ForecastEvent) => {
    const entry = event.kind === "scheduled" ? wallet.entries.find(({ id }) => id === event.sourceId) : undefined;
    if (entry) { setDrill(undefined); chooseEntry(entry); } else setDrill({ kind: "event", event });
  };

  return <div className="today">
    <section className="instrument" aria-labelledby="payday-heading">
      <div className="instrument-main orbital-field">
        <span className="aurora" aria-hidden="true" /><span className="grain" aria-hidden="true" /><OrbitTrace />
        <h2 id="payday-heading" className="instrument-label">Available before payday <UnitTag tone="estimated">Est</UnitTag></h2>
        {window ? <>
          <button className="instrument-figure" onClick={() => setDrill({ kind: "payday" })} aria-describedby="payday-sentence">
            <CountingFigure value={window.lowest} currency={currency} size="hero" entrance tone={window.lowest < 0n ? "negative" : undefined} /><ChevronRight size={24} strokeWidth={1.5} aria-hidden="true" />
          </button>
          <p className="instrument-sentence" id="payday-sentence">{window.lowest < 0n ? "Cash is projected to fall below zero" : "is the most you can spend"} before {window.payday
            ? <>your next paycheque on <strong>{dayLabel(window.payday.date)}</strong></>
            : <>the end of the {forecast!.points.length}-day forecast</>}{window.lowest < 0n ? "." : " without going below zero."}</p>
          <PaydayBand forecast={forecast!} through={window.through} lowest={window.lowest} lowestDate={window.lowestDate} />
          {comparison && <button className="text-button since-button" onClick={() => setDrill({ kind: "changes" })}>
            <Figure value={changed!} currency={currency} signed tone="auto" /><span className="inst">since your last review</span></button>}
          <details className="lead-method">
            <summary>How this is calculated</summary>
            <p>Barya takes the lowest projected balance from today through {window.payday ? "payday, counting bills due that day before the pay arrives" : "the forecast horizon"}. It includes posted cash, planned bills and estimated pay. Enter spending in the ledger to include it.</p>
          <Readout className="instrument-facts" items={[
            { key: "horizon", label: "Horizon", value: <span className="mono">{daysBetween(today, window.through)} days · {dayLabel(window.through)}</span> },
            { key: "basis", label: "Basis", value: <span className="basis-line"><UnitTag tone="confirmed">Posted</UnitTag><UnitTag tone="estimated">Est</UnitTag><UnitTag tone="planned">Plan</UnitTag></span> },
            { key: "since", label: "Since reviewed", value: comparison ? <button className="text-button since-button" onClick={() => setDrill({ kind: "changes" })}>
              <Figure value={changed!} currency={currency} signed tone="auto" /><span className="inst">{comparison.causes.length} {comparison.causes.length === 1 ? "change" : "changes"}</span></button> : <span className="inst">No change</span> },
            { key: "source", label: "Source", value: <Provenance items={[["Ledger version", <span key="v" className="mono">v{forecast!.walletVersion}</span>], ["Calculation", <span key="c" className="mono">{forecast!.calculationVersion}</span>], ["Anchor", dayLabel(forecast!.anchorDate)]]} label={`Ledger v${forecast!.walletVersion}`} /> },
          ]} />
          </details>
        </> : <div className={forecastPending ? "forecast-loading" : undefined}>
          <p className="instrument-sentence" role="status">{forecastNote}</p>
          {forecastPending && <div aria-hidden="true" className="forecast-skeleton">
            <span /><span /><span />
          </div>}
        </div>}
      </div>
      <dl className="instrument-side">
        <div><dt>{lowIsCash ? "Low point" : "Cash today"}</dt><dd><button className="readout-button" onClick={() => setDrill({ kind: lowIsCash ? "payday" : "cash" })}>
          {lowIsCash ? <span className="fig fig-l">{window!.lowestDate === today ? "Today" : dayLabel(window!.lowestDate)}</span> : <Figure value={cash} currency={currency} size="l" />}<ChevronRight size={14} aria-hidden="true" /></button></dd></div>
        <div><dt>Next paycheque</dt><dd>{nextPay ? <button className="readout-button" onClick={() => setDrill({ kind: "event", event: nextPay })}>
          <Figure value={cents(nextPay.amount)} currency={currency} size="l" signed tone="positive" /><span className="inst">{dayLabel(nextPay.date)}</span></button> : <span className="inst">{forecast ? "None ahead" : "–"}</span>}</dd></div>
        <div><dt>Bills · 14 days</dt><dd><button className="readout-button" onClick={() => setDrill({ kind: "bills" })} disabled={!bills.length}>
          <Figure value={owed} currency={currency} size="l" /><span className="inst">{bills.length} due</span></button></dd></div>
        <div><dt>Inbox</dt><dd><button className="readout-button attention" onClick={() => go("inbox")}>
          <span className="fig fig-l">{inbox ? count : "–"}</span><span className="inst">{count === 1 ? "Decision needs you" : "Decisions need you"}</span></button></dd></div>
      </dl>
    </section>

    <div className="today-deck">
      <section className="pane agenda-pane" aria-labelledby="ahead-heading">
        <header className="pane-head"><h2 id="ahead-heading">Next 14 days</h2><button className="text-button" onClick={() => go("future")}>Forecast <ArrowRight size={14} aria-hidden="true" /></button></header>
        {forecast || shifts.length ? <Agenda events={upcoming} shifts={shifts} jobs={jobs} currency={currency} open={show} /> : <EmptyState>{forecastNote}</EmptyState>}
      </section>

      <div className="today-log">
        <section className="pane briefing" aria-labelledby="briefing-heading">
          <header className="pane-head"><h2 id="briefing-heading">Mission briefing</h2><InstrumentLabel>Sentinel</InstrumentLabel></header>
          <section className="brief-block" aria-labelledby="unusual-heading">
            <header><h3 id="unusual-heading">Unusual</h3><InstrumentLabel>{findings.length ? `${findings.length} open` : ""}</InstrumentLabel></header>
            {findings.length ? <ul className="brief-rows findings">{findings.map((finding) => <li key={finding.fingerprint} className={`severity-${finding.severity}`}>
              <button onClick={() => go("inbox")}><span className="severity-mark" aria-hidden="true" />
                <span>{proseDates(finding.title)}<small>{proseDates(finding.why)}</small></span>
                {finding.impact && <Figure value={cents(finding.impact)} currency="CAD" tone={cents(finding.impact) < 0n ? "negative" : undefined} />}</button>
            </li>)}</ul> : <EmptyState>{inbox ? "Nothing unusual in your ledger or plans." : "Checking your ledger…"}</EmptyState>}
          </section>
          {comparison && <section className="brief-block" aria-labelledby="since-heading">
            <header><h3 id="since-heading"><History size={14} strokeWidth={1.5} aria-hidden="true" /> Since your last visit</h3>
              <button className="text-button" onClick={() => setDrill({ kind: "changes" })}>What changed <ArrowRight size={14} aria-hidden="true" /></button></header>
            <p className="brief-note">Your projected balance on {dayLabel(forecast!.points.at(-1)!.date)} {changed === 0n ? "is unchanged" : changed! > 0n ? `rose by ${money(changed!, currency)}` : `fell by ${money(-changed!, currency)}`} across {comparison.causes.length} {comparison.causes.length === 1 ? "change" : "changes"}.</p>
            <ul className="cause-list">{comparison.causes.slice(0, 4).map((cause) => <li key={cause.version}><span className="unit">v{cause.version}</span><span>{causeNames[cause.kind] ?? cause.kind}</span>{cause.summary && <small>{proseDates(cause.summary)}</small>}</li>)}</ul>
          </section>}
        </section>

        <section className="pane month-pane" aria-labelledby="month-heading">
          <header className="pane-head"><h2 id="month-heading">This month</h2><button className="text-button" onClick={() => go("wallet")}>Ledger <ArrowRight size={14} aria-hidden="true" /></button></header>
          <div className="month-figures">
            {([["in", "Income", activity.inflow], ["out", "Spending", activity.outflow], ["net", "Net movement", activity.inflow - activity.outflow]] as const).map(([kind, label, value]) =>
              <button key={kind} onClick={() => setDrill({ kind })}><span className="inst">{label}</span><Figure value={value} currency={currency} size="m" tone={kind === "in" ? "positive" : undefined} signed={kind === "net"} /></button>)}
          </div>
          <EntryRows entries={entries.slice(0, 4)} accounts={wallet.accounts} choose={chooseEntry} caption="Latest entries" />
          <section className="brief-block" aria-labelledby="accounts-heading">
            <header><h3 id="accounts-heading">Accounts</h3></header>
            <AccountRows accounts={wallet.accounts} reconcile={reconcile} />
          </section>
        </section>
      </div>
    </div>

    <nav className="today-links" aria-label="More from Today">
      <button onClick={() => go("future")}><TrendingUp size={16} strokeWidth={1.5} aria-hidden="true" />Next 14 days and forecast<ArrowRight size={14} aria-hidden="true" /></button>
      <button onClick={() => go("wallet")}><WalletIcon size={16} strokeWidth={1.5} aria-hidden="true" />This month in the ledger<ArrowRight size={14} aria-hidden="true" /></button>
      <button onClick={() => go("work")}><BriefcaseBusiness size={16} strokeWidth={1.5} aria-hidden="true" />Shifts and paycheques<ArrowRight size={14} aria-hidden="true" /></button>
    </nav>

    {drill && <Dialog title={drillTitle(drill)} close={() => setDrill(undefined)}>
      <div className="drill">
        {drill.kind === "payday" && window && <>
          <div className="drill-figure"><Figure value={window.lowest} currency={currency} size="xl" tone={window.lowest < 0n ? "negative" : undefined} /></div>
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

/** The days ahead as one log: paycheques, bills and posted entries with the shifts that earn the pay. */
function Agenda({ events, shifts, jobs, currency, open }: {
  events: ForecastEvent[]; shifts: Shift[]; jobs: Map<string, { name: string }>; currency: Currency; open: (event: ForecastEvent) => void;
}) {
  const days = [...new Set([...events.map(({ date }) => date), ...shifts.map(({ date }) => date)])].sort();
  if (!days.length) return <EmptyState>Nothing is scheduled in the next two weeks.</EmptyState>;
  const today = dayKey();
  return <ol className="agenda-days">{days.map((date) => <li key={date}>
    <time dateTime={date} className="agenda-date"><span>{date === today ? "Today" : dayLabel(date).split(" ")[0]}</span><strong>{Number(date.slice(8))}</strong></time>
    <ul>
      {events.filter((event) => event.date === date).map((event, index) => <li key={`${event.sourceId}-${index}`}>
        <button className="agenda-row" onClick={() => open(event)}>
          <span className={`tl-mark mark-${markOf(event)} basis-${event.basis}`} aria-hidden="true" />
          <span className="tl-body"><strong>{event.description}</strong><small>{eventNames[event.kind]} · <span className={`basis basis-${event.basis}`}>{basisNames[event.basis]}</span></small></span>
          <Figure value={cents(event.amount)} currency={currency} signed tone={cents(event.amount) > 0n ? "positive" : undefined} />
        </button></li>)}
      {shifts.filter((shift) => shift.date === date).map((shift) => <li key={shift.id} className="agenda-shift">
        <Clock3 size={14} strokeWidth={1.5} aria-hidden="true" />
        <span className="tl-body"><strong>{jobs.get(shift.employmentId)?.name ?? "Shift"}</strong><small className="mono">{shift.start}–{shift.end}{shift.breakMinutes ? ` · ${shift.breakMinutes} min break` : ""}</small></span>
        <span className="mono">{hoursLabel(shiftMinutes(shift))}</span>
      </li>)}
    </ul>
  </li>)}</ol>;
}

/** From now to payday only: the projection as a compact band with its low point marked. */
function PaydayBand({ forecast, through, lowest, lowestDate }: { forecast: Forecast; through: string; lowest: bigint; lowestDate: string }) {
  const currency = forecast.currency;
  const points = [{ date: forecast.anchorDate, balance: forecast.openingBalance }, ...forecast.points.filter(({ date }) => date <= addDays(through, 1))];
  const dates = points.map(({ date }) => date);
  const values = points.map(({ balance }) => cents(balance));
  const positions = new Map(dates.map((date, i) => [date, i]));
  const markers: ChartMarker[] = forecast.events.flatMap((event) => positions.has(event.date) ? [{ index: positions.get(event.date)!, mark: markOf(event), basis: event.basis }] : []);
  const low = Math.max(0, dates.indexOf(lowestDate));
  const [cursor, setCursor] = useState<number>();
  const index = Math.min(cursor ?? low, dates.length - 1);
  const eventNote = (i: number) => forecast.events.filter((event) => event.date === dates[i]).map((event) => event.description).join(" · ") || "No scheduled changes";
  return <div className="payday-band">
    <ChartFrame label="Cash until payday" dates={dates} currency={currency} index={index} onIndex={setCursor} today={0} height={132} compactHeight={120}
      crosshair={cursor !== undefined} markers={markers}
      annotation={{ index: low, value: lowest, label: `Low ${money(lowest, currency).replace(/\.\d\d$/, "")} · ${low === 0 ? "today" : dayLabel(lowestDate)}` }}
      series={[{ id: "projected", label: "Projected cash", values, line: "dashed" }]}
      tooltipNote={eventNote}
      valueText={(i) => `${dateLabel(dates[i])}, ${money(values[i], currency)}, projected. ${eventNote(i)}`} />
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
    <button className="text-button" onClick={() => go("work")}>Open {job.name} in Work <ArrowRight size={14} aria-hidden="true" /></button>
  </>;
  return <div className="entry-detail">
    <div className="entry-figure"><InstrumentLabel>{dateLabel(event.date)}</InstrumentLabel><Figure value={cents(event.amount)} currency={currency} size="xl" signed /></div>
    <dl className="facts">
      <div><dt>Date</dt><dd>{dateLabel(event.date)}</dd></div>
      {bill && <><div><dt>Bill</dt><dd>{bill.name}</dd></div><div><dt>Repeats</dt><dd>{bill.cadence === "monthly" ? "Monthly" : bill.cadence === "biweekly" ? "Every two weeks" : "Weekly"}{bill.endsOn ? ` until ${dateLabel(bill.endsOn)}` : ""}</dd></div>
        <div><dt>Paid from</dt><dd>{wallet.accounts.find(({ id }) => id === bill.accountId)?.name ?? "Account"}</dd></div></>}
      <div><dt>Basis</dt><dd>{event.basis === "planned" ? "Planned record" : event.basis === "estimated" ? "Estimate" : event.basis === "confirmed" ? "Posted entry" : "Hypothetical"}</dd></div>
    </dl>
    {bill && <div className="form-actions"><button className="button button-outline" onClick={() => go("future")}>Manage bills <ArrowRight size={16} aria-hidden="true" /></button></div>}
  </div>;
}
