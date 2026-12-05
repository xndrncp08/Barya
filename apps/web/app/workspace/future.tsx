"use client";

import { useState } from "react";
import { ArrowRight, CircleAlert, History, Plus, Trash2 } from "lucide-react";
import type { Account, Currency, Draft, Forecast, ForecastEvent, Obligation } from "@/lib/model";
import { cents, dateLabel, dayKey, money } from "@/lib/money";
import { Dialog } from "./forms";

type Submit = (draft: Draft) => Promise<void>;
const basisNames: Record<ForecastEvent["basis"], string> = { confirmed: "Posted", estimated: "Estimate", planned: "Planned", hypothetical: "What-if" };
const causeNames: Record<string, string> = {
  account: "Account added", expense: "Expense", income: "Income", transfer: "Transfer", reverse: "Reversal",
  employment: "Job updated", shift: "Shifts changed", obligation: "Bill updated", retire: "Removed",
};

export function ForecastView({ forecast, currency, loading, offline, horizon, setHorizon, acknowledge, obligations, accounts, submit }: {
  forecast?: Forecast; currency: Currency; loading: boolean; offline: boolean; horizon: number; setHorizon: (days: number) => void;
  acknowledge: () => void; obligations: Obligation[]; accounts: Account[]; submit: Submit;
}) {
  const [adding, setAdding] = useState(false);
  if (!forecast || forecast.currency !== currency) {
    return <section className="panel loading-panel"><h2>{offline ? "Forecast needs a connection" : "Projecting your cash"}</h2>
      <p>{offline ? "Forecasts are calculated by Barya’s server so every device shows the same result. Your saved ledger is still available." : loading ? "Combining posted entries, estimated paycheques and bills…" : "The forecast is unavailable right now."}</p></section>;
  }
  const lowest = cents(forecast.lowestBalance);
  const paying = accounts.filter((account) => account.currency === currency);
  return <div className="future-layout">
    <section className="forecast-hero" aria-labelledby="forecast-heading">
      <div className="forecast-figures">
        <div><h2 id="forecast-heading">Projected cash on {dateLabel(forecast.points.at(-1)!.date)}</h2>
          <p className="balance-value figure">{money(cents(forecast.endingBalance), currency)}</p></div>
        <dl>
          <div><dt>Today</dt><dd className="figure">{money(cents(forecast.openingBalance), currency)}</dd></div>
          <div><dt>Lowest point</dt><dd className={`figure ${lowest < 0n ? "negative" : ""}`}>{money(lowest, currency)}</dd></div>
        </dl>
        <div className="period-toggle" aria-label="Forecast horizon">{[30, 60, 120].map((days) =>
          <button key={days} aria-pressed={horizon === days} onClick={() => setHorizon(days)}>{days}D</button>)}</div>
      </div>
      <ForecastChart forecast={forecast} />
      {forecast.firstShortfall && <p className="shortfall-banner" role="alert"><CircleAlert size={17} /> Cash is projected to fall below zero on {dateLabel(forecast.firstShortfall)}.</p>}
    </section>

    {forecast.comparison && <ChangeLog forecast={forecast} acknowledge={acknowledge} />}

    <section className="panel timeline-panel">
      <header className="panel-header"><h2>Ahead</h2><span className="muted">{forecast.events.length} events</span></header>
      {forecast.events.length ? <ol className="event-timeline">{forecast.events.map((event, index) => <li key={`${event.sourceId}-${event.date}-${index}`} className={`event-${event.kind}`}>
        <time dateTime={event.date}>{dateLabel(event.date, true)}</time>
        <span className="event-copy"><strong>{event.description}</strong><small className={`basis basis-${event.basis}`}>{basisNames[event.basis]}</small></span>
        <strong className={`figure ${cents(event.amount) > 0n ? "positive" : ""}`}>{cents(event.amount) > 0n ? "+" : ""}{money(cents(event.amount), currency)}</strong>
      </li>)}</ol> : <p className="empty">Nothing is scheduled yet. Add shifts in Work or a recurring bill here.</p>}
    </section>

    <section className="panel bills-panel">
      <header className="panel-header"><h2>Bills</h2><button className="icon-button" aria-label="Add a recurring bill" onClick={() => setAdding(true)} disabled={!paying.length}><Plus size={19} /></button></header>
      <BillList obligations={obligations} accounts={accounts} submit={submit} />
    </section>

    <details className="assumptions">
      <summary>How this forecast is calculated</summary>
      <ul>{forecast.assumptions.map((line) => <li key={line}>{line}</li>)}</ul>
      <p className="form-note">Ledger version {forecast.walletVersion} · {forecast.calculationVersion}. The same version always produces the same forecast.</p>
    </details>

    {adding && <Dialog title="Add a recurring bill" close={() => setAdding(false)}>
      <BillForm accounts={paying} submit={async (draft) => { await submit(draft); setAdding(false); }} />
    </Dialog>}
  </div>;
}

