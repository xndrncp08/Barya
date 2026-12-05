"use client";

import { useState } from "react";
import { ArrowRight, CircleAlert, History, Plus, Trash2 } from "lucide-react";
import type { Account, Currency, Draft, Forecast, Obligation, Wallet } from "@/lib/model";
import { cents, dateLabel, dayKey, history, money } from "@/lib/money";
import { earlierProjection } from "@/lib/intelligence";
import { Figure, InstrumentLabel, UnitTag } from "../ui/figure";
import { ChartFrame, ChartLegend, type ChartMarker } from "../ui/chart";
import { EmptyState, IconButton, SegmentedControl, Skeleton } from "../ui/controls";
import { Dialog } from "./forms";
import { EventRows, markOf } from "./figures";

type Submit = (draft: Draft) => Promise<void>;
export const causeNames: Record<string, string> = {
  account: "Account added", expense: "Expense", income: "Income", transfer: "Transfer", reverse: "Reversal",
  employment: "Job updated", shift: "Shifts changed", obligation: "Bill updated", retire: "Removed",
};
const history30 = 30;

export function ForecastView({ forecast, wallet, currency, loading, offline, horizon, setHorizon, acknowledge, obligations, accounts, submit }: {
  forecast?: Forecast; wallet: Wallet; currency: Currency; loading: boolean; offline: boolean; horizon: number; setHorizon: (days: number) => void;
  acknowledge: () => void; obligations: Obligation[]; accounts: Account[]; submit: Submit;
}) {
  const [adding, setAdding] = useState(false);
  if (!forecast || forecast.currency !== currency) {
    return <section className="pane opening" aria-labelledby="forecast-wait"><h2 id="forecast-wait">{offline ? "Forecast needs a connection" : "Projecting your cash"}</h2>
      <p>{offline ? "Forecasts are calculated by Barya’s server so every device shows the same result. Your saved ledger is still available." : loading ? "Combining posted entries, estimated paycheques and bills…" : "The forecast is unavailable right now."}</p>
      {!offline && loading && <Skeleton lines={4} label="Projecting" />}</section>;
  }
  const lowest = cents(forecast.lowestBalance);
  const paying = accounts.filter((account) => account.currency === currency);
  const end = forecast.points.at(-1)!.date;
  return <div className="flight-deck">
    <section className="deck-head" aria-labelledby="forecast-heading">
      <div className="deck-primary">
        <h2 id="forecast-heading" className="instrument-label">Projected cash on {dateLabel(end)}</h2>
        <Figure value={cents(forecast.endingBalance)} currency={currency} size="xl" tone={cents(forecast.endingBalance) < 0n ? "negative" : undefined} />
      </div>
      <dl className="readout deck-readout">
        <div><dt>Today</dt><dd><Figure value={cents(forecast.openingBalance)} currency={currency} /></dd></div>
        <div><dt>Lowest point</dt><dd><Figure value={lowest} currency={currency} tone={lowest < 0n ? "negative" : undefined} /></dd></div>
        <div><dt>First shortfall</dt><dd>{forecast.firstShortfall ? <span className="negative mono">{dateLabel(forecast.firstShortfall, true)}</span> : <span className="mono">None</span>}</dd></div>
        <div><dt>Events</dt><dd className="mono">{forecast.events.length}</dd></div>
      </dl>
      <SegmentedControl label="Forecast horizon" value={horizon} onChange={setHorizon} options={[30, 60, 120].map((days) => ({ value: days, label: `${days}D` }))} />
    </section>

    {forecast.firstShortfall && <p className="notice notice-negative" role="alert"><CircleAlert size={16} strokeWidth={1.5} aria-hidden="true" /> Cash is projected to fall below zero on {dateLabel(forecast.firstShortfall)}.</p>}

    <ForecastChart forecast={forecast} wallet={wallet} />

    {forecast.comparison && <ChangeLog forecast={forecast} acknowledge={acknowledge} />}

    <div className="deck-columns">
      <section className="pane" aria-labelledby="ahead-heading">
        <header className="pane-head"><h2 id="ahead-heading">Ahead</h2><InstrumentLabel>{forecast.events.length} events</InstrumentLabel></header>
        <EventRows events={forecast.events} currency={currency} empty="Nothing is scheduled yet. Add shifts in Work or a recurring bill here." />
      </section>
      <section className="pane" aria-labelledby="bills-heading">
        <header className="pane-head"><h2 id="bills-heading">Bills</h2><IconButton label="Add a recurring bill" icon={Plus} onClick={() => setAdding(true)} disabled={!paying.length} /></header>
        <BillList obligations={obligations} accounts={accounts} submit={submit} />
      </section>
    </div>

    <details className="assumptions">
      <summary>How this forecast is calculated</summary>
      <ul>{forecast.assumptions.map((line) => <li key={line}>{line}</li>)}</ul>
      <p className="form-note mono">Ledger v{forecast.walletVersion} · {forecast.calculationVersion}. The same version always produces the same forecast.</p>
    </details>

    {adding && <Dialog title="Add a recurring bill" close={() => setAdding(false)}>
      <BillForm accounts={paying} submit={async (draft) => { await submit(draft); setAdding(false); }} />
    </Dialog>}
  </div>;
}

