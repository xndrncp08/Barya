"use client";
import { GravityLink } from "./gravity";
import { GoalOutcomes } from "./goals";

import { useState } from "react";
import { keepPreviousData, useQuery } from "@tanstack/react-query";
import { Archive, ArchiveRestore, ArrowRight, Copy, GitFork, Pencil, Plus, Rocket, Trash2 } from "lucide-react";
import { api, type Account, type Branch, type Currency, type Draft, type MultiverseResult, type Plans, type Scenario, type ScenarioChange, type Wallet } from "@/lib/model";
import { cents, dateLabel, dayKey, money } from "@/lib/money";
import { addDays, changeNames, jobOffer, promotion } from "@/lib/intelligence";
import { Figure, InstrumentLabel, Provenance, UnitTag } from "../ui/figure";
import { ChartFrame } from "../ui/chart";
import { EmptyState, SegmentedControl, Skeleton } from "../ui/controls";
import { Dialog } from "./forms";

type Submit = (draft: Draft) => Promise<void>;
// Branches are hypothetical: one hue, told apart by dash pattern and name, never by colour alone.
// The current plan is projected (dashed); branches are hypothetical (dotted patterns in their own hue).
const dashes = ["5 4", "1.5 3", "6 3", "1.5 3 6 3", "10 3 2 3"];
const weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];

/** One line of a change, e.g. “Gym · $45.00 monthly from Jan 3, 2027”. */
export function describeChange(change: ScenarioChange, plans: Plans, currency: Currency) {
  const amount = change.amount ? money(cents(change.amount), currency) : "";
  const job = plans.employments.find(({ id }) => id === change.employmentId)?.name ?? "a job";
  const when = change.date ? ` from ${dateLabel(change.date)}` : "";
  const detail: Record<ScenarioChange["kind"], string> = {
    purchase: `${amount} on ${change.date && dateLabel(change.date)}`, income: `${amount} on ${change.date && dateLabel(change.date)}`,
    recurring: `${change.direction === "income" ? "+" : ""}${amount} ${change.cadence}${when}${change.until ? ` until ${dateLabel(change.until)}` : ""}`,
    job: `${change.employment?.name ?? "New job"}, ${change.employment?.rates?.[0] ? money(cents(change.employment.rates[0].amount), "CAD") : ""}${change.employment?.payType === "salary" ? " a year" : "/h"}${when}`,
    end_job: `${job} ends${when}`, raise: `${job} at ${amount}${when}`,
    extra_shifts: `${change.shifts?.length ?? 0} extra shifts at ${job}`,
    fewer_shifts: `${job}: no ${change.weekdays?.map((day) => weekdays[day]).join(", ")} shifts${when}`,
    weekly_shifts: `${job}: ${change.weekdays?.map((day) => weekdays[day]).join(", ")} ${change.start}–${change.end}${when}`,
    loan: `${amount} with ${change.downPayment ? money(cents(change.downPayment), currency) : "no"} down, ${change.annualRate}% over ${change.termMonths} months`,
    bill_change: `${plans.obligations.find(({ id }) => id === change.obligationId)?.name ?? "Bill"} ${change.amount ? `becomes ${amount}` : "is removed"}${when}`,
  };
  return `${change.description || changeNames[change.kind]} · ${detail[change.kind]}`;
}

/** Scenarios arranged as a tree under the current plan, in depth-first order. */
export function lineage(scenarios: Scenario[]) {
  const ids = new Set(scenarios.map(({ id }) => id));
  const rows: { scenario?: Scenario; depth: number; parent: number }[] = [{ depth: 0, parent: -1 }];
  const walk = (parentId: string | undefined, depth: number, parent: number) => {
    for (const scenario of scenarios.filter((item) => (parentId ? item.parentId === parentId : !item.parentId || !ids.has(item.parentId)))) {
      rows.push({ scenario, depth, parent });
      walk(scenario.id, depth + 1, rows.length - 1);
    }
  };
  walk(undefined, 1, 0);
  return rows;
}