function ForecastChart({ forecast }: { forecast: Forecast }) {
  const points = [{ date: forecast.anchorDate, balance: forecast.openingBalance }, ...forecast.points];
  const [index, setIndex] = useState(0);
  const active = Math.min(index, points.length - 1);
  const values = points.map(({ balance }) => cents(balance));
  const min = values.reduce((a, b) => a < b ? a : b, 0n);
  const max = values.reduce((a, b) => a > b ? a : b);
  const range = max - min || 1n;
  const width = 640;
  const height = 210;
  const x = (i: number) => 8 + i * (width - 16) / (points.length - 1);
  const y = (value: bigint) => height - 28 - Number((value - min) * 10_000n / range) / 10_000 * (height - 50);
  const line = values.map((value, i) => `${i ? "L" : "M"}${x(i)},${y(value)}`).join(" ");
  const byDate = new Map<string, ForecastEvent[]>();
  for (const event of forecast.events) byDate.set(event.date, [...(byDate.get(event.date) ?? []), event]);
  const selected = points[active];
  const todays = byDate.get(selected.date) ?? [];
  const currency = forecast.currency;
  return <div className="forecast-chart">
    <div className="chart-canvas">
      <svg viewBox={`0 0 ${width} ${height}`} preserveAspectRatio="none" role="img"
        aria-label={`Projected cash from ${money(values[0], currency)} today to ${money(values.at(-1)!, currency)} on ${dateLabel(selected.date)}`}>
        {min < 0n && <path className="zero-line" d={`M0,${y(0n)} H${width}`} />}
        <path className="chart-area" d={`${line} L${x(points.length - 1)},${height - 18} H${x(0)} Z`} />
        <path className="chart-path" d={line} />
        {points.map((point, i) => byDate.has(point.date) && byDate.get(point.date)!.map((event, j) =>
          <circle key={`${i}-${j}`} cx={x(i)} cy={height - 10 - j * 7} r={3} className={`event-mark mark-${event.kind}${cents(event.amount) < 0n ? " outflow" : ""}`} />))}
        <path className="chart-cursor" d={`M${x(active)},0 V${height - 18}`} />
        <circle cx={x(active)} cy={y(values[active])} r={4.5} className="chart-dot" />
      </svg>
      <input className="chart-scrub" type="range" min={0} max={points.length - 1} value={active}
        onChange={(event) => setIndex(Number(event.target.value))} aria-label="Explore projected cash by date"
        aria-valuetext={`${dateLabel(selected.date)}, ${money(values[active], currency)}`} />
    </div>
    <output className="forecast-readout">
      <span>{active === 0 ? "Today" : dateLabel(selected.date)}</span>
      <strong className="figure">{money(values[active], currency)}</strong>
      <span className="readout-events">{todays.length ? todays.map((event) => `${event.description} ${cents(event.amount) > 0n ? "+" : ""}${money(cents(event.amount), currency)}`).join(" · ") : "No scheduled changes"}</span>
    </output>
  </div>;
}