/** Posted cash for the last 30 days, the projection, and the reviewed projection when it differs. */
function ForecastChart({ forecast, wallet }: { forecast: Forecast; wallet: Wallet }) {
  const currency = forecast.currency;
  const posted = history(wallet, currency, history30 + 1, forecast.anchorDate);
  const dates = [...posted.map(({ date }) => date), ...forecast.points.map(({ date }) => date)];
  const gap = forecast.points.map(() => undefined);
  const postedValues = [...posted.map(({ balance }) => balance), ...gap];
  const projected = [...posted.map((_, i) => i === history30 ? cents(forecast.openingBalance) : undefined), ...forecast.points.map(({ balance }) => cents(balance))];
  const earlier = forecast.comparison ? [...posted.slice(1).map(() => undefined), ...earlierProjection(forecast).map(({ balance }) => balance)] : undefined;
  const positions = new Map(dates.map((date, i) => [date, i]));
  const markers: ChartMarker[] = forecast.events.flatMap((event) => positions.has(event.date) ? [{ index: positions.get(event.date)!, mark: markOf(event), basis: event.basis }] : []);
  const [cursor, setCursor] = useState(history30);
  const index = Math.min(cursor, dates.length - 1);
  const value = postedValues[index] ?? projected[index] ?? 0n;
  const events = forecast.events.filter((event) => event.date === dates[index]);
  const offset = index - history30;
  return <section className="pane trajectory" aria-labelledby="trajectory-heading">
    <header className="pane-head"><h2 id="trajectory-heading">Trajectory</h2><InstrumentLabel>Drag, or focus and use ← →; T returns to today</InstrumentLabel></header>
    <div className="chart-readout">
      <InstrumentLabel>{offset === 0 ? "Today" : offset < 0 ? `${-offset} days ago` : `In ${offset} days`} · {dateLabel(dates[index])}</InstrumentLabel>
      <Figure value={value} currency={currency} size="m" tone={value < 0n ? "negative" : undefined} />
      <UnitTag tone={offset <= 0 ? "confirmed" : "estimated"}>{offset <= 0 ? "Posted" : "Projected"}</UnitTag>
      {earlier?.[index] !== undefined && offset > 0 && <span className="inst">Reviewed forecast <Figure value={earlier[index]!} currency={currency} /></span>}
      <span className="readout-events">{events.length ? events.map((event) => `${event.description} ${cents(event.amount) > 0n ? "+" : ""}${money(cents(event.amount), currency)}`).join(" · ") : "No scheduled changes"}</span>
    </div>
    <ChartFrame label="Projected cash" dates={dates} currency={currency} index={index} onIndex={setCursor} today={history30} height={300} compactHeight={200} markers={markers}
      series={[
        ...(earlier ? [{ id: "earlier", label: "Reviewed forecast", values: earlier, line: "dashed" as const, tone: "muted" as const, dash: "1 4" }] : []),
        { id: "posted", label: "Posted cash", values: postedValues, line: "solid" },
        { id: "projected", label: "Projected cash", values: projected, line: "dashed" },
      ]}
      valueText={(i) => `${dateLabel(dates[i])}, ${money(postedValues[i] ?? projected[i] ?? 0n, currency)}`} />
    <ChartLegend predicted={!!earlier} />
  </section>;
}

/**
 * What changed since the reviewed forecast, as a waterfall: the earlier ending balance, each event whose
 * amount changed, and the current ending balance. The source mutations follow, each with its version.
 */