export function Multiverse({ owner, wallet, currency, offline, submit, openBills }: {
  owner: string; wallet: Wallet; currency: Currency; offline: boolean; submit: Submit; openBills: () => void;
}) {
  const today = dayKey();
  const scenarios = wallet.plans.scenarios;
  const [archived, setArchived] = useState(false);
  const [compared, setCompared] = useState<string[]>([]);
  const [focus, setFocus] = useState<string>();
  const [days, setDays] = useState(90);
  const [naming, setNaming] = useState<{ title: string; scenario: Scenario }>();
  const [editing, setEditing] = useState<{ index: number; change?: ScenarioChange }>();
  const [promoting, setPromoting] = useState(false);
  const visible = scenarios.filter((scenario) => archived || !scenario.archived);
  const ids = compared.filter((id) => visible.some((scenario) => scenario.id === id));
  const selected = scenarios.find(({ id }) => id === focus);
  const result = useQuery({
    queryKey: ["multiverse", owner, currency, today, days, wallet.version, ids],
    enabled: !offline,
    placeholderData: keepPreviousData,
    queryFn: ({ signal }) => api<MultiverseResult>("multiverse/evaluate", { owner, signal, body: { currency, anchorDate: today, days, scenarioIds: ids } }),
  });
  const save = (scenario: Scenario) => submit({ kind: "scenario", scenario });
  const fresh = (base: Partial<Scenario>): Scenario => ({ id: crypto.randomUUID(), name: "", baseVersion: wallet.version, refresh: "live", archived: false, changes: [], ...base });
  const toggle = (id: string) => setCompared(compared.includes(id) ? compared.filter((item) => item !== id) : [...ids, id].slice(-4));
  const rows = lineage(visible);
  const data = result.data?.currency === currency ? result.data : undefined;
  const branches = data ? [data.baseline, ...data.branches] : [];
  const color = (id: string) => id === "baseline" ? "var(--barya-text)" : "var(--barya-hypothetical)";
  const dash = (id: string) => dashes[id === "baseline" ? 0 : ids.indexOf(id) + 1] ?? dashes[1];

  return <div className="multiverse">
    <section className="pane lineage" aria-labelledby="lineage-heading">
      <header className="pane-head"><h2 id="lineage-heading">Branches</h2>
        <button className="button button-outline" onClick={() => setNaming({ title: "New scenario", scenario: fresh({}) })}><Plus size={16} /> New scenario</button></header>
      <LineageGraph rows={rows} focus={focus} ids={ids} color={color} choose={setFocus} toggle={toggle} />
      <label className="check archived-toggle"><input type="checkbox" checked={archived} onChange={(event) => setArchived(event.target.checked)} />Show archived</label>
    </section>

    <section className="pane compare" aria-labelledby="compare-heading">
      <header className="pane-head"><h2 id="compare-heading">Compare <UnitTag tone="hypothetical">Hypothetical</UnitTag></h2>
        <SegmentedControl label="Horizon" value={days} onChange={setDays} options={[90, 180, 365].map((value) => ({ value, label: value === 365 ? "1Y" : `${value}D` }))} /></header>
      {result.isError ? <p className="empty" role="alert">{offline ? "Reconnect to project scenarios. Saved scenarios stay on this device." : result.error.message}</p> :
        !data ? <Skeleton lines={4} label="Projecting branches" /> : <>
          <BranchChart branches={branches} dash={dash} currency={currency} />
          {!result.isPlaceholderData && data.branches.map(b => <div key={b.id}>{b.name} <GravityLink baseline={data.baseline} branch={b} currency={currency} /></div>)}
          <MetricsTable branches={branches} dash={dash} currency={currency} />
          {branches.some((branch) => branch.goals?.length) && <details className="assumptions">
            <summary>Savings goal outcomes</summary>
            {branches.filter((branch) => branch.goals?.length).map((branch) => <div key={branch.id}>
              <strong>{branch.name}</strong>
              <GoalOutcomes current={branch.id === "baseline" ? undefined : data.baseline.goals} projected={branch.goals} />
            </div>)}
          </details>}
          <p className="form-note">Every branch starts from the same snapshot of your ledger; pinned scenarios use the wallet as it was at their base version. Nothing is written. <Provenance items={[["Ledger version", `v${data.walletVersion}`], ["Calculation", data.calculationVersion]]} /></p>
        </>}
      {!ids.length && <p className="form-note">Choose up to four branches to compare with your current plan.</p>}
    </section>

    {selected && <section className="pane workbench" aria-labelledby="workbench-heading">
      <header className="pane-head"><h2 id="workbench-heading">{selected.name}</h2>
        <span className="inst">{selected.refresh === "pinned" ? `Pinned to version ${selected.baseVersion}` : "Live"}{selected.archived ? " · archived" : ""}</span></header>
      <div className="workbench-actions">
        <button className="text-button" onClick={() => setNaming({ title: "Rename scenario", scenario: selected })}><Pencil size={15} /> Rename</button>
        <button className="text-button" onClick={() => setNaming({ title: "Fork scenario", scenario: fresh({ name: `${selected.name} fork`, parentId: selected.id, refresh: selected.refresh, baseVersion: selected.baseVersion, changes: [...selected.changes], goal: selected.goal }) })}><GitFork size={15} /> Fork</button>
        <button className="text-button" onClick={() => void save(fresh({ ...selected, id: crypto.randomUUID(), name: `Copy of ${selected.name}`.slice(0, 80) }))}><Copy size={15} /> Duplicate</button>
        <button className="text-button" onClick={() => void save({ ...selected, archived: !selected.archived })}>{selected.archived ? <><ArchiveRestore size={15} /> Restore</> : <><Archive size={15} /> Archive</>}</button>
        <label className="refresh-choice">Evaluate<select value={selected.refresh} onChange={(event) => void save({ ...selected, refresh: event.target.value as Scenario["refresh"] })}>
          <option value="live">Live, with the current wallet</option><option value="pinned">Pinned to version {selected.baseVersion}</option></select></label>
        <button className="button button-outline" disabled={!selected.changes.length} onClick={() => setPromoting(true)}><Rocket size={15} /> Promote to plan</button>
      </div>
      <ol className="change-list">{selected.changes.map((change, index) => <li key={index}>
        <span>{describeChange(change, wallet.plans, currency)}</span>
        <button className="icon-button" aria-label={`Edit ${change.description || changeNames[change.kind]}`} onClick={() => setEditing({ index, change })}><Pencil size={15} /></button>
        <button className="icon-button" aria-label={`Remove ${change.description || changeNames[change.kind]}`} onClick={() => void save({ ...selected, changes: selected.changes.filter((_, at) => at !== index) })}><Trash2 size={15} /></button>
      </li>)}</ol>
      {!selected.changes.length && <EmptyState>No changes yet. This branch matches your current plan.</EmptyState>}
      <button className="button button-outline add-change" disabled={selected.changes.length >= 40} onClick={() => setEditing({ index: selected.changes.length })}><Plus size={15} /> Add change</button>
    </section>}

    {naming && <Dialog title={naming.title} close={() => setNaming(undefined)}>
      <form className="stack-form" onSubmit={async (event) => {
        event.preventDefault();
        const data = new FormData(event.currentTarget);
        const scenario = { ...naming.scenario, name: String(data.get("name")).trim(), refresh: data.get("refresh") as Scenario["refresh"] };
        await save(scenario);
        setFocus(scenario.id);
        if (!ids.includes(scenario.id)) setCompared([...ids, scenario.id].slice(-4));
        setNaming(undefined);
      }}>
        <label>Scenario name<input name="name" required maxLength={80} defaultValue={naming.scenario.name} placeholder="e.g. Move downtown" /></label>
        <label>Evaluate<select name="refresh" defaultValue={naming.scenario.refresh}>
          <option value="live">Live: follow the current wallet</option><option value="pinned">Pinned: keep version {naming.scenario.baseVersion}</option></select></label>
        <p className="form-note">{naming.scenario.parentId ? "The fork copies its parent’s changes. Edits to either branch stay separate." : "A scenario starts from your current plan. It never changes the ledger or your plans until you promote it."}</p>
        <button className="button button-primary">Save <ArrowRight size={17} /></button>
      </form>
    </Dialog>}

    {editing && selected && <Dialog title={editing.change ? "Edit change" : "Add change"} close={() => setEditing(undefined)}>
      <ChangeForm owner={owner} wallet={wallet} currency={currency} initial={editing.change} validate={(change) => {
        const changes = [...selected.changes];
        changes[editing.index] = change;
        return { ...selected, changes };
      }} submit={async (scenario) => { await save(scenario); setEditing(undefined); }} />
    </Dialog>}

    {promoting && selected && <Dialog title="Promote to plan" close={() => setPromoting(false)}>
      <Promote scenario={selected} wallet={wallet} currency={currency} submit={async (drafts) => {
        for (const draft of drafts) await submit(draft);
        setPromoting(false);
        openBills();
      }} />
    </Dialog>}
  </div>;
}

