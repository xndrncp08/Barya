"use client";

import { useState, type FormEvent } from "react";
import { useQuery } from "@tanstack/react-query";
import { Crosshair, Plus } from "lucide-react";
import type { components } from "../../../../packages/generated-clients/typescript/schema";
import { api, type Draft, type Mutation, type MultiverseResult, type Scenario, type Wallet } from "@/lib/model";
import { addDays } from "@/lib/intelligence";
import { updateRecord } from "@/lib/offline";
import { cents, dateLabel, dayKey, money } from "@/lib/money";
import { ChartFrame } from "../ui/chart";
import { Button, EmptyState } from "../ui/controls";
import { Figure } from "../ui/figure";
import { CountingFigure } from "../ui/counting";
import { Dialog } from "./forms";

type Goal = components["schemas"]["SavingsGoal"];
type Projection = components["schemas"]["GoalProjection"];

export function Goals({ owner, wallet, pending, offline, cached, submit }: {
  owner: string; wallet: Wallet; pending: Mutation[]; offline: boolean; cached?: MultiverseResult; submit: (draft: Draft) => Promise<void>;
}) {
  const [editor, setEditor] = useState<Goal>();
  const [preview, setPreview] = useState<Scenario>();
  const [error, setError] = useState("");
  const today = dayKey();
  const goals = new Map(wallet.plans.goals?.map((item) => [item.id, item]));
  for (const mutation of pending) {
    if (mutation.goal) goals.set(mutation.goal.id, mutation.goal);
    if (mutation.retire?.kind === "goal") goals.delete(mutation.retire.id);
  }
  const body = { currency: "CAD", anchorDate: today, days: 365, scenarioIds: [] } as const;
  const baseline = useQuery({
    queryKey: ["goals", owner, wallet.version, today],
    staleTime: 60_000,
    enabled: !offline && goals.size > 0,
    queryFn: async ({ signal }) => {
      const result = await api<MultiverseResult>("multiverse/evaluate", { owner, body, signal });
      await updateRecord(owner, (record) => record.wallet?.version === result.walletVersion ? { ...record, goalForecast: result } : record);
      return result;
    },
  });
  const whatIf = useQuery({
    queryKey: ["goals-preview", owner, wallet.version, today, preview],
    enabled: !offline && !!preview,
    queryFn: async ({ signal }) => {
      const result = await api<MultiverseResult>("multiverse/evaluate", { owner, body: { ...body, draft: preview }, signal });
      if (result.walletVersion !== wallet.version) throw new Error("Your wallet changed. Sync before comparing strategies.");
      return result;
    },
  });
  const current = baseline.data?.walletVersion === wallet.version ? baseline.data
    : cached?.walletVersion === wallet.version && (offline || cached.anchorDate === today) ? cached : undefined;
  const ordered = [...goals.values()].sort((a, b) => a.priority - b.priority || a.deadline.localeCompare(b.deadline));

  return <div className="goals">
    <section className="pane goal-intro">
      <div><h2>Savings goals</h2><p>Plan what to set aside from CAD cash. Contributions are virtual and leave room for scheduled bills.</p></div>
      <Button icon={Plus} onClick={() => setEditor({ id: crypto.randomUUID(), name: "", target: "", startDate: today, deadline: addDays(today, 90), priority: 3, strategy: "weekly" })}>New goal</Button>
    </section>
    {offline && <p className="notice">You can edit goals offline. Saved projections show their calculation date.</p>}
    {!offline && baseline.isError && <p role="alert">Savings projections are unavailable. <button className="inline-link" onClick={() => void baseline.refetch()}>Try again</button></p>}
    {error && <p className="field-error" role="alert">{error}</p>}
    {!ordered.length && <section className="goal-start"><EmptyState icon={Crosshair}>Set a target and choose how to fund it. Barya checks what fits around upcoming pay and bills.</EmptyState></section>}
    {ordered.map((goal) => {
      const queued = pending.some((m) => m.goal?.id === goal.id);
      const projection = queued ? undefined : current?.baseline.goals?.find((item) => item.id === goal.id);
      return <section className="pane goal-card" key={goal.id} aria-label={goal.name}>
        <header className="pane-head"><h2>{goal.name}</h2><Button variant="ghost" onClick={() => setEditor(goal)}>Edit goal</Button></header>
        <p className="goal-strategy">{money(cents(goal.target), "CAD")} by {dateLabel(goal.deadline)} · Priority {goal.priority} · {goal.strategy === "weekly" ? `${money(cents(goal.amount!), "CAD")} weekly` : `${goal.percent}% of net pay`}{goal.envelope && ` · ${goal.envelope} envelope`}</p>
        {queued ? <p className="goal-strategy" role="status">Waiting to sync</p> : projection && <GoalChart goal={projection} version={current!.walletVersion} calculated={current!.anchorDate} />}
      </section>;
    })}
    {editor && <Dialog title={goals.has(editor.id) ? "Edit goal" : "New savings goal"} close={() => setEditor(undefined)}>
      <GoalForm goal={editor} online={!offline} saved={goals.has(editor.id)} submit={submit}
        close={() => setEditor(undefined)} compare={(goal) => {
          setPreview({ id: crypto.randomUUID(), name: `${goal.name.slice(0, 64)} strategy`, baseVersion: wallet.version, refresh: "live", archived: false, changes: [], goal });
          setEditor(undefined);
        }} />
    </Dialog>}
    {preview && <Dialog title="Compare funding in Multiverse" close={() => setPreview(undefined)}>
      {whatIf.isError ? <p role="alert">{whatIf.error.message}</p> : !whatIf.data ? <p role="status">Comparing funding strategies…</p> : <>
        <GoalOutcomes current={whatIf.data.baseline.goals} projected={whatIf.data.branches[0]?.goals} />
        <Button onClick={async () => {
          try { await submit({ kind: "scenario", scenario: preview }); setPreview(undefined); }
          catch (problem) { setError(problem instanceof Error ? problem.message : "Could not save strategy."); setPreview(undefined); }
        }}>Save to Multiverse</Button>
      </>}
    </Dialog>}
  </div>;
}