export function ChangeLog({ forecast, acknowledge }: { forecast: Forecast; acknowledge: () => void }) {
  const comparison = forecast.comparison!;
  const change = cents(comparison.endingChange);
  const currency = forecast.currency;
  const end = dateLabel(forecast.points.at(-1)!.date);
  const verb = change === 0n ? "is unchanged" : change > 0n ? `rose by ${money(change, currency)}` : `fell by ${money(-change, currency)}`;
  const current = cents(forecast.endingBalance);
  const previous = current - change;
  const opening = cents(comparison.openingChange);
  const steps = [
    ...(opening !== 0n ? [{ key: "opening", label: "Posted activity", detail: "Today’s cash", change: opening }] : []),
    ...comparison.changes.map((item) => ({ key: `${item.kind}-${item.date}-${item.description}`, label: item.description, detail: `${dateLabel(item.date, true)} · ${money(cents(item.before), currency)} → ${money(cents(item.after), currency)}`, change: cents(item.change) })),
  ];
  let running = previous;
  const bars = steps.map((step) => { const from = running; running += step.change; return { ...step, from, to: running }; });
  const values = [previous, current, ...bars.flatMap(({ from, to }) => [from, to])];
  const low = values.reduce((a, b) => a < b ? a : b);
  const high = values.reduce((a, b) => a > b ? a : b);
  const span = high - low || 1n;
  const at = (value: bigint) => Number((value - low) * 10_000n / span) / 100;
  const bar = (from: bigint, to: bigint) => ({ left: `${at(from < to ? from : to)}%`, width: `${Math.max(0.6, Math.abs(at(to) - at(from)))}%` });
  return <section className="pane change-log" aria-labelledby="change-heading">
    <header className="pane-head"><h2 id="change-heading"><History size={16} strokeWidth={1.5} aria-hidden="true" /> What changed</h2>
      <button className="button button-outline" onClick={acknowledge}>Mark reviewed</button></header>
    <p className="change-summary">Since ledger version {comparison.fromVersion}, your projected balance on {end} {verb}.</p>
    <ol className="waterfall">
      <li className="wf-total"><span className="wf-label">Reviewed forecast<small className="mono">v{comparison.fromVersion}</small></span>
        <span className="wf-track" aria-hidden="true"><span className="wf-bar" style={bar(low < 0n ? 0n : low, previous)} /></span><Figure value={previous} currency={currency} /></li>
      {bars.map((step) => <li key={step.key} className={step.change < 0n ? "wf-down" : "wf-up"}>
        <span className="wf-label">{step.label}<small className="mono">{step.detail}</small></span>
        <span className="wf-track" aria-hidden="true"><span className="wf-bar" style={bar(step.from, step.to)} /></span>
        <Figure value={step.change} currency={currency} signed tone={step.change < 0n ? "negative" : "positive"} /></li>)}
      <li className="wf-total"><span className="wf-label">Current forecast<small className="mono">v{forecast.walletVersion}</small></span>
        <span className="wf-track" aria-hidden="true"><span className="wf-bar" style={bar(low < 0n ? 0n : low, current)} /></span><Figure value={current} currency={currency} /></li>
    </ol>
    <h3 className="inst">Source records</h3>
    <ul className="cause-list">{comparison.causes.map((cause) => <li key={cause.version}><span className="unit">v{cause.version}</span><span>{causeNames[cause.kind] ?? cause.kind}</span>{cause.summary && <strong>{cause.summary}</strong>}</li>)}</ul>
  </section>;
}

function BillList({ obligations, accounts, submit }: { obligations: Obligation[]; accounts: Account[]; submit: Submit }) {
  const [removing, setRemoving] = useState<string>();
  if (!obligations.length) return <EmptyState>Add rent, phone or subscriptions so the forecast includes them.</EmptyState>;
  const names = new Map(accounts.map((account) => [account.id, account]));
  return <ul className="bill-list">{obligations.map((bill) => {
    const account = names.get(bill.accountId);
    return <li key={bill.id}>
      <div><strong>{bill.name}</strong><small>{bill.cadence === "monthly" ? "Monthly" : bill.cadence === "biweekly" ? "Every two weeks" : "Weekly"} from {dateLabel(bill.firstDue, true)} · {account?.name ?? "Account"}</small></div>
      {account ? <Figure value={cents(bill.amount)} currency={account.currency} /> : <span className="fig">{bill.amount}</span>}
      {removing === bill.id ? <button className="text-button danger" onClick={() => void submit({ kind: "retire", retire: { kind: "obligation", id: bill.id } })}>Confirm</button> :
        <IconButton label={`Remove ${bill.name}`} icon={Trash2} onClick={() => setRemoving(bill.id)} />}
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
    <button className="button button-primary">Add bill <ArrowRight size={16} aria-hidden="true" /></button>
  </form>;
}