function LineageGraph({ rows, focus, ids, color, choose, toggle }: {
  rows: ReturnType<typeof lineage>; focus?: string; ids: string[]; color: (id: string) => string; choose: (id: string) => void; toggle: (id: string) => void;
}) {
  const step = 22;
  const height = 48;
  const depth = Math.max(...rows.map((row) => row.depth));
  const cx = (row: number) => 12 + rows[row].depth * step;
  const cy = (row: number) => row * height + height / 2;
  return <div className="lineage-graph" style={{ "--rail": `${24 + depth * step}px` } as React.CSSProperties}>
    <svg width={24 + depth * step} height={rows.length * height} aria-hidden="true">
      {rows.map((row, i) => i > 0 && <path key={i} className="lineage-edge" d={`M${cx(row.parent)},${cy(row.parent)} V${cy(i) - 10} Q${cx(row.parent)},${cy(i)} ${cx(row.parent) + 10},${cy(i)} H${cx(i)}`} />)}
      {rows.map((row, i) => {
        const id = row.scenario?.id ?? "baseline";
        const on = id === "baseline" || ids.includes(id);
        return <circle key={id} cx={cx(i)} cy={cy(i)} r={on ? 6 : 4.5} className={on ? "lineage-node on" : "lineage-node"} style={on ? { fill: color(id), stroke: color(id) } : undefined} />;
      })}
    </svg>
    <ol aria-label="Scenario lineage">{rows.map((row) => {
      const scenario = row.scenario;
      if (!scenario) return <li key="baseline"><span className="lineage-name">Current plan<small>Recorded plan · always compared</small></span></li>;
      const compared = ids.includes(scenario.id);
      return <li key={scenario.id} aria-current={focus === scenario.id ? "true" : undefined}>
        <button className="lineage-name" onClick={() => choose(scenario.id)}>{scenario.name}
          <small>{scenario.changes.length} {scenario.changes.length === 1 ? "change" : "changes"} · {scenario.refresh === "pinned" ? `pinned v${scenario.baseVersion}` : "live"}{scenario.archived ? " · archived" : ""}</small></button>
        <label className="check compare-check"><input type="checkbox" checked={compared} disabled={!compared && ids.length >= 4} onChange={() => toggle(scenario.id)} aria-label={`Compare ${scenario.name}`} />Compare</label>
      </li>;
    })}</ol>
  </div>;
}

