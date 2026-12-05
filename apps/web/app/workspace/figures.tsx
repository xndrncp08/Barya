"use client";

import type { KeyboardEvent } from "react";
import { ArrowDownLeft, ArrowRightLeft, ArrowUpRight, ChevronRight, CircleDollarSign, CreditCard, Landmark, RotateCcw, Wallet as WalletIcon } from "lucide-react";
import { accountNames, entryNames, type Account, type Currency, type Entry, type ForecastEvent } from "@/lib/model";
import { cents, dateLabel } from "@/lib/money";
import { Figure } from "../ui/figure";
import { EmptyState } from "../ui/controls";
import type { Mark } from "../ui/chart";

export const basisNames: Record<ForecastEvent["basis"], string> = { confirmed: "Posted", estimated: "Estimate", planned: "Planned", hypothetical: "What-if" };
export const eventNames: Record<ForecastEvent["kind"], string> = { scheduled: "Posted entry", paycheck: "Paycheque", obligation: "Bill", hypothetical: "Scenario" };

export function markOf(item: Entry | ForecastEvent): Mark {
  if ("accountId" in item) return item.kind === "income" ? "in" : item.kind === "expense" ? "out" : "move";
  if (item.kind === "paycheck") return "pay";
  if (item.kind === "obligation") return "bill";
  return cents(item.amount) >= 0n ? "in" : "out";
}

/** Projected events as a timeline of source records; each opens its entry, paycheque breakdown or bill. */
export function EventRows({ events, currency, open, empty = "No scheduled changes." }: { events: ForecastEvent[]; currency: Currency; open?: (event: ForecastEvent) => void; empty?: string }) {
  if (!events.length) return <EmptyState>{empty}</EmptyState>;
  return <ol className="timeline-list">{events.map((event, index) => {
    const amount = cents(event.amount);
    const content = <>
      <time className="tl-date" dateTime={event.date}>{dateLabel(event.date, true)}</time>
      <span className={`tl-mark mark-${markOf(event)} basis-${event.basis}`} aria-hidden="true" />
      <span className="tl-body"><strong>{event.description}</strong><small>{eventNames[event.kind]} · <span className={`basis basis-${event.basis}`}>{basisNames[event.basis]}</span></small></span>
      <Figure value={amount} currency={currency} signed tone={amount > 0n ? "positive" : undefined} />
    </>;
    return <li key={`${event.sourceId}-${event.date}-${index}`}>
      {open ? <button className="tl-row" onClick={() => open(event)}>{content}<ChevronRight className="tl-go" size={14} aria-hidden="true" /></button> : <div className="tl-row">{content}</div>}
    </li>;
  })}</ol>;
}

export function AccountIcon({ kind, size = 16 }: { kind: Account["kind"]; size?: number }) {
  const Icon = kind === "credit" ? CreditCard : kind === "cash" ? WalletIcon : Landmark;
  return <Icon size={size} strokeWidth={1.5} aria-hidden="true" />;
}

export function EntryIcon({ kind }: { kind: Entry["kind"] }) {
  const Icon = { expense: ArrowUpRight, income: ArrowDownLeft, transfer: ArrowRightLeft, reversal: RotateCcw, opening: CircleDollarSign }[kind];
  return <Icon size={14} strokeWidth={1.5} aria-hidden="true" />;
}

export function entryValue(entry: Entry) {
  const amount = cents(entry.amount);
  return entry.kind === "expense" ? -amount : amount;
}

export function EntryAmount({ entry, size }: { entry: Entry; size?: "s" | "m" | "l" | "xl" }) {
  return <Figure value={entryValue(entry)} currency={entry.currency} signed={entry.kind === "income"} tone={entry.kind === "income" ? "positive" : undefined} size={size} />;
}

