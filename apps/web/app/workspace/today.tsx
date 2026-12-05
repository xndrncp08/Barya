"use client";

import { useMemo, useState } from "react";
import { ArrowRight, BriefcaseBusiness, ChevronRight, History } from "lucide-react";
import type { Account, Currency, Entry, Forecast, ForecastEvent, Inbox, Wallet } from "@/lib/model";
import type { Pending } from "@/lib/offline";
import { cents, dateLabel, dayKey, history, money, monthActivity } from "@/lib/money";
import { addDays, beforePayday, daysBetween } from "@/lib/intelligence";
import { Figure, InstrumentLabel, Readout, UnitTag } from "../ui/figure";
import { CountingFigure } from "../ui/counting";
import { ChartFrame, ChartLegend, type ChartMarker } from "../ui/chart";
import { EmptyState } from "../ui/controls";
import { AccountRows, EntryRows, EventRows, markOf } from "./figures";
import { Dialog } from "./forms";
import { ChangeLog, causeNames } from "./future";
import { attention, decided } from "./inbox";
import { PaychequeRow, shiftMinutes } from "./work";

type Go = (destination: "inbox" | "future" | "work" | "wallet") => void;
type Drill = { kind: "payday" | "cash" | "changes" | "bills" | "in" | "out" | "net" } | { kind: "event"; event: ForecastEvent };
const weekday = (date: string) => new Intl.DateTimeFormat("en-CA", { weekday: "short", timeZone: "UTC" }).format(new Date(`${date}T12:00:00Z`));
const hoursLabel = (minutes: number) => `${Math.floor(minutes / 60)}h${minutes % 60 ? ` ${minutes % 60}m` : ""}`;
const past = 30;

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
  const upcoming = forecast?.events.filter((event) => event.date <= addDays(today, 14)) ?? [];
  const show = (event: ForecastEvent) => {
    const entry = event.kind === "scheduled" ? wallet.entries.find(({ id }) => id === event.sourceId) : undefined;
    if (entry) { setDrill(undefined); chooseEntry(entry); } else setDrill({ kind: "event", event });
  };

  return <div className="today">
    <section className="instrument" aria-labelledby="payday-heading">
      <div className="instrument-main">
        <h2 id="payday-heading" className="instrument-label">Available before payday <UnitTag tone="estimated">EST</UnitTag></h2>
        {window ? <>
          <button className="instrument-figure" onClick={() => setDrill({ kind: "payday" })} aria-describedby="payday-sentence">
            <CountingFigure value={window.lowest} currency={currency} size="hero" tone={window.lowest < 0n ? "negative" : undefined} /><ChevronRight size={24} strokeWidth={1.5} aria-hidden="true" />
          </button>
          <p className="instrument-sentence" id="payday-sentence">{window.lowest < 0n ? "Cash is projected to fall below zero" : "is the most you can spend"} before {window.payday
            ? <>your next paycheque on <strong>{weekday(window.payday.date)}, {dateLabel(window.payday.date, true)}</strong></>
            : <>the end of the {forecast!.points.length}-day forecast</>}{window.lowest < 0n ? "." : " without going below zero."}</p>
          <Readout className="instrument-facts" items={[
            { key: "horizon", label: "Horizon", value: <span className="mono">{window.payday ? `${daysBetween(today, window.through)} days · ${dateLabel(window.through, true)}` : `${forecast!.points.length} days`}</span> },
            { key: "basis", label: "Basis", value: <span className="basis-line"><UnitTag tone="confirmed">Posted</UnitTag><UnitTag tone="estimated">Est</UnitTag><UnitTag tone="planned">Plan</UnitTag></span> },
            { key: "since", label: "Since reviewed", value: comparison ? <button className="text-button since-button" onClick={() => setDrill({ kind: "changes" })}>
              <Figure value={changed!} currency={currency} signed tone="auto" /><span className="inst">{comparison.causes.length} {comparison.causes.length === 1 ? "change" : "changes"}</span></button> : <span className="inst">No change</span> },
            { key: "source", label: "Provenance", value: <span className="mono">v{forecast!.walletVersion} · {forecast!.calculationVersion}</span> },
          ]} />
          <p className="lead-method">Method: the lowest projected balance from today through {window.payday ? "payday, counting bills due that day before the pay arrives" : "the forecast horizon"}. Posted cash, planned bills and estimated pay; spending you haven’t recorded isn’t included.</p>
        </> : <p className="instrument-sentence" role="status">{forecastNote}</p>}
      </div>
      <dl className="instrument-side">
        <div><dt>Cash today</dt><dd><button className="readout-button" onClick={() => setDrill({ kind: "cash" })}><Figure value={cash} currency={currency} size="l" /><ChevronRight size={14} aria-hidden="true" /></button></dd></div>
        <div><dt>Next paycheque</dt><dd>{paycheques[0] ? <button className="readout-button" onClick={() => setDrill({ kind: "event", event: paycheques[0] })}>
          <Figure value={cents(paycheques[0].amount)} currency={currency} size="l" signed tone="positive" /><span className="inst">{weekday(paycheques[0].date)} {dateLabel(paycheques[0].date, true)}</span></button> : <span className="inst">{forecast ? "None ahead" : "–"}</span>}</dd></div>
        <div><dt>Bills · 14 days</dt><dd><button className="readout-button" onClick={() => setDrill({ kind: "bills" })} disabled={!bills.length}>
          <Figure value={owed} currency={currency} size="l" /><span className="inst">{bills.length} due</span></button></dd></div>
        <div><dt>Inbox</dt><dd><button className="readout-button attention" onClick={() => go("inbox")}>
          <span className="fig fig-l">{inbox ? count : "–"}</span><span className="inst">{count === 1 ? "Decision needs you" : "Decisions need you"}</span></button></dd></div>
      </dl>
    </section>

    <Trajectory wallet={wallet} currency={currency} forecast={forecast} today={today} />

    <div className="today-grid">
      <section className="pane briefing" aria-labelledby="briefing-heading">
        <header className="pane-head"><h2 id="briefing-heading">Mission briefing</h2><InstrumentLabel>{forecast ? `Ledger v${forecast.walletVersion}` : "Waiting for the forecast"}</InstrumentLabel></header>

        <section className="brief-block" aria-labelledby="income-heading">
          <header><h3 id="income-heading">Coming in</h3><InstrumentLabel>Estimated paycheques</InstrumentLabel></header>
          {paycheques.length ? <ul className="brief-rows">{paycheques.map((event) => <li key={`${event.sourceId}-${event.date}`}>
            <button onClick={() => setDrill({ kind: "event", event })}><time dateTime={event.date}>{weekday(event.date)} {dateLabel(event.date, true)}</time>
              <span>{jobs.get(event.sourceId)?.name ?? event.description}<small>{event.paycheck ? `${hoursLabel(event.paycheck.regularMinutes + event.paycheck.overtimeMinutes)} worked · ${event.paycheck.rules}` : "Estimate"}</small></span>
              <Figure value={cents(event.amount)} currency={currency} signed tone="positive" /></button>
          </li>)}</ul> : <EmptyState>{forecast ? <>No paycheques in the forecast. <button className="inline-link" onClick={() => go("work")}>Add shifts in Work</button></> : forecastNote}</EmptyState>}
        </section>

        <section className="brief-block" aria-labelledby="bills-heading">
          <header><h3 id="bills-heading">Going out</h3><InstrumentLabel>Planned bills · 14 days</InstrumentLabel></header>
          {bills.length ? <ul className="brief-rows">{bills.map((event) => <li key={`${event.sourceId}-${event.date}`}>
            <button onClick={() => setDrill({ kind: "event", event })}><time dateTime={event.date}>{weekday(event.date)} {dateLabel(event.date, true)}</time>
              <span>{event.description}<small>Planned bill</small></span>
              <Figure value={cents(event.amount)} currency={currency} /></button>
          </li>)}</ul> : <EmptyState>{forecast ? "No bills are due in the next two weeks." : forecastNote}</EmptyState>}
        </section>

        <section className="brief-block" aria-labelledby="unusual-heading">
          <header><h3 id="unusual-heading">Unusual</h3><InstrumentLabel>Sentinel findings</InstrumentLabel></header>
          {findings.length ? <ul className="brief-rows findings">{findings.map((finding) => <li key={finding.fingerprint} className={`severity-${finding.severity}`}>
            <button onClick={() => go("inbox")}><span className="severity-mark" aria-hidden="true" />
              <span>{finding.title}<small>{finding.why}</small></span>
              {finding.impact && <Figure value={cents(finding.impact)} currency="CAD" tone={cents(finding.impact) < 0n ? "negative" : undefined} />}</button>
          </li>)}</ul> : <EmptyState>{inbox ? "Nothing unusual in your ledger or plans." : "Checking your ledger…"}</EmptyState>}
        </section>

        {comparison && <section className="brief-block" aria-labelledby="since-heading">
          <header><h3 id="since-heading"><History size={14} strokeWidth={1.5} aria-hidden="true" /> Since your last visit</h3>
            <button className="text-button" onClick={() => setDrill({ kind: "changes" })}>See what changed <ArrowRight size={14} aria-hidden="true" /></button></header>
          <p className="brief-note">Your projected balance on {dateLabel(forecast!.points.at(-1)!.date, true)} {changed === 0n ? "is unchanged" : changed! > 0n ? `rose by ${money(changed!, currency)}` : `fell by ${money(-changed!, currency)}`} across {comparison.causes.length} {comparison.causes.length === 1 ? "change" : "changes"}.</p>
          <ul className="cause-list">{comparison.causes.slice(0, 4).map((cause) => <li key={cause.version}><span className="unit">v{cause.version}</span><span>{causeNames[cause.kind] ?? cause.kind}</span>{cause.summary && <small>{cause.summary}</small>}</li>)}</ul>
        </section>}
      </section>

      <section className="pane" aria-labelledby="ahead-heading">
        <header className="pane-head"><h2 id="ahead-heading">Next 14 days</h2><button className="text-button" onClick={() => go("future")}>Forecast <ArrowRight size={14} aria-hidden="true" /></button></header>
        {forecast ? <EventRows events={upcoming} currency={currency} open={show} empty="Nothing is scheduled in the next two weeks." /> : <EmptyState>{forecastNote}</EmptyState>}
        <section className="brief-block" aria-labelledby="schedule-heading">
          <header><h3 id="schedule-heading">Work this week</h3><span className="mono">{week.length ? hoursLabel(worked) : ""}</span></header>
          {week.length ? <ol className="agenda">{week.map((shift) => <li key={shift.id}>
            <time dateTime={shift.date}><span>{weekday(shift.date)}</span><strong>{shift.date.slice(8)}</strong></time>
            <span>{jobs.get(shift.employmentId)?.name ?? "Shift"}<small className="mono">{shift.start}–{shift.end}{shift.breakMinutes ? ` · ${shift.breakMinutes} min break` : ""}</small></span>
          </li>)}</ol> : <EmptyState>No shifts in the next seven days.</EmptyState>}
          <button className="text-button" onClick={() => go("work")}><BriefcaseBusiness size={14} strokeWidth={1.5} aria-hidden="true" /> Open Work</button>
        </section>
      </section>

      <section className="pane" aria-labelledby="month-heading">
        <header className="pane-head"><h2 id="month-heading">This month</h2><button className="text-button" onClick={() => go("wallet")}>Ledger <ArrowRight size={14} aria-hidden="true" /></button></header>
        <div className="month-figures">
          {([["in", "Income", activity.inflow], ["out", "Spending", activity.outflow], ["net", "Net movement", activity.inflow - activity.outflow]] as const).map(([kind, label, value]) =>
            <button key={kind} onClick={() => setDrill({ kind })}><span className="inst">{label}</span><Figure value={value} currency={currency} size="m" tone={kind === "in" ? "positive" : undefined} signed={kind === "net"} /></button>)}
        </div>
        <EntryRows entries={entries.slice(0, 5)} accounts={wallet.accounts} choose={chooseEntry} caption="Latest entries" />
        <section className="brief-block" aria-labelledby="accounts-heading">
          <header><h3 id="accounts-heading">Accounts</h3></header>
          <AccountRows accounts={wallet.accounts} reconcile={reconcile} />
        </section>
      </section>
    </div>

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