function SeriesKey({ dash }: { dash: string }) {
  return <svg className="series-key" width="22" height="8" aria-hidden="true"><path d="M1,4H21" strokeDasharray={dash} className={dash === dashes[0] ? "" : "hypothetical"} /></svg>;
}

/** Every branch on one trajectory: the current plan solid, each scenario dotted in the hypothetical hue. */
function BranchChart({ branches, dash, currency }: { branches: Branch[]; dash: (id: string) => string; currency: Currency }) {
  const points = branches[0]?.points ?? [];
  const [cursor, setCursor] = useState(0);
  const index = Math.min(cursor, Math.max(0, points.length - 1));
  if (!points.length) return null;
  return <div className="branch-chart">
    <div className="chart-readout">
      <InstrumentLabel>{dateLabel(points[index].date)}</InstrumentLabel>
      <ul className="branch-readout">{branches.map((branch) => <li key={branch.id}><SeriesKey dash={dash(branch.id)} /><span>{branch.name}</span>
        <Figure value={cents(branch.points[index]?.balance ?? "0")} currency={currency} tone={branch.id === "baseline" ? undefined : "hypothetical"} /></li>)}</ul>
    </div>
    <ChartFrame label="Branch comparison" dates={points.map(({ date }) => date)} currency={currency} index={index} onIndex={setCursor} height={260} compactHeight={200}
      series={branches.map((branch) => ({ id: branch.id, label: branch.name, values: branch.points.map(({ balance }) => cents(balance)),
        line: branch.id === "baseline" ? "dashed" as const : "dotted" as const, tone: branch.id === "baseline" ? "text" as const : "hypothetical" as const, dash: dash(branch.id) }))}
      valueText={(i) => `${dateLabel(points[i].date)}: ${branches.map((branch) => `${branch.name} ${money(cents(branch.points[i]?.balance ?? "0"), currency)}`).join(", ")}`} />
  </div>;
}

