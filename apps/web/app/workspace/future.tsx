"use client";

import { useState } from "react";
import { keepPreviousData, useQuery } from "@tanstack/react-query";
import { ArrowRight, CircleAlert, History, Plus, Trash2 } from "lucide-react";
import { api, type Account, type Currency, type Draft, type Forecast, type MultiverseResult, type Obligation, type Wallet } from "@/lib/model";
import { cents, dateLabel, dayKey, dayLabel, history, money, proseDates } from "@/lib/money";
import { daysBetween, earlierProjection, pastForecast } from "@/lib/intelligence";
import { Figure, InstrumentLabel, Provenance, UnitTag } from "../ui/figure";
import { CountingFigure } from "../ui/counting";
import { ChartFrame, ChartLegend, type ChartMarker, type ChartSeries } from "../ui/chart";
import { readLog } from "./queries";
import { EmptyState, IconButton, SegmentedControl, Skeleton } from "../ui/controls";
import { OrbitTrace } from "../ui/orbit";
import { Dialog } from "./forms";
import { EventRows, markOf } from "./figures";

type Submit = (draft: Draft) => Promise<void>;
export const causeNames: Record<string, string> = {
  goal: "Savings goal", account: "Account added", expense: "Expense", income: "Income", transfer: "Transfer", reverse: "Reversal",
  employment: "Job updated", shift: "Shifts changed", obligation: "Bill updated", retire: "Removed",
};

export function ForecastView({ owner, forecast, wallet, currency, loading, offline, horizon, setHorizon, acknowledge, obligations, accounts, submit }: {
  owner: string; forecast?: Forecast; wallet: Wallet; currency: Currency; loading: boolean; offline: boolean; horizon: number; setHorizon: (days: number) => void;
  acknowledge: () => void; obligations: Obligation[]; accounts: Account[]; submit: Submit;
}) {
  const [adding, setAdding] = useState(false);
  const deck = useDeck(owner, wallet, currency, horizon, offline);
  if (!forecast || forecast.currency !== currency) {
    return <section className="pane opening" aria-labelledby="forecast-wait"><h2 id="forecast-wait">{offline ? "Forecast needs a connection" : "Projecting your cash"}</h2>
      <p>{offline ? "Forecasts are calculated by Barya’s server so every device shows the same result. Your saved ledger is still available." : loading ? "Combining posted entries, estimated paycheques and bills…" : "The forecast is unavailable right now."}</p>
      {!offline && loading && <Skeleton lines={4} label="Projecting" />}</section>;
  }
  const lowest = cents(forecast.lowestBalance);
  const paying = accounts.filter((account) => account.currency === currency);
  const year = horizon === 365 ? deck.multiverse : undefined;
  const end = year ? year.baseline.points.at(-1)!.date : forecast.points.at(-1)!.date;
  const ending = year ? cents(year.baseline.metrics.endingBalance) : cents(forecast.endingBalance);
  const yearLow = year ? cents(year.baseline.metrics.lowestBalance) : lowest;
  const shortfall = year ? year.baseline.metrics.firstShortfall : forecast.firstShortfall;
  return <div className="flight-deck">
    <section className="deck-head" aria-labelledby="forecast-heading">
      <span className="grain" aria-hidden="true" /><OrbitTrace />
      <div className="deck-primary">
        <h2 id="forecast-heading" className="instrument-label">Projected cash on {dateLabel(end)}</h2>
        <CountingFigure value={ending} currency={currency} size="hero" entrance tone={ending < 0n ? "negative" : undefined} />
      </div>
      <dl className="readout deck-readout">
        <div><dt>Today</dt><dd><Figure value={cents(forecast.openingBalance)} currency={currency} /></dd></div>
        <div><dt>Lowest point</dt><dd><Figure value={yearLow} currency={currency} tone={yearLow < 0n ? "negative" : undefined} /></dd></div>
        <div><dt>First shortfall</dt><dd>{shortfall ? <span className="negative mono">{dayLabel(shortfall)}</span> : <span className="mono">None</span>}</dd></div>
        <div><dt>Events</dt><dd className="mono">{forecast.events.length}</dd></div>
      </dl>
      <SegmentedControl label="Forecast horizon" value={horizon} onChange={setHorizon} options={[{ value: 30, label: "30D" }, { value: 90, label: "90D" }, { value: 365, label: "1Y" }]} />
    </section>

    {shortfall && <p className="notice notice-negative" role="alert"><CircleAlert size={16} strokeWidth={1.5} aria-hidden="true" /> Cash is projected to fall below zero on {dateLabel(shortfall)}.</p>}

    {currency === "CAD" && <nav className="forecast-tools" aria-label="Explore this forecast">
      <a href="#flight-plan">{shortfall ? "Review shortfall" : "See milestones"} in Flight Plan</a>
      <a href="#gravity">Trace cash in Gravity</a>
      {forecast.comparison && <a href="#black-box">Explain changes in Black Box</a>}
    </nav>}
    <FlightDeck forecast={forecast} wallet={wallet} horizon={horizon} deck={deck} />

    {forecast.comparison && <ChangeLog forecast={forecast} acknowledge={acknowledge} />}

    <div className="deck-columns">
      <section className="pane" aria-labelledby="ahead-heading">
        <header className="pane-head"><h2 id="ahead-heading">Ahead</h2><InstrumentLabel>{forecast.events.length} events{horizon === 365 ? " · first 120 days" : ""}</InstrumentLabel></header>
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
      <Provenance items={[["Ledger version", `v${forecast.walletVersion}`], ["Calculation", forecast.calculationVersion]]} />
      <p className="form-note">The same ledger version always produces the same forecast.</p>
    </details>

    {adding && <Dialog title="Add a recurring bill" close={() => setAdding(false)}>
      <BillForm accounts={paying} submit={async (draft) => { await submit(draft); setAdding(false); }} />
    </Dialog>}
  </div>;
}

