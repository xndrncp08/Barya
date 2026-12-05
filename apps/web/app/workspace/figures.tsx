"use client";

import { useEffect, useRef, useState } from "react";
import { ArrowDownLeft, ArrowRight, ArrowRightLeft, ArrowUpRight, CircleDollarSign, CreditCard, Landmark, RotateCcw, Wallet as WalletIcon } from "lucide-react";
import { accountNames, entryNames, type Account, type Currency, type Entry, type ForecastEvent, type Wallet } from "@/lib/model";
import { cents, dateLabel, dayKey, history, money } from "@/lib/money";

export const basisNames: Record<ForecastEvent["basis"], string> = { confirmed: "Posted", estimated: "Estimate", planned: "Planned", hypothetical: "What-if" };
export const eventNames: Record<ForecastEvent["kind"], string> = { scheduled: "Posted entry", paycheck: "Paycheque", obligation: "Bill", hypothetical: "Scenario" };

/** Projected events as source records; each opens its entry, paycheque breakdown or bill. */
export function EventRows({ events, currency, open }: { events: ForecastEvent[]; currency: Currency; open?: (event: ForecastEvent) => void }) {
  if (!events.length) return <p className="empty">No scheduled changes.</p>;
  return <ol className="event-rows">{events.map((event, index) => {
    const amount = cents(event.amount);
    const content = <>
      <time dateTime={event.date}>{dateLabel(event.date, true)}</time>
      <span><strong>{event.description}</strong><small>{eventNames[event.kind]} · <span className={`basis basis-${event.basis}`}>{basisNames[event.basis]}</span></small></span>
      <span className={`figure ${amount > 0n ? "positive" : ""}`}>{amount > 0n ? "+" : ""}{money(amount, currency)}</span>
    </>;
    return <li key={`${event.sourceId}-${event.date}-${index}`} className={`event-${event.kind}`}>
      {open ? <button className="event-row" onClick={() => open(event)}>{content}<ArrowRight size={14} aria-hidden="true" /></button> : <div className="event-row">{content}</div>}
    </li>;
  })}</ol>;
}

export function AccountIcon({ kind }: { kind: Account["kind"] }) {
  const Icon = kind === "credit" ? CreditCard : kind === "cash" ? WalletIcon : Landmark;
  return <Icon size={19} strokeWidth={1.65} aria-hidden="true" />;
}

export function EntryIcon({ kind }: { kind: Entry["kind"] }) {
  const Icon = { expense: ArrowUpRight, income: ArrowDownLeft, transfer: ArrowRightLeft, reversal: RotateCcw, opening: CircleDollarSign }[kind];
  return <Icon size={18} strokeWidth={1.65} aria-hidden="true" />;
}

export function EntryAmount({ entry }: { entry: Entry }) {
  const amount = cents(entry.amount);
  return (
    <span className={`figure ${entry.kind === "income" ? "positive" : ""}`}>
      {entry.kind === "income" ? "+" : ""}{money(entry.kind === "expense" ? -amount : amount, entry.currency)}
    </span>
  );
}

export function AccountRows({ accounts, reconcile }: { accounts: Account[]; reconcile?: (account: Account) => void }) {
  if (!accounts.length) return <p className="empty">Add an account to start tracking your balances.</p>;
  return <ul className="account-list">
    {accounts.map((account) => <li key={account.id}>
      <span className="row-icon"><AccountIcon kind={account.kind} /></span>
      <div>
        {reconcile ? <button className="account-link" onClick={() => reconcile(account)} title="Compare with a statement">{account.name}</button> : <strong>{account.name}</strong>}
        <small>{accountNames[account.kind]} · {account.currency}</small>
      </div>
      <strong className="figure">{money(cents(account.balance), account.currency)}</strong>
    </li>)}
  </ul>;
}

