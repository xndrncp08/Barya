"use client";

import { useState } from "react";
import { Plus, Scale, Search, X } from "lucide-react";
import { accountNames, entryNames, type Account, type Draft, type Entry } from "@/lib/model";
import { cents, dateLabel } from "@/lib/money";
import { Figure, InstrumentLabel } from "../ui/figure";
import { Button, IconButton, SegmentedControl, useMedia } from "../ui/controls";
import { TiltCard } from "../ui/motion";
import { AccountIcon, EntryAmount, EntryRows } from "./figures";

/** One entry with its provenance, and the reversal flow: corrections post a new entry, never an edit. */
export function EntryInspector({ entry, accounts, entries, day, submit, failed, reconcile }: {
  entry: Entry; accounts: Account[]; entries: Entry[]; day: string; submit: (draft: Draft) => Promise<void>; failed: (message: string) => void;
  reconcile?: (account: Account) => void;
}) {
  const [reversing, setReversing] = useState(false);
  const names = new Map(accounts.map((account) => [account.id, account]));
  const account = names.get(entry.accountId);
  const reversal = entries.find((item) => item.reversalOf === entry.id);
  const original = entry.reversalOf ? entries.find((item) => item.id === entry.reversalOf) : undefined;
  return <div className="entry-detail">
    <div className="entry-figure"><InstrumentLabel>{entryNames[entry.kind]} · {entry.currency}</InstrumentLabel><EntryAmount entry={entry} size="xl" /></div>
    <dl className="facts">
      <div><dt>Date</dt><dd>{dateLabel(entry.date)}</dd></div>
      <div><dt>Account</dt><dd>{account?.name ?? "–"}</dd></div>
      {entry.counterpartyId && <div><dt>To account</dt><dd>{names.get(entry.counterpartyId)?.name}</dd></div>}
      <div><dt>Basis</dt><dd>Posted entry</dd></div>
      {original && <div><dt>Reverses</dt><dd>{original.description} · {dateLabel(original.date, true)}</dd></div>}
      <div><dt>Record</dt><dd className="mono">{entry.id.slice(0, 8)}</dd></div>
    </dl>
    {reversal && <p className="form-note">This entry has been reversed on {dateLabel(reversal.date)}.</p>}
    {!reversal && entry.kind !== "reversal" && entry.date <= day && (reversing ? <div className="confirm-band">
      <p>Post a matching reversal dated today? The original entry stays in your ledger.</p>
      <div className="form-actions">
        <Button variant="ghost" onClick={() => setReversing(false)}>Cancel</Button>
        <Button variant="primary" onClick={() => void submit({ kind: "reverse", entryId: entry.id, date: day }).then(() => setReversing(false)).catch((error) => failed(error.message))}>Confirm reversal</Button>
      </div>
    </div> : <div className="form-actions">
      {account && reconcile && <Button variant="ghost" icon={Scale} onClick={() => reconcile(account)}>Compare {account.name}</Button>}
      <Button onClick={() => setReversing(true)}>Reverse entry</Button>
    </div>)}
  </div>;
}

type Density = "compact" | "comfortable";

export function Money({ accounts, entries, filter, setFilter, entryFilter, setEntryFilter, open, reconcile, addAccount, submit, day, failed }: {
  accounts: Account[]; entries: Entry[]; filter: string; setFilter: (value: string) => void; entryFilter: string; setEntryFilter: (value: string) => void;
  open: (entry: Entry) => void; reconcile: (account: Account) => void; addAccount: () => void; submit: (draft: Draft) => Promise<void>; day: string; failed: (message: string) => void;
}) {
  const wide = useMedia("(min-width: 1024px)");
  const [selected, setSelected] = useState<string>();
  const [accountId, setAccountId] = useState("");
  const [density, setDensity] = useState<Density>("compact");
  const names = new Map(accounts.map(({ id, name }) => [id, name]));
  const visible = entries.filter((entry) =>
    (!entryFilter || entry.kind === entryFilter) && (!accountId || entry.accountId === accountId || entry.counterpartyId === accountId) &&
    `${entry.description} ${entryNames[entry.kind]} ${names.get(entry.accountId) ?? ""}`.toLowerCase().includes(filter.trim().toLowerCase()));
  const current = wide ? entries.find(({ id }) => id === selected) : undefined;
  const choose = (entry: Entry) => wide ? setSelected(entry.id) : open(entry);

  return <div className="money">
    <section className="account-strip" aria-labelledby="accounts-heading">
      <h2 id="accounts-heading">Accounts</h2>
      <ul>{accounts.map((account, index) => <TiltCard key={account.id} index={index} data-kind={account.kind}>
        <span className="strip-kind"><AccountIcon kind={account.kind} size={14} /><InstrumentLabel>{accountNames[account.kind]} · {account.currency}</InstrumentLabel></span>
        <button className="account-link" onClick={() => reconcile(account)} title="Compare with a statement">{account.name}</button>
        <Figure value={cents(account.balance)} currency={account.currency} size="xl" tone={cents(account.balance) < 0n ? "negative" : undefined} />
      </TiltCard>)}
      </ul>
      <Button variant="ghost" icon={Plus} onClick={addAccount} className="strip-add">Add account</Button>
    </section>

    <div className={`ledger-layout${current ? " with-inspector" : ""}`} onKeyDown={(event) => { if (event.key === "Escape" && current) setSelected(undefined); }}>
      <section className="ledger-panel" aria-labelledby="ledger-heading">
        <div className="toolbar">
          <h2 id="ledger-heading" className="pane-title">Ledger <span className="count">{visible.length}</span></h2>
          <label className="search-field"><Search size={16} strokeWidth={1.5} aria-hidden="true" /><input type="search" value={filter} onChange={(event) => setFilter(event.target.value)} aria-label="Search transactions" placeholder="Search transactions" /></label>
          <select value={entryFilter} onChange={(event) => setEntryFilter(event.target.value)} aria-label="Filter transaction type"><option value="">All types</option>
            {Object.entries(entryNames).map(([value, label]) => <option key={value} value={value}>{label}</option>)}</select>
          <select value={accountId} onChange={(event) => setAccountId(event.target.value)} aria-label="Filter account"><option value="">All accounts</option>
            {accounts.map((account) => <option key={account.id} value={account.id}>{account.name}</option>)}</select>
          <SegmentedControl label="Row density" value={density} onChange={setDensity} options={[{ value: "compact", label: "Compact" }, { value: "comfortable", label: "Comfortable" }]} className="density-toggle" />
        </div>
        <div className={`density-${density}`}>
          <EntryRows full entries={visible} accounts={accounts} choose={choose} selected={current?.id} caption="Ledger entries, newest first"
            moved={(entry) => { if (current) setSelected(entry.id); }} />
        </div>
        <p className="pane-foot inst">↑ ↓ to move · Enter to inspect · Esc to close</p>
      </section>
      {current && <aside className="inspector" aria-labelledby="inspector-title">
        <header><h2 id="inspector-title">{current.description}</h2><IconButton label="Close inspector" icon={X} onClick={() => setSelected(undefined)} /></header>
        <EntryInspector key={current.id} entry={current} accounts={accounts} entries={entries} day={day} submit={submit} failed={failed} reconcile={reconcile} />
      </aside>}
    </div>
  </div>;
}