export function AccountRows({ accounts, reconcile }: { accounts: Account[]; reconcile?: (account: Account) => void }) {
  if (!accounts.length) return <EmptyState>Add an account to start tracking your balances.</EmptyState>;
  return <ul className="account-list">
    {accounts.map((account) => <li key={account.id}>
      <span className="row-icon"><AccountIcon kind={account.kind} /></span>
      <div>
        {reconcile ? <button className="account-link" onClick={() => reconcile(account)} title="Compare with a statement">{account.name}</button> : <strong>{account.name}</strong>}
        <small>{accountNames[account.kind]} · {account.currency}</small>
      </div>
      <Figure value={cents(account.balance)} currency={account.currency} />
    </li>)}
  </ul>;
}

/** Moves focus between the row buttons of a table body: ↑/↓ by one, Home and End to the ends. */
export function rowKeys(event: KeyboardEvent<HTMLTableSectionElement>, moved?: (index: number) => void) {
  const rows = [...event.currentTarget.querySelectorAll<HTMLButtonElement>("button.entry-link")];
  const at = rows.indexOf(event.target as HTMLButtonElement);
  if (at < 0) return;
  const next = { ArrowDown: at + 1, ArrowUp: at - 1, Home: 0, End: rows.length - 1 }[event.key];
  if (next === undefined || !rows[next]) return;
  event.preventDefault();
  rows[next].focus();
  moved?.(next);
}

/**
 * The ledger table. Each row's first cell is a button, so ↑/↓ walk the rows and Enter opens the entry.
 * The full layout adds date, account and type columns under a sticky header.
 */
export function EntryRows({ entries, accounts, choose, selected, full = false, moved, caption }: {
  entries: Entry[]; accounts: Account[]; choose: (entry: Entry) => void; selected?: string; full?: boolean;
  moved?: (entry: Entry) => void; caption?: string;
}) {
  if (!entries.length) return <EmptyState>There are no entries to show.</EmptyState>;
  const names = new Map(accounts.map(({ id, name }) => [id, name]));
  return <div className={`table-wrap${full ? " ledger-scroll" : ""}`}><table className={`ledger${full ? " ledger-full" : ""}`}>
    {caption && <caption className="visually-hidden">{caption}</caption>}
    <thead><tr>
      {full && <th scope="col" className="col-date">Date</th>}
      <th scope="col">Transaction</th>
      {full && <th scope="col" className="col-account">Account</th>}
      <th scope="col" className="col-amount">Amount</th>
    </tr></thead>
    <tbody onKeyDown={(event) => rowKeys(event, (index) => moved?.(entries[index]))}>{entries.map((entry) => <tr key={entry.id} data-selected={entry.id === selected || undefined}
      className={entry.kind === "reversal" ? "is-reversal" : undefined} onClick={(event) => { if (!(event.target as HTMLElement).closest("button")) choose(entry); }}>
      {full && <td className="col-date"><time dateTime={entry.date}>{dateLabel(entry.date, true)}</time></td>}
      <th scope="row"><button onClick={() => choose(entry)} className="entry-link" aria-current={entry.id === selected ? "true" : undefined}>
        <span className={`row-icon entry-${entry.kind}`}><EntryIcon kind={entry.kind} /></span>
        <span className="entry-text"><span className="entry-title">{entry.description}</span>
          <small>{names.get(entry.accountId) ?? entryNames[entry.kind]}{entry.kind === "transfer" && entry.counterpartyId ? ` → ${names.get(entry.counterpartyId)}` : ""}{full ? <span className="mobile-only"> · {dateLabel(entry.date, true)}</span> : ` · ${dateLabel(entry.date, true)}`}</small></span>
      </button></th>
      {full && <td className="col-account">{names.get(entry.accountId) ?? "–"}{entry.counterpartyId && <> → {names.get(entry.counterpartyId)}</>}</td>}
      <td className="col-amount">{entry.kind === "transfer" ? <span className="transfer-amount"><span><ArrowRightLeft size={12} strokeWidth={1.5} aria-label="Transfer" /> <EntryAmount entry={entry} /></span>
        <small>to {names.get(entry.counterpartyId ?? "") ?? "another account"}</small></span> : <EntryAmount entry={entry} />}</td>
    </tr>)}</tbody>
  </table></div>;
}