function ChangeLog({ forecast, acknowledge }: { forecast: Forecast; acknowledge: () => void }) {
  const comparison = forecast.comparison!;
  const change = cents(comparison.endingChange);
  const currency = forecast.currency;
  const end = dateLabel(forecast.points.at(-1)!.date);
  const verb = change === 0n ? "is unchanged" : change > 0n ? `rose by ${money(change, currency)}` : `fell by ${money(-change, currency)}`;
  return <section className="panel change-log" aria-labelledby="change-heading">
    <header className="panel-header"><h2 id="change-heading"><History size={20} aria-hidden="true" /> What changed</h2>
      <button className="text-button" onClick={acknowledge}>Mark reviewed</button></header>
    <p className="change-summary">Since ledger version {comparison.fromVersion}, your projected balance on {end} {verb}.</p>
    {comparison.changes.length > 0 && <table className="change-table">
      <thead><tr><th scope="col">Event</th><th scope="col">Before</th><th scope="col">Now</th><th scope="col">Effect</th></tr></thead>
      <tbody>{comparison.changes.map((item) => <tr key={`${item.kind}-${item.date}-${item.description}`}>
        <th scope="row">{item.description}<small>{dateLabel(item.date, true)}</small></th>
        <td className="figure">{money(cents(item.before), currency)}</td><td className="figure">{money(cents(item.after), currency)}</td>
        <td className={`figure ${cents(item.change) < 0n ? "negative" : "positive"}`}>{cents(item.change) > 0n ? "+" : ""}{money(cents(item.change), currency)}</td>
      </tr>)}</tbody></table>}
    {cents(comparison.openingChange) !== 0n && <p className="form-note">Posted activity changed today’s cash by {money(cents(comparison.openingChange), currency)}.</p>}
    <h3>Caused by</h3>
    <ul className="cause-list">{comparison.causes.map((cause) => <li key={cause.version}><span>{causeNames[cause.kind] ?? cause.kind}</span>{cause.summary && <strong>{cause.summary}</strong>}<small>v{cause.version}</small></li>)}</ul>
  </section>;
}

function BillList({ obligations, accounts, submit }: { obligations: Obligation[]; accounts: Account[]; submit: Submit }) {
  const [removing, setRemoving] = useState<string>();
  if (!obligations.length) return <p className="empty">Add rent, phone or subscriptions so the forecast includes them.</p>;
  const names = new Map(accounts.map((account) => [account.id, account]));
  return <ul className="bill-list">{obligations.map((bill) => {
    const account = names.get(bill.accountId);
    return <li key={bill.id}>
      <div><strong>{bill.name}</strong><small>{bill.cadence === "monthly" ? "Monthly" : bill.cadence === "biweekly" ? "Every two weeks" : "Weekly"} from {dateLabel(bill.firstDue, true)} · {account?.name ?? "Account"}</small></div>
      <strong className="figure">{account ? money(cents(bill.amount), account.currency) : bill.amount}</strong>
      {removing === bill.id ? <button className="text-button danger" onClick={() => void submit({ kind: "retire", retire: { kind: "obligation", id: bill.id } })}>Confirm</button> :
        <button className="icon-button" aria-label={`Remove ${bill.name}`} onClick={() => setRemoving(bill.id)}><Trash2 size={16} /></button>}
    </li>;
  })}</ul>;
}

function BillForm({ accounts, submit }: { accounts: Account[]; submit: Submit }) {
  const [error, setError] = useState("");
  return <form className="stack-form" onSubmit={async (event) => {
    event.preventDefault();
    const data = Object.fromEntries(new FormData(event.currentTarget)) as Record<string, string>;
    if (!/^\d{1,12}(\.\d{1,2})?$/.test(data.amount) || cents(data.amount) <= 0n) return setError("Enter a positive amount with up to two decimal places.");
    try {
      await submit({ kind: "obligation", obligation: { id: crypto.randomUUID(), name: data.name.trim(), accountId: data.accountId,
        amount: data.amount, cadence: data.cadence as Obligation["cadence"], firstDue: data.firstDue } });
    } catch (failure) { setError(failure instanceof Error ? failure.message : "Barya could not save this bill."); }
  }}>
    <label>Name<input name="name" required maxLength={80} placeholder="e.g. Phone plan" /></label>
    <div className="field-grid">
      <label>Amount<input name="amount" inputMode="decimal" required placeholder="0.00" /></label>
      <label>Paid from<select name="accountId">{accounts.map((account) => <option key={account.id} value={account.id}>{account.name}</option>)}</select></label>
      <label>Repeats<select name="cadence" defaultValue="monthly"><option value="monthly">Monthly</option><option value="biweekly">Every two weeks</option><option value="weekly">Weekly</option></select></label>
      <label>Next due<input name="firstDue" type="date" required defaultValue={dayKey()} /></label>
    </div>
    <p className="form-note">Bills are plans, not ledger entries. Record the actual payment when it happens.</p>
    {error && <p className="field-error" role="alert">{error}</p>}
    <button className="button button-primary">Add bill <ArrowRight size={17} /></button>
  </form>;
}
