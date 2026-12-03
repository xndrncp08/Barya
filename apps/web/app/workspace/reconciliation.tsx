"use client";

import { useState } from "react";
import { Scale } from "lucide-react";
import { api, type Account, type ReconciliationPreview } from "@/lib/model";
import { cents, dateLabel, dayKey, money } from "@/lib/money";

export function Reconciliation({ account, owner, version }: { account: Account; owner: string; version?: number }) {
  const [result, setResult] = useState<ReconciliationPreview>();
  const [problem, setProblem] = useState("");
  const [busy, setBusy] = useState(false);
  const today = dayKey();
  return <form className="stack-form" onSubmit={async (event) => {
    event.preventDefault();
    const data = new FormData(event.currentTarget);
    const statementBalance = String(data.get("statementBalance")).trim();
    setProblem("");
    setResult(undefined);
    if (!/^-?\d+(\.\d{1,2})?$/.test(statementBalance)) {
      setProblem("Enter a statement balance with up to two decimal places.");
      return;
    }
    setBusy(true);
    try {
      setResult(await api<ReconciliationPreview>("wallet/reconciliation/preview", {
        owner, body: { accountId: account.id, date: data.get("date"), statementBalance },
      }));
    } catch (error) {
      setProblem(error instanceof Error ? error.message : "Barya couldn’t compare this statement.");
    } finally { setBusy(false); }
  }}>
    <p className="form-note">Compare a statement’s closing balance to the posted ledger on the same date. Enter debt as a negative balance.</p>
    <div className="field-grid">
      <label>Statement date<input type="date" name="date" max={today} defaultValue={today} required /></label>
      <label>Statement balance ({account.currency})<input name="statementBalance" inputMode="decimal" maxLength={16} placeholder="0.00" required /></label>
    </div>
    <button type="submit" className="button button-primary" disabled={busy}><Scale size={17} />{busy ? "Comparing…" : "Compare statement"}</button>
    {problem && <p role="alert" className="field-error">{problem}</p>}
    {result && <div className="entry-detail reconciliation-result" aria-live="polite">
      <strong>{cents(result.difference) === 0n ? "Balances match" : "Balances differ"}</strong>
      <dl>
        {([["Statement", result.statementBalance], ["Ledger", result.ledgerBalance], ["Difference", result.difference]] as const).map(([label, value]) =>
          <div key={label}><dt>{label}</dt><dd className="figure">{money(cents(value), result.currency)}</dd></div>)}
      </dl>
      <p className="form-note">{dateLabel(result.date)} · Ledger version {result.walletVersion}. This comparison leaves the ledger unchanged.</p>
      {version !== undefined && version > result.walletVersion && <p className="stale-note">The ledger has changed. Compare again to use the latest records.</p>}
    </div>}
  </form>;
}