function MetricsTable({ branches, dash, currency }: { branches: Branch[]; dash: (id: string) => string; currency: Currency }) {
  const base = branches[0].metrics;
  const rows: [string, (metrics: Branch["metrics"]) => string, ((metrics: Branch["metrics"]) => bigint)?][] = [
    ["Ending cash", (m) => money(cents(m.endingBalance), currency), (m) => cents(m.endingBalance)],
    ["Lowest cash", (m) => money(cents(m.lowestBalance), currency), (m) => cents(m.lowestBalance)],
    ["Days below zero", (m) => `${m.shortfallDays}${m.firstShortfall ? ` from ${dateLabel(m.firstShortfall, true)}` : ""}`],
    ["Runway", (m) => `${m.runwayDays} days`],
    ["Scenario debt", (m) => money(cents(m.debt), currency)],
    ["Net worth", (m) => money(cents(m.netWorth), currency), (m) => cents(m.netWorth)],
  ];
  return <div className="table-wrap"><table className="metrics-table">
    <thead><tr><th scope="col">Metric</th>{branches.map((branch) => <th key={branch.id} scope="col" className={branch.id === "baseline" ? undefined : "hypothetical-col"}><SeriesKey dash={dash(branch.id)} />{branch.name}</th>)}</tr></thead>
    <tbody>{rows.map(([label, show, value]) => <tr key={label}><th scope="row">{label}</th>{branches.map((branch, i) => {
      const delta = value && i > 0 ? value(branch.metrics) - value(base) : 0n;
      return <td key={branch.id} className={`figure${i > 0 ? " hypothetical-col" : ""}`}>{show(branch.metrics)}{delta !== 0n && <small className={delta < 0n ? "negative" : "positive"}>{delta > 0n ? "+" : ""}{money(delta, currency)}</small>}</td>;
    })}</tr>)}</tbody>
  </table></div>;
}

type Fields = Record<string, string>;
const kinds = Object.keys(changeNames) as ScenarioChange["kind"][];