export function EntryRows({ entries, accounts, choose }: { entries: Entry[]; accounts: Account[]; choose: (entry: Entry) => void }) {
  if (!entries.length) return <p className="empty">There are no entries to show.</p>;
  const names = new Map(accounts.map(({ id, name }) => [id, name]));
  return <div className="table-wrap"><table className="ledger">
    <thead><tr><th scope="col">Transaction</th><th scope="col" className="desktop-col">Date</th><th scope="col">Amount</th></tr></thead>
    <tbody>{entries.map((entry) => <tr key={entry.id}>
      <th scope="row"><button onClick={() => choose(entry)} className="entry-link">
        <span className={`row-icon entry-${entry.kind}`}><EntryIcon kind={entry.kind} /></span>
        <span><span className="entry-title">{entry.description}</span><small>{names.get(entry.accountId) ?? entryNames[entry.kind]} <span className="mobile-date">· {dateLabel(entry.date, true)}</span></small></span>
      </button></th>
      <td className="desktop-col">{dateLabel(entry.date, true)}</td>
      <td><EntryAmount entry={entry} /></td>
    </tr>)}</tbody>
  </table></div>;
}

export function BalanceHistory({ wallet, currency, expansive = false }: { wallet: Wallet; currency: Currency; expansive?: boolean }) {
  const [days, setDays] = useState(30);
  const [offset, setOffset] = useState(0);
  const end = dayKey();
  const points = history(wallet, currency, days, end);
  const active = Math.max(0, days - 1 - offset);
  const selected = points[active];
  const values = points.map((point) => point.balance);
  const min = values.reduce((a, b) => a < b ? a : b);
  const max = values.reduce((a, b) => a > b ? a : b);
  const range = max - min || 1n;
  const width = 560;
  const height = expansive ? 214 : 126;
  const x = (index: number) => 6 + index * (width - 12) / (days - 1);
  const y = (value: bigint) => max === min ? height / 2 : height - 15 - Number((value - min) * 10_000n / range) / 10_000 * (height - 30);
  const line = points.map((point, index) => `${index === 0 ? "M" : "L"}${x(index)},${y(point.balance)}`).join(" ");
  const area = `${line} L${x(days - 1)},${height} H${x(0)} Z`;

  return <div className={`history ${expansive ? "history-expansive" : ""}`}>
    <div className="chart-top">
      <div><span className="chart-caption">{expansive ? "Historical cash balance" : "Cash balance history"}</span>
      {expansive && <strong className="chart-total figure">{money(selected.balance, currency)}</strong>}</div>
      <div className="period-toggle" aria-label="History period">{[7, 30, 90].map((period) => (
        <button key={period} aria-pressed={days === period} onClick={() => { setDays(period); setOffset(0); }}>{period}D</button>
      ))}</div>
    </div>
    <div className="chart-canvas">
      <svg viewBox={`0 0 ${width} ${height}`} preserveAspectRatio="none" role="img" aria-label={`Cash balance over ${days} days, from ${money(points[0].balance, currency)} to ${money(points.at(-1)!.balance, currency)}`}>
        <path className="chart-grid" d={`M0,${height * .25}H${width} M0,${height * .5}H${width} M0,${height * .75}H${width}`} />
        <path className="chart-area" d={area}/>
        <path className="chart-path" d={line} />
        <path className="chart-cursor" d={`M${x(active)},0 V${height}`} />
        <circle cx={x(active)} cy={y(selected.balance)} r={4} className="chart-dot" />
      </svg>
      <input className="chart-scrub" type="range" min={0} max={days - 1} value={active}
        onChange={(event) => setOffset(days - 1 - Number(event.target.value))} aria-label="Explore cash balance by date"
        aria-valuetext={`${dateLabel(selected.date)}, ${money(selected.balance, currency)}`} />
    </div>
    <div className="chart-labels"><span>{dateLabel(points[0].date, true)}</span>
      <output>{dateLabel(selected.date, true)} · <span className="figure">{money(selected.balance, currency)}</span></output><span>{dateLabel(end, true)}</span></div>
    {expansive && <p className="chart-note">Posted activity through the selected day. Cash, chequing and savings are included. Credit balances are shown in Wallet.</p>}
  </div>;
}

/** The rendered width of an element, so charts draw at device pixels with crisp text. */
export function useWidth<T extends HTMLElement>(fallback = 720) {
  const ref = useRef<T>(null);
  const [width, setWidth] = useState(fallback);
  useEffect(() => {
    const element = ref.current;
    if (!element) return;
    const observer = new ResizeObserver(([entry]) => setWidth(Math.max(280, Math.round(entry.contentRect.width))));
    observer.observe(element);
    return () => observer.disconnect();
  }, []);
  return [ref, width] as const;
}