/** Thirty days of posted cash joined to the projection, with event ticks by basis and a scrubbing readout. */
function Trajectory({ wallet, currency, forecast, today }: { wallet: Wallet; currency: Currency; forecast?: Forecast; today: string }) {
  const posted = useMemo(() => history(wallet, currency, past + 1, today), [currency, today, wallet]);
  const ahead = forecast?.points ?? [];
  const dates = [...posted.map(({ date }) => date), ...ahead.map(({ date }) => date)];
  const postedValues = [...posted.map(({ balance }) => balance), ...ahead.map(() => undefined)];
  const projected = [...posted.map((_, i) => i === past && forecast ? cents(forecast.openingBalance) : undefined), ...ahead.map(({ balance }) => cents(balance))];
  const positions = new Map(dates.map((date, i) => [date, i]));
  const markers: ChartMarker[] = [];
  for (const entry of wallet.entries) {
    const at = positions.get(entry.date);
    if (entry.currency === currency && at !== undefined && at <= past && entry.kind !== "opening") markers.push({ index: at, mark: markOf(entry), basis: "confirmed" });
  }
  for (const event of forecast?.events ?? []) {
    const at = positions.get(event.date);
    if (at !== undefined) markers.push({ index: at, mark: markOf(event), basis: event.basis });
  }
  const [cursor, setCursor] = useState(past);
  const index = Math.min(cursor, dates.length - 1);
  const value = postedValues[index] ?? projected[index] ?? 0n;
  const isPast = index < past;
  const events = forecast?.events.filter((event) => event.date === dates[index]) ?? [];
  const posts = isPast ? wallet.entries.filter((entry) => entry.currency === currency && entry.date === dates[index]) : [];
  const offset = index - past;
  return <section className="pane trajectory" aria-labelledby="trajectory-heading">
    <header className="pane-head">
      <h2 id="trajectory-heading">Trajectory</h2>
      <InstrumentLabel>{past} days posted · {ahead.length} days projected · cash, chequing and savings</InstrumentLabel>
    </header>
    <div className="chart-readout" aria-live="off">
      <InstrumentLabel>{offset === 0 ? "Today" : offset < 0 ? `${-offset} days ago` : `In ${offset} days`} · {dateLabel(dates[index])}</InstrumentLabel>
      <Figure value={value} currency={currency} size="m" tone={value < 0n ? "negative" : undefined} />
      <UnitTag tone={isPast || offset === 0 ? "confirmed" : "estimated"}>{isPast || offset === 0 ? "Posted" : "Projected"}</UnitTag>
      <span className="readout-events">{(isPast ? posts.map((entry) => entry.description) : events.map((event) => event.description)).slice(0, 3).join(" · ") || "No recorded changes"}</span>
    </div>
    <ChartFrame label="Cash trajectory" dates={dates} currency={currency} index={index} onIndex={setCursor} today={past} height={240} compactHeight={180}
      series={[{ id: "posted", label: "Posted cash", values: postedValues, line: "solid" }, { id: "projected", label: "Projected cash", values: projected, line: "dashed", tone: "muted" }]}
      markers={markers} valueText={(i) => `${dateLabel(dates[i])}, ${money(postedValues[i] ?? projected[i] ?? 0n, currency)}, ${i <= past ? "posted" : "projected"}`} />
    <ChartLegend />
  </section>;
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