/** Edits one scenario change. The server validates the result in a read-only evaluation before it is saved. */
export function ChangeForm({ owner, wallet, currency, initial, validate, submit }: {
  owner: string; wallet: Wallet; currency: Currency; initial?: ScenarioChange; validate: (change: ScenarioChange) => Scenario; submit: (scenario: Scenario) => Promise<void>;
}) {
  const today = dayKey();
  const plans = wallet.plans;
  const deposit = wallet.accounts.filter((account: Account) => account.currency === "CAD" && account.kind !== "credit");
  const [kind, setKind] = useState<ScenarioChange["kind"]>(initial?.kind ?? "purchase");
  const [fields, setFields] = useState<Fields>(() => ({
    description: initial?.description ?? "", date: initial?.date ?? addDays(today, 7), until: initial?.until ?? "", amount: initial?.amount ?? "",
    direction: initial?.direction ?? "expense", cadence: initial?.cadence ?? "monthly", employmentId: initial?.employmentId ?? plans.employments[0]?.id ?? "",
    obligationId: initial?.obligationId ?? plans.obligations[0]?.id ?? "", start: initial?.start ?? "09:00", end: initial?.end ?? "17:00",
    breakMinutes: String(initial?.breakMinutes ?? 30), downPayment: initial?.downPayment ?? "", annualRate: initial?.annualRate ?? "6.49", termMonths: String(initial?.termMonths ?? 60),
    employer: initial?.employment?.name ?? "", accountId: initial?.employment?.accountId ?? deposit[0]?.id ?? "", payType: initial?.employment?.payType ?? "hourly",
    rate: initial?.employment?.rates?.[0]?.amount ?? "", weeklyHours: initial?.employment?.weeklyHours ?? "40", replaces: initial?.replaces ?? "",
  }));
  const [days, setDays] = useState<number[]>(initial?.weekdays ?? [1, 3, 5]);
  const [shifts, setShifts] = useState(initial?.shifts?.map(({ date, start, end, breakMinutes }) => ({ date, start, end, breakMinutes })) ?? [{ date: addDays(today, 3), start: "09:00", end: "17:00", breakMinutes: 30 }]);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const set = (name: string) => (event: { target: { value: string } }) => setFields({ ...fields, [name]: event.target.value });
  const uses = (...list: ScenarioChange["kind"][]) => list.includes(kind);
  const field = (name: string, label: string, props: React.InputHTMLAttributes<HTMLInputElement> = {}) =>
    <label>{label}<input value={fields[name]} onChange={set(name)} {...props} /></label>;

  function build(): ScenarioChange {
    const f = fields;
    const change: ScenarioChange = { kind, ...(f.description.trim() ? { description: f.description.trim() } : {}) };
    if (kind !== "extra_shifts") change.date = f.date;
    if (uses("recurring", "fewer_shifts", "weekly_shifts") && f.until) change.until = f.until;
    if (uses("purchase", "income", "recurring", "raise", "loan") || (kind === "bill_change" && f.amount)) change.amount = f.amount.trim();
    if (kind === "recurring") Object.assign(change, { direction: f.direction, cadence: f.cadence });
    if (uses("end_job", "raise", "extra_shifts", "fewer_shifts", "weekly_shifts")) change.employmentId = f.employmentId;
    if (uses("fewer_shifts", "weekly_shifts")) change.weekdays = [...days].sort();
    if (kind === "weekly_shifts") Object.assign(change, { start: f.start, end: f.end, breakMinutes: Number(f.breakMinutes) || 0 });
    if (kind === "extra_shifts") change.shifts = shifts.map((shift) => ({ ...shift, id: "", employmentId: f.employmentId, source: "manual" as const }));
    if (kind === "loan") Object.assign(change, { ...(f.downPayment ? { downPayment: f.downPayment } : {}), annualRate: f.annualRate, termMonths: Number(f.termMonths) });
    if (kind === "bill_change") change.obligationId = f.obligationId;
    if (kind === "job") {
      change.employment = jobOffer({ id: initial?.employment?.id ?? crypto.randomUUID(), name: f.employer.trim(), accountId: f.accountId,
        payType: f.payType as "hourly" | "salary", rate: f.rate.trim(), weeklyHours: f.weeklyHours, start: f.date });
      if (f.replaces) change.replaces = f.replaces;
    }
    return change;
  }

  return <form className="stack-form change-form" onSubmit={async (event) => {
    event.preventDefault();
    setError("");
    setBusy(true);
    const scenario = validate(build());
    try {
      // A draft evaluation runs the server's validation without writing anything.
      await api<MultiverseResult>("multiverse/evaluate", { owner, body: { currency, anchorDate: today, days: 30, draft: scenario } });
      await submit(scenario);
    } catch (failure) { setError(failure instanceof Error ? failure.message : "Barya could not check this change."); }
    finally { setBusy(false); }
  }}>
    <label>Change<select value={kind} onChange={(event) => setKind(event.target.value as ScenarioChange["kind"])}>
      {kinds.map((item) => <option key={item} value={item}>{changeNames[item]}</option>)}</select></label>
    {field("description", "Description", { maxLength: 80, placeholder: "e.g. Gym membership" })}
    <div className="field-grid">
      {kind !== "extra_shifts" && field("date", kind === "job" ? "Start date" : kind === "end_job" ? "First day without the job" : uses("recurring", "weekly_shifts", "fewer_shifts", "raise", "bill_change") ? "From" : "Date", { type: "date", required: true })}
      {uses("recurring", "fewer_shifts", "weekly_shifts") && field("until", "Until (optional)", { type: "date" })}
      {uses("purchase", "income", "recurring", "raise", "loan", "bill_change") && field("amount", kind === "raise" ? "New rate (CAD)" : kind === "loan" ? `Price (${currency})` : kind === "bill_change" ? "New amount (blank removes the bill)" : `Amount (${currency})`, { inputMode: "decimal", placeholder: "0.00", required: kind !== "bill_change" })}
      {kind === "recurring" && <><label>Direction<select value={fields.direction} onChange={set("direction")}><option value="expense">Cost</option><option value="income">Income</option></select></label>
        <label>Repeats<select value={fields.cadence} onChange={set("cadence")}><option value="monthly">Monthly</option><option value="biweekly">Every two weeks</option><option value="weekly">Weekly</option></select></label></>}
      {uses("end_job", "raise", "extra_shifts", "fewer_shifts", "weekly_shifts") && <label>Employment<select value={fields.employmentId} onChange={set("employmentId")} required>
        {plans.employments.map((job) => <option key={job.id} value={job.id}>{job.name}</option>)}</select></label>}
      {kind === "bill_change" && <label>Bill<select value={fields.obligationId} onChange={set("obligationId")} required>
        {plans.obligations.map((bill) => <option key={bill.id} value={bill.id}>{bill.name}</option>)}</select></label>}
      {kind === "loan" && <>{field("downPayment", `Down payment (${currency})`, { inputMode: "decimal", placeholder: "0.00" })}
        {field("annualRate", "Annual rate (%)", { inputMode: "decimal" })}{field("termMonths", "Term (months)", { type: "number", min: 1, max: 120 })}</>}
      {kind === "weekly_shifts" && <>{field("start", "Start", { type: "time" })}{field("end", "End", { type: "time" })}{field("breakMinutes", "Unpaid break (min)", { type: "number", min: 0, max: 720 })}</>}
    </div>
    {kind === "job" && <fieldset className="change-group"><legend>Job</legend><div className="field-grid">
      {field("employer", "Employer", { required: true, maxLength: 80 })}
      <label>Paid into<select value={fields.accountId} onChange={set("accountId")}>{deposit.map((account) => <option key={account.id} value={account.id}>{account.name}</option>)}</select></label>
      <label>Pay<select value={fields.payType} onChange={set("payType")}><option value="hourly">Hourly</option><option value="salary">Salary</option></select></label>
      {field("rate", fields.payType === "salary" ? "Annual salary (CAD)" : "Hourly rate (CAD)", { inputMode: "decimal", required: true, placeholder: "0.00" })}
      {fields.payType === "salary" && field("weeklyHours", "Weekly hours", { inputMode: "decimal" })}
      <label>Replaces<select value={fields.replaces} onChange={set("replaces")}><option value="">Keep current jobs</option>
        {plans.employments.map((job) => <option key={job.id} value={job.id}>{job.name}</option>)}</select></label>
    </div><p className="form-note">Estimated as an Alberta job paid every two weeks, five days after each period. Hourly pay needs a weekly shift pattern change too.</p></fieldset>}
    {uses("fewer_shifts", "weekly_shifts") && <fieldset className="change-group"><legend>{kind === "fewer_shifts" ? "Stop working on" : "Work on"}</legend>
      <div className="day-picker">{weekdays.map((name, day) => <button key={name} type="button" aria-pressed={days.includes(day)}
        onClick={() => setDays(days.includes(day) ? days.filter((item) => item !== day) : [...days, day])}>{name}</button>)}</div></fieldset>}
    {kind === "extra_shifts" && <fieldset className="change-group"><legend>Extra shifts</legend>
      {shifts.map((shift, index) => <div key={index} className="field-grid shift-row">
        {(["date", "start", "end"] as const).map((name) => <label key={name}>{name === "date" ? "Date" : name === "start" ? "Start" : "End"}<input type={name === "date" ? "date" : "time"} value={shift[name]}
          onChange={(event) => setShifts(shifts.map((item, at) => at === index ? { ...item, [name]: event.target.value } : item))} /></label>)}
        <label>Break (min)<input type="number" min={0} max={720} value={shift.breakMinutes} onChange={(event) => setShifts(shifts.map((item, at) => at === index ? { ...item, breakMinutes: Number(event.target.value) } : item))} /></label>
      </div>)}
      <button type="button" className="text-button" onClick={() => setShifts([...shifts, { ...shifts.at(-1)!, date: addDays(shifts.at(-1)!.date, 1) }])}><Plus size={15} /> Another shift</button>
    </fieldset>}
    {error && <p className="field-error" role="alert">{error}</p>}
    <button className="button button-primary" disabled={busy}>{busy ? "Checking…" : "Save change"} <ArrowRight size={17} /></button>
  </form>;
}