function GoalChart({ goal, version, calculated }: { goal: Projection; version: number; calculated: string }) {
  const [selected, setSelected] = useState<number>();
  const dates = goal.points.map((p) => p.date);
  const amounts = goal.points.map((p) => cents(p.amount));
  const current = Math.min(selected ?? dates.length - 1, dates.length - 1);
  const deadline = dates.indexOf(goal.deadline);
  return <>
    <div className="goal-readout">
      <div><p className="inst">Estimated set-aside through {dateLabel(dates[current])}</p>{selected === undefined ? <CountingFigure value={amounts[current]} currency="CAD" size="xl" /> : <Figure value={amounts[current]} currency="CAD" size="xl" />}</div>
      <div><p className="inst">Projected completion</p><strong>{goal.completion ? dateLabel(goal.completion) : "Beyond this forecast"}</strong></div>
      {goal.requiredWeekly && <div><p className="inst">Needed each week</p><strong>{money(cents(goal.requiredWeekly), "CAD")}</strong></div>}
    </div>
    <ChartFrame label={`${goal.name} funding trajectory`} dates={dates} currency="CAD" index={current} onIndex={setSelected}
      compactHeight={166} height={220} annotation={deadline >= 0 ? { index: deadline, value: amounts[deadline], label: "Deadline" } : undefined} series={[
        { id: "funding", label: "Estimated funding", line: "dashed", values: amounts },
        { id: "target", label: "Target", line: "dotted", tone: "muted", values: dates.map(() => cents(goal.target)) },
      ]} valueText={(i) => `${dateLabel(dates[i])}: ${money(amounts[i], "CAD")} estimated`} />
    <p className="goal-strategy">{goal.shortfall && cents(goal.shortfall) > 0n && <strong>{money(cents(goal.shortfall), "CAD")} short by the deadline. </strong>}{goal.explanation} <span className="inst">Ledger v{version} · {dateLabel(calculated)}</span></p>
  </>;
}