/**
 * The flight deck's extra sources: a year from Multiverse's baseline, saved branches to overlay, and the
 * oldest forecast this device recorded a week or more ago, recomputed for forecast-versus-actual.
 */
function useDeck(owner: string, wallet: Wallet, currency: Currency, horizon: number, offline: boolean) {
  const today = dayKey();
  const [branches, setBranches] = useState(true);
  const [actual, setActual] = useState(true);
  const scenarios = wallet.plans.scenarios.filter((scenario) => !scenario.archived).slice(0, 3);
  const ids = branches ? scenarios.map(({ id }) => id) : [];
  const multiverse = useQuery({
    queryKey: ["deck", owner, currency, today, wallet.version, horizon === 365 ? 365 : 120, ids],
    enabled: !offline && (horizon === 365 || ids.length > 0),
    placeholderData: keepPreviousData,
    queryFn: ({ signal }) => api<MultiverseResult>("multiverse/evaluate", { owner, signal, body: { currency, anchorDate: today, days: horizon === 365 ? 365 : 120, scenarioIds: ids } }),
  });
  const [past] = useState(() => pastForecast(readLog(owner, currency), today));
  const earlier = useQuery({
    queryKey: ["deck-past", owner, currency, past, wallet.version],
    enabled: !offline && !!past,
    queryFn: ({ signal }) => api<Forecast>("forecast", { owner, signal, body: {
      currency, anchorDate: past![0], days: Math.min(120, Math.max(7, daysBetween(past![0], today))),
      ...(past![1] < wallet.version ? { compareVersion: past![1] } : {}),
    } }),
  });
  return {
    multiverse: multiverse.data?.currency === currency ? multiverse.data : undefined, scenarios, branches, setBranches,
    past, earlier: earlier.data?.currency === currency ? earlier.data : undefined, actual, setActual,
  };
}