function Promote({ scenario, wallet, currency, submit }: { scenario: Scenario; wallet: Wallet; currency: Currency; submit: (drafts: Draft[]) => Promise<void> }) {
  const paying = wallet.accounts.filter((account) => account.currency === currency && account.kind !== "credit");
  const [accountId, setAccountId] = useState(paying[0]?.id ?? "");
  const [busy, setBusy] = useState(false);
  const plan = promotion(scenario, wallet.plans, accountId, currency);
  const billsNeedAccount = scenario.changes.some((change) => change.kind === "purchase" || (change.kind === "recurring" && change.direction !== "income"));
  return <div className="stack-form promote">
    <p className="form-note">Promotion turns “{scenario.name}” into planned records. Plans shape the forecast; nothing is posted to your ledger, and the scenario stays as it is.</p>
    {billsNeedAccount && <label>New bills are paid from<select value={accountId} onChange={(event) => setAccountId(event.target.value)}>
      {paying.map((account) => <option key={account.id} value={account.id}>{account.name}</option>)}</select></label>}
    <h3>Barya will create</h3>
    {plan.created.length ? <ul className="promote-list">{plan.created.map((line) => <li key={line}>{line}</li>)}</ul> : <p className="empty">{plan.existing.length ? "Everything this scenario plans is already in your plan." : "Nothing in this scenario becomes a planned record."}</p>}
    {plan.existing.length > 0 && <><h3>Already in your plan</h3><ul className="promote-list muted">{plan.existing.map((line) => <li key={line}>{line}</li>)}</ul></>}
    {plan.skipped.length > 0 && <><h3>Stays hypothetical</h3><ul className="promote-list muted">{plan.skipped.map((line) => <li key={line}>{line}</li>)}</ul></>}
    <button className="button button-primary" disabled={busy || !plan.drafts.length || (billsNeedAccount && !accountId)} onClick={async () => {
      setBusy(true);
      try { await submit(plan.drafts); } finally { setBusy(false); }
    }}>Confirm and create {plan.drafts.length} {plan.drafts.length === 1 ? "record" : "records"}</button>
  </div>;
}