export function GoalOutcomes({ current, projected }: { current?: Projection[]; projected?: Projection[] }) {
  if (!projected?.length) return null;
  return <ul className="goal-outcomes">{projected.map((goal) => {
    const before = current?.find((item) => item.id === goal.id);
    return <li key={goal.id}><strong>{goal.name}</strong><span>{before && `${before.completion ? dateLabel(before.completion) : "Beyond forecast"} → `}{goal.completion ? dateLabel(goal.completion) : "Beyond forecast"} · {money(cents(goal.projected), "CAD")} projected</span></li>;
  })}</ul>;
}

function GoalForm({ goal, online, saved, submit, close, compare }: {
  goal: Goal; online: boolean; saved: boolean; submit: (draft: Draft) => Promise<void>; close: () => void; compare: (goal: Goal) => void;
}) {
  const [form, setForm] = useState(goal);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const prepared: Goal = { ...form, name: form.name.trim(), envelope: form.envelope?.trim() || undefined,
      amount: form.strategy === "weekly" ? form.amount : undefined, percent: form.strategy === "payday" ? form.percent : undefined };
    if (prepared.deadline < prepared.startDate) { setError("Choose a deadline on or after the funding start date."); return; }
    if (!prepared.name || !/^\d+(?:\.\d{1,2})?$/.test(prepared.target) || cents(prepared.target) <= 0n || cents(prepared.target) > 10_000_000_000n ||
        (prepared.strategy === "weekly" && (!prepared.amount || !/^\d+(?:\.\d{1,2})?$/.test(prepared.amount) || cents(prepared.amount) <= 0n || cents(prepared.amount) > 10_000_000_000n))) {
      setError("Enter a name and positive amounts with at most two decimal places."); return;
    }
    const button = (event.nativeEvent as SubmitEvent).submitter as HTMLButtonElement | null;
    if (button?.value === "compare") { compare(prepared); return; }
    await send({ kind: "goal", goal: prepared });
  }
  async function send(draft: Draft) {
    setBusy(true);
    try { await submit(draft); close(); }
    catch (problem) { setError(problem instanceof Error ? problem.message : "The goal could not be saved."); }
    finally { setBusy(false); }
  }
  return <form className="stack-form" onSubmit={save}>
    <label>Goal name<input required maxLength={80} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
    <div className="field-grid">
      <label>Target (CAD)<input required inputMode="decimal" maxLength={12} value={form.target} onChange={(e) => setForm({ ...form, target: e.target.value })} /></label>
      <label>Deadline<input required type="date" min={form.startDate} value={form.deadline} onChange={(e) => setForm({ ...form, deadline: e.target.value })} /></label>
    </div>
    <div className="field-grid">
      <label>Priority<select value={form.priority} onChange={(e) => setForm({ ...form, priority: Number(e.target.value) })}>{[1, 2, 3, 4, 5].map((i) => <option key={i} value={i}>{i === 1 ? "1 · Highest" : i}</option>)}</select></label>
      <label>Funding strategy<select value={form.strategy} onChange={(e) => setForm({ ...form, strategy: e.target.value as Goal["strategy"] })}><option value="weekly">Weekly amount</option><option value="payday">Share of net pay</option></select></label>
    </div>
    {form.strategy === "weekly"
      ? <label>Weekly contribution (CAD)<input required inputMode="decimal" maxLength={12} value={form.amount ?? ""} onChange={(e) => setForm({ ...form, amount: e.target.value })} /></label>
      : <label>Share of net pay (%)<input required type="number" min={1} max={100} value={form.percent ?? ""} onChange={(e) => setForm({ ...form, percent: Number(e.target.value) })} /></label>}
    <label>Autopilot envelope (optional)<input maxLength={60} value={form.envelope ?? ""} onChange={(e) => setForm({ ...form, envelope: e.target.value })} /><span className="field-hint">Enter the envelope name as it appears in Autopilot.</span></label>
    {error && <p role="alert" className="field-error">{error}</p>}
    <div className="form-actions">
      {saved && <button type="button" className="text-button danger" disabled={busy} onClick={() => void send({ kind: "retire", retire: { kind: "goal", id: goal.id } })}>Remove goal</button>}
      <button className="button button-primary" disabled={busy}>Save goal</button>
      {online && <button className="button button-outline" disabled={busy} value="compare">Compare strategy</button>}
    </div>
  </form>;
}