/** Posted history joined to the projection, with the reviewed forecast, earlier forecasts and branches overlaid. */
function FlightDeck({ forecast, wallet, horizon, deck }: { forecast: Forecast; wallet: Wallet; horizon: number; deck: ReturnType<typeof useDeck> }) {
  const currency = forecast.currency;
  const back = horizon === 365 ? 90 : 30;
  const posted = history(wallet, currency, back + 1, forecast.anchorDate);
  const ahead = horizon === 365 && deck.multiverse ? deck.multiverse.baseline.points : forecast.points.slice(0, horizon);
  const dates = [...posted.map(({ date }) => date), ...ahead.map(({ date }) => date)];
  const gap = ahead.map(() => undefined);
  const lead = posted.slice(1).map(() => undefined);
  const postedValues = [...posted.map(({ balance }) => balance), ...gap];
  const projected = [...lead, cents(forecast.openingBalance), ...ahead.map(({ balance }) => cents(balance))];
  const reviewed = forecast.comparison && horizon !== 365 ? [...lead, ...earlierProjection(forecast).slice(0, ahead.length + 1).map(({ balance }) => balance)] : undefined;
  const predictedByDate = new Map((deck.earlier ? earlierProjection(deck.earlier) : []).map(({ date, balance }) => [date, balance]));
  const predicted = deck.actual && predictedByDate.size ? posted.map(({ date }) => predictedByDate.get(date)).concat(gap) : undefined;
  const branchLines = (deck.branches ? deck.multiverse?.branches ?? [] : []).map((branch, i): ChartSeries => {
    const byDate = new Map(branch.points.map(({ date, balance }) => [date, cents(balance)]));
    return { id: branch.id, label: branch.name, line: "dotted", tone: "hypothetical", dash: ["1.5 3", "6 3", "1.5 3 6 3"][i],
      values: [...lead, cents(forecast.openingBalance), ...ahead.map(({ date }) => byDate.get(date))] };
  });
  const positions = new Map(dates.map((date, i) => [date, i]));
  const markers: ChartMarker[] = forecast.events.flatMap((event) => positions.has(event.date) ? [{ index: positions.get(event.date)!, mark: markOf(event), basis: event.basis }] : []);
  const [cursor, setCursor] = useState<number>();
  const index = Math.min(cursor ?? back, dates.length - 1);
  const value = postedValues[index] ?? projected[index] ?? 0n;
  const events = forecast.events.filter((event) => event.date === dates[index]);
  const offset = index - back;
  return <section className="pane trajectory" aria-labelledby="trajectory-heading">
    <header className="pane-head"><h2 id="trajectory-heading">Flight deck</h2>
      <div className="deck-toggles">
        {deck.scenarios.length > 0 && <label className="check"><input type="checkbox" checked={deck.branches} onChange={(event) => deck.setBranches(event.target.checked)} />Branches</label>}
        {deck.past && <label className="check"><input type="checkbox" checked={deck.actual} onChange={(event) => deck.setActual(event.target.checked)} />Forecast vs actual</label>}
      </div></header>
    <div className="chart-readout">
      <InstrumentLabel>{offset === 0 ? "Today" : offset < 0 ? `${-offset} days ago` : `In ${offset} days`} · {dayLabel(dates[index])}</InstrumentLabel>
      <Figure value={value} currency={currency} size="m" tone={value < 0n ? "negative" : undefined} />
      <UnitTag tone={offset <= 0 ? "confirmed" : "estimated"}>{offset <= 0 ? "Posted" : "Projected"}</UnitTag>
      {predicted?.[index] !== undefined && <span className="inst">Forecast then <Figure value={predicted[index]!} currency={currency} /></span>}
      {branchLines.map((line) => line.values[index] !== undefined && offset > 0 && <span key={line.id} className="inst hypothetical">{line.label} <Figure value={line.values[index]!} currency={currency} tone="hypothetical" /></span>)}
      <span className="readout-events">{events.length ? events.map((event) => `${event.description} ${cents(event.amount) > 0n ? "+" : ""}${money(cents(event.amount), currency)}`).join(" · ") : "No scheduled changes"}</span>
    </div>
    <ChartFrame label="Projected cash" dates={dates} currency={currency} index={index} onIndex={setCursor} today={back} height={320} compactHeight={210} markers={markers}
      series={[
        ...(reviewed ? [{ id: "reviewed", label: "Reviewed forecast", values: reviewed, line: "dashed" as const, tone: "muted" as const, dash: "1 4" }] : []),
        ...(predicted ? [{ id: "predicted", label: "Earlier forecast", values: predicted, line: "dashed" as const, tone: "warning" as const, dash: "1 4" }] : []),
        ...branchLines,
        { id: "posted", label: "Posted cash", values: postedValues, line: "solid" },
        { id: "projected", label: "Projected cash", values: projected, line: "dashed" },
      ]}
      valueText={(i) => `${dateLabel(dates[i])}, ${money(postedValues[i] ?? projected[i] ?? 0n, currency)}`} />
    <ChartLegend predicted={!!reviewed || !!predicted} hypothetical={branchLines.length > 0} />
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
    <ul className="cause-list">{comparison.causes.map((cause) => <li key={cause.version}><span className="unit">v{cause.version}</span><span>{causeNames[cause.kind] ?? cause.kind}</span>{cause.summary && <strong>{proseDates(cause.summary)}</strong>}</li>)}</ul>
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
