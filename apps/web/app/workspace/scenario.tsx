"use client";

import { useState } from "react";
import { ArrowRight, GitBranch } from "lucide-react";
import { api, type Currency, type ScenarioPreview } from "@/lib/model";
import { cents, dateLabel, dayKey, money } from "@/lib/money";

function shiftDay(day: string, days: number) {
  const date = new Date(`${day}T12:00:00Z`);
  date.setUTCDate(date.getUTCDate() + days);
  return date.toISOString().slice(0, 10);
}

export function Scenario({ owner, currency, walletVersion }: { owner: string; currency: Currency; walletVersion: number }) {
  const [days, setDays] = useState(30);
  const [preview, setPreview] = useState<ScenarioPreview>();
  const [label, setLabel] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const today = dayKey();
  return <div className="scenario-grid">
    <section className="panel scenario-form">
      <header className="panel-header"><h2>Compare two paths</h2><GitBranch size={20} /></header>
      <form className="stack-form" onSubmit={async (event) => {
        event.preventDefault();
        const data = new FormData(event.currentTarget);
        const date = String(data.get("date"));
        const amount = String(data.get("amount")).trim();
        const description = String(data.get("description")).trim();
        const direction = data.get("direction") === "income" ? "income" : "expense";
        setError("");
        if (!description || !/^\d+(\.\d{1,2})?$/.test(amount) || cents(amount) <= 0n) {
          setError("Enter a name and a positive amount with up to two decimal places.");
          return;
        }
        setBusy(true);
        try {
          const next = await api<ScenarioPreview>("scenarios/preview", { owner, body: {
            currency, anchorDate: today, days,
            branches: [
              { id: "baseline", name: "No change", events: [] },
              { id: "proposal", name: description, events: [{ date, description, direction, amount }] },
            ],
          } });
          setPreview(next);
          setLabel(`${direction === "income" ? "One deposit" : "One purchase"} of ${money(cents(amount), currency)} on ${dateLabel(date)}`);
        } catch (error) {
          setError(error instanceof Error ? error.message : "Barya could not preview this scenario.");
        } finally { setBusy(false); }
      }}>
        <p className="form-note">Start with your posted cash balance and change one thing. Barya keeps the comparison outside your ledger.</p>
        <label>Scenario name<input name="description" maxLength={60} required placeholder="e.g. Replace my laptop" /></label>
        <div className="field-grid">
          <label>Cash movement<select name="direction"><option value="expense">Purchase</option><option value="income">Deposit</option></select></label>
          <label>Amount ({currency})<input name="amount" inputMode="decimal" maxLength={16} required placeholder="0.00" /></label>
          <label>Event date<input key={today} name="date" type="date" min={shiftDay(today, 1)} max={shiftDay(today, days)} defaultValue={shiftDay(today, 7)} required /></label>
          <label>Time horizon<select value={days} onChange={(event) => setDays(Number(event.target.value))}>
            {[7, 30, 60, 90].map((day) => <option key={day} value={day}>{day} days</option>)}</select></label>
        </div>
        {error && <p role="alert" className="field-error">{error}</p>}
        <button type="submit" className="button button-primary" disabled={busy}>{busy ? "Calculating…" : "Compare outcomes"} <ArrowRight size={17} /></button>
      </form>
    </section>
    <section className="panel">
      <header className="panel-header"><h2>Cash outcomes</h2></header>
      {preview && preview.currency === currency ?
        <Outcomes preview={preview} label={label} stale={preview.walletVersion !== walletVersion} /> :
        <p className="empty">Enter a hypothetical purchase or deposit to compare your closing balance and lowest cash position.</p>}
    </section>
  </div>;
}

function Outcomes({ preview, label, stale }: { preview: ScenarioPreview; label: string; stale: boolean }) {
  const { currency, branches, anchorDate } = preview;
  const base = cents(preview.openingBalance);
  const values = branches.flatMap((branch) => branch.points.map(({ balance }) => cents(balance))).concat(base);
  const min = values.reduce((a, b) => a < b ? a : b);
  const max = values.reduce((a, b) => a > b ? a : b);
  const path = (points: typeof branches[number]["points"]) => [base, ...points.map(({ balance }) => cents(balance))].map((value, index) => {
    const x = 10 + index / points.length * 540;
    const y = max === min ? 79 : 140 - Number((value - min) * 10000n / (max - min)) / 10000 * 120;
    return `${index === 0 ? "M" : "L"}${x},${y}`;
  }).join(" ");
  const last = branches[0]?.points.at(-1)?.date;
  return <div className="scenario-result" aria-live="polite">
    {stale && <p className="stale-note">The ledger has changed since this comparison. Run it again for an updated opening balance.</p>}
    <p className="muted">{label}</p>
    <svg className="scenario-chart" viewBox="0 0 560 160" role="img" aria-label="Comparison of hypothetical cash balances over time">
      <path className="chart-grid" d="M10,20 H550 M10,80 H550 M10,140 H550" />
      {branches.map((branch, index) => <path key={branch.id} className={`scenario-line line-${index % 2}`} d={path(branch.points)} />)}
    </svg>
    <div className="scenario-dates"><span>{dateLabel(anchorDate, true)}</span><span>{last && dateLabel(last, true)}</span></div>
    <dl className="scenario-values">{branches.map((branch, index) => <div key={branch.id}>
      <dt><span className={`scenario-key key-${index % 2}`} />{branch.name}</dt><dd><strong className="figure">{money(cents(branch.endingBalance), currency)}</strong><small>Closing balance</small></dd>
      <dd><strong className="figure">{money(cents(branch.lowestBalance), currency)}</strong><small>Lowest balance</small></dd>
      {branch.firstShortfall && <dd className="shortfall">First shortfall {dateLabel(branch.firstShortfall, true)}</dd>}
    </div>)}</dl>
    <p className="form-note">Opening cash {money(base, currency)} from ledger version {preview.walletVersion} on {dateLabel(anchorDate)}. Only the listed events change future cash. Calculation {preview.calculationVersion}.</p>
  </div>;
}
