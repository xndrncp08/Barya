"use client";

import { useEffect, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { ArrowRight, Plus, ShieldCheck, Trash2 } from "lucide-react";
import { api, type Automation, type AutopilotResult, type AutopilotRun, type Draft, type Wallet } from "@/lib/model";
import { cents, dayKey, money } from "@/lib/money";
import { Figure, InstrumentLabel, UnitTag } from "../ui/figure";
import { EmptyState, Skeleton } from "../ui/controls";
import { Dialog } from "./forms";
import { reviewKey, reviewing, useAutopilot } from "./queries";

type Submit = (draft: Draft) => Promise<void>;
type Trigger = Automation["trigger"]["kind"];
type Condition = Automation["conditions"][number];
type Action = Automation["actions"][number];
const triggers: Record<Trigger, string> = {
  paycheque_reconciled: "A paycheque is confirmed", shift_changed: "My shifts change", transaction_recorded: "A transaction is recorded",
  bill_upcoming: "A bill is coming up", balance_below: "Projected cash falls below", savings_milestone: "Savings reach",
};
const actions: Record<Action["kind"], string> = {
  allocate: "Set money aside in an envelope", reserve_bills: "Reserve upcoming bills", categorize: "Categorize the transaction",
  summary: "Add a summary to the inbox", inbox_item: "Add an inbox item", notify: "Send a notification",
};
const ops: Record<Condition["op"], string> = { gt: "is more than", lt: "is less than", contains: "contains", equals: "is exactly" };
const cad = (value: string) => money(cents(value), "CAD");

export function describeRule(rule: Automation) {
  const when = `${triggers[rule.trigger.kind]}${rule.trigger.threshold ? ` ${cad(rule.trigger.threshold)}` : ""}${rule.trigger.kind === "bill_upcoming" ? ` within ${rule.trigger.days} days` : ""}`;
  const conditions = rule.conditions.map((c) => `${c.field} ${ops[c.op]} ${c.field === "amount" ? cad(c.value) : `“${c.value}”`}`).join(" and ");
  const then = rule.actions.map((a) => a.kind === "allocate" ? `set aside ${a.mode === "percent" ? `${a.amount}%` : cad(a.amount!)} in ${a.envelope}`
    : a.kind === "reserve_bills" ? `reserve bills due within ${a.days} days` : a.kind === "categorize" ? `categorize as ${a.category}`
    : a.kind === "summary" ? "add a summary" : `${a.kind === "notify" ? "notify" : "add to inbox"}: ${a.title}`).join(", then ");
  return `When ${when.charAt(0).toLowerCase()}${when.slice(1)}${conditions ? `, if ${conditions}` : ""}, ${then}.`;
}

export function Autopilot({ owner, wallet, offline, submit }: { owner: string; wallet: Wallet; offline: boolean; submit: Submit }) {
  const client = useQueryClient();
  const state = useAutopilot(owner, wallet.version, offline);
  const [editing, setEditing] = useState<Automation>();
  // A rule held on this device: enabled, but waiting for the person to confirm its first run.
  const [review, setReview] = useState(() => reviewing(owner));
  const [previewing, setPreviewing] = useState<string>();
  const [confirming, setConfirming] = useState(false);
  const [ran, setRan] = useState<AutopilotResult>();
  const [error, setError] = useState("");
  const rules = state.data?.rules ?? [];
  const shown = previewing ?? review;
  const pending = rules.find(({ id }) => id === shown);
  // A dry run of one named rule evaluates it even while it is off, and writes nothing.
  const preview = useQuery({
    queryKey: ["autopilot-preview", owner, shown, wallet.version],
    enabled: !!pending && !offline,
    queryFn: ({ signal }) => api<AutopilotResult>("autopilot/run", { owner, signal, body: { anchorDate: dayKey(), dryRun: true, automationId: shown } }),
  });
  const mark = (id?: string) => {
    try { if (id) localStorage.setItem(reviewKey(owner), id); else localStorage.removeItem(reviewKey(owner)); } catch { /* the review lasts this session */ }
    setReview(id);
  };
  const disable = async (rule: Automation) => {
    if (review === rule.id) mark(undefined);
    if (previewing === rule.id) setPreviewing(undefined);
    await submit({ kind: "automation", automation: { ...rule, enabled: false } });
  };
  async function run(automationId?: string) {
    setError("");
    try {
      const result = await api<AutopilotResult>("autopilot/run", { owner, body: { anchorDate: dayKey(), ...(automationId ? { automationId } : {}) } });
      mark(undefined);
      setPreviewing(undefined);
      setRan(result);
      await client.invalidateQueries({ queryKey: ["autopilot", owner] });
    } catch (failure) { setError(failure instanceof Error ? failure.message : "Autopilot could not run."); }
    finally { setConfirming(false); }
  }
  // Holds Autopilot on this device, enables the previewed rule, and runs it once the change has synced.
  async function enableAndRun(rule: Automation) {
    mark(rule.id);
    setConfirming(true);
    setRan(undefined);
    try { await submit({ kind: "automation", automation: { ...rule, enabled: true } }); }
    catch (failure) { setConfirming(false); setError(failure instanceof Error ? failure.message : "Barya could not enable this rule."); }
  }
  const ready = confirming && !!pending?.enabled;
  const target = ready ? pending?.id : undefined;
  useEffect(() => {
    if (!target) return;
    const timer = window.setTimeout(() => void run(target), 0);
    return () => window.clearTimeout(timer);
  }, [target]); // eslint-disable-line react-hooks/exhaustive-deps

  const blank = (): Automation => ({ id: crypto.randomUUID(), name: "", enabled: false, since: wallet.version, trigger: { kind: "paycheque_reconciled" }, conditions: [], actions: [{ kind: "allocate", envelope: "", mode: "percent", amount: "10" }] });
  const sample: Automation = { ...blank(), name: "Payday savings", actions: [{ kind: "allocate", envelope: "Savings", mode: "percent", amount: "10" }] };
  const fresh = state.data && !rules.length && !state.data.history.length && !state.data.envelopes.length;
  if (fresh) return <div className="autopilot">
    <section className="pane autopilot-start" aria-labelledby="rules-heading">
      <div className="start-copy">
        <h2 id="rules-heading">Rules</h2>
        <p>Autopilot never moves money and never creates ledger entries. A rule pairs a trigger with optional conditions and virtual actions: envelope allocations, categories and inbox messages. You preview every rule before it is enabled.</p>
        <div className="form-actions start-actions">
          <button className="button button-primary" onClick={() => setEditing(sample)}>Use this example</button>
          <button className="button button-outline" onClick={() => setEditing(blank())}><Plus size={16} strokeWidth={1.5} aria-hidden="true" /> New rule</button>
        </div>
      </div>
      <figure className="start-example">
        <figcaption className="inst">Example rule</figcaption>
        <ol className="rule-sentence">
          <li><span className="inst">When</span>a paycheque is confirmed</li>
          <li><span className="inst">If</span>always</li>
          <li><span className="inst">Then</span>set aside 10% in Savings</li>
        </ol>
        <p className="form-note">{describeRule(sample)}</p>
      </figure>
    </section>
    {editing && <Dialog title="New rule" close={() => setEditing(undefined)} className="dialog-wide">
      <RuleEditor initial={editing} version={wallet.version} submit={async (automation) => { await submit({ kind: "automation", automation }); setEditing(undefined); }} />
    </Dialog>}
  </div>;

  return <div className="autopilot">
    <p className="privacy-note"><ShieldCheck size={16} strokeWidth={1.5} aria-hidden="true" />Autopilot never moves money and never creates ledger entries. Its actions are virtual: envelope allocations, categories and inbox messages. Enabled rules run after each sync while Barya is open, and each event runs a rule only once.</p>

    <section className="pane autopilot-rules" aria-labelledby="rules-heading">
      <header className="pane-head"><h2 id="rules-heading">Rules</h2>
        <button className="button button-outline" onClick={() => setEditing(blank())}><Plus size={16} strokeWidth={1.5} aria-hidden="true" /> New rule</button></header>
      {!state.data ? (offline || state.isError ? <EmptyState>{offline ? "Reconnect to manage Autopilot." : state.error?.message}</EmptyState> : <Skeleton lines={3} label="Loading rules" />) :
        !rules.length ? <EmptyState>No rules yet. A rule pairs a trigger with optional conditions and one or more actions.</EmptyState> :
        <ul className="rule-list">{rules.map((rule) => <li key={rule.id} className={rule.enabled ? "enabled" : "disabled"}>
          <span className={`rule-state ${rule.enabled ? "on" : ""}`}>{review === rule.id ? "In review" : rule.enabled ? "Enabled" : "Off"}</span>
          <div><strong>{rule.name}</strong><small>{describeRule(rule)}</small></div>
          <span className="rule-actions">
            <button className="text-button" onClick={() => setEditing(rule)}>Edit</button>
            {rule.enabled ? <button className="text-button" onClick={() => void disable(rule)}>Turn off</button>
              : <button className="button button-outline" onClick={() => { setPreviewing(rule.id); setRan(undefined); }} aria-pressed={previewing === rule.id}>Preview</button>}
          </span>
        </li>)}</ul>}
    </section>

    {shown && pending && <section className="pane autopilot-review" aria-labelledby="review-heading">
      <header className="pane-head"><h2 id="review-heading">Dry run: {pending.name}</h2><UnitTag tone="hypothetical">Preview · writes nothing</UnitTag></header>
      {confirming ? <p role="status" className="form-note">Enabling the rule on Barya, then running it once. This device holds Autopilot until it finishes.</p> :
        !preview.data ? <Skeleton lines={2} label="Previewing the rule" /> : <>
        <p className="form-note">{preview.data.runs.length ? `If you ${pending.enabled ? "keep" : "enable"} this rule, it runs ${preview.data.runs.length} ${preview.data.runs.length === 1 ? "time" : "times"} now:` : "Nothing matches this rule yet. It will run when a matching event happens."}</p>
        <RunList runs={preview.data.runs} />
        <div className="form-actions">
          {pending.enabled ? <>
            <button className="text-button" onClick={() => void disable(pending)}>Turn off instead</button>
            <button className="button button-primary" onClick={() => void run(pending.id)}>Keep enabled and run <ArrowRight size={16} aria-hidden="true" /></button>
          </> : <>
            <button className="text-button" onClick={() => setPreviewing(undefined)}>Close preview</button>
            <button className="button button-primary" onClick={() => void enableAndRun(pending)}>Enable and run <ArrowRight size={16} aria-hidden="true" /></button>
          </>}
        </div>
      </>}
    </section>}
    {error && <p className="field-error" role="alert">{error}</p>}
    {ran && <p className="form-note" role="status">Autopilot ran {ran.runs.length} {ran.runs.length === 1 ? "time" : "times"} at ledger version {ran.walletVersion}.</p>}

    <div className="autopilot-grid">
      <section className="pane autopilot-envelopes" aria-labelledby="envelopes-heading">
        <header className="pane-head"><h2 id="envelopes-heading">Envelopes</h2><InstrumentLabel>Virtual allocations</InstrumentLabel></header>
        {state.data?.envelopes.length ? <ul className="bill-list">{state.data.envelopes.map((envelope) => <li key={envelope.name}>
          <div><strong>{envelope.name}</strong><small>Set aside by Autopilot; your account balances are unchanged</small></div><Figure value={cents(envelope.amount)} currency="CAD" /></li>)}</ul>
          : <EmptyState>Allocations from successful runs add up here.</EmptyState>}
      </section>

      <section className="pane autopilot-history" aria-labelledby="history-heading">
        <header className="pane-head"><h2 id="history-heading">History</h2>
          <button className="text-button" disabled={!rules.some((rule) => rule.enabled) || !!review || offline} onClick={() => void run()}>Run now</button></header>
        {state.data?.history.length ? <RunList runs={state.data.history} /> : <EmptyState>No runs yet.</EmptyState>}
      </section>
    </div>

    {editing && <Dialog title={rules.some(({ id }) => id === editing.id) ? "Edit rule" : "New rule"} close={() => setEditing(undefined)} className="dialog-wide">
      <RuleEditor initial={editing} version={wallet.version} submit={async (automation) => { await submit({ kind: "automation", automation }); setEditing(undefined); }} />
    </Dialog>}
  </div>;
}

function RunList({ runs }: { runs: AutopilotRun[] }) {
  return <ol className="run-list">{runs.map((run) => <li key={`${run.id}-${run.revision}`} className={`run-${run.status}`}>
    <div><strong>{run.automation}</strong><small>{run.trigger}{run.revision ? ` · version ${run.revision}` : ""}</small>
      {run.status === "failed" && <small className="field-error">Failed: {run.error}</small>}</div>
    <ul>{run.records.map((record, index) => <li key={index}>{record.kind === "allocation" ? `${record.envelope}: ${cad(record.amount!)}` : record.kind === "category" ? `Categorized as ${record.category}` : `${record.title}${record.detail ? ` · ${record.detail}` : ""}`}</li>)}</ul>
    <span className={`rule-state ${run.status === "succeeded" ? "on" : "failed"}`}>{run.status === "succeeded" ? "Succeeded" : "Failed"}</span>
  </li>)}</ol>;
}

function RuleEditor({ initial, version, submit }: { initial: Automation; version: number; submit: (automation: Automation) => Promise<void> }) {
  const [rule, setRule] = useState(initial);
  const [history, setHistory] = useState(initial.since === 0);
  const [error, setError] = useState("");
  const update = (patch: Partial<Automation>) => setRule({ ...rule, ...patch });
  const setAction = (index: number, patch: Partial<Action>) => update({ actions: rule.actions.map((item, at) => at === index ? { ...item, ...patch } : item) });
  const setCondition = (index: number, patch: Partial<Condition>) => update({ conditions: rule.conditions.map((item, at) => at === index ? { ...item, ...patch } : item) });
  const trigger = rule.trigger.kind;
  return <form className="stack-form rule-editor" onSubmit={async (event) => {
    event.preventDefault();
    setError("");
    try { await submit({ ...rule, name: rule.name.trim(), since: history ? 0 : rule.since ?? version }); }
    catch (failure) { setError(failure instanceof Error ? failure.message : "Barya could not save this rule."); }
  }}>
    <label>Rule name<input required maxLength={80} value={rule.name} onChange={(event) => update({ name: event.target.value })} placeholder="e.g. Payday split" /></label>
    <fieldset className="rule-step"><legend>When</legend>
      <label>Trigger<select value={trigger} onChange={(event) => {
        const kind = event.target.value as Trigger;
        update({ trigger: { kind, ...(kind === "bill_upcoming" ? { days: 7 } : kind === "balance_below" || kind === "savings_milestone" ? { threshold: "500.00" } : {}) } });
      }}>{Object.entries(triggers).map(([value, label]) => <option key={value} value={value}>{label}</option>)}</select></label>
      {trigger === "bill_upcoming" && <label>Days ahead<input type="number" min={1} max={30} value={rule.trigger.days ?? 7} onChange={(event) => update({ trigger: { ...rule.trigger, days: Number(event.target.value) } })} /></label>}
      {(trigger === "balance_below" || trigger === "savings_milestone") && <label>Amount (CAD)<input inputMode="decimal" value={rule.trigger.threshold ?? ""} onChange={(event) => update({ trigger: { ...rule.trigger, threshold: event.target.value.trim() } })} /></label>}
      <label className="check"><input type="checkbox" checked={history} onChange={(event) => setHistory(event.target.checked)} />Include events already in my ledger</label>
    </fieldset>
    <fieldset className="rule-step"><legend>If</legend>
      {!rule.conditions.length && <p className="form-note">Always, unless you add a condition.</p>}
      {rule.conditions.map((condition, index) => <div key={index} className="rule-row">
        <label>Field<select value={condition.field} onChange={(event) => setCondition(index, { field: event.target.value as Condition["field"], op: event.target.value === "amount" ? "gt" : "contains" })}>
          <option value="amount">Amount</option><option value="description">Description</option></select></label>
        <label>Test<select value={condition.op} onChange={(event) => setCondition(index, { op: event.target.value as Condition["op"] })}>
          {(condition.field === "amount" ? ["gt", "lt"] as const : ["contains", "equals"] as const).map((op) => <option key={op} value={op}>{ops[op]}</option>)}</select></label>
        <label>Value<input required value={condition.value} inputMode={condition.field === "amount" ? "decimal" : undefined} onChange={(event) => setCondition(index, { value: event.target.value })} /></label>
        <button type="button" className="icon-button" aria-label={`Remove condition ${index + 1}`} onClick={() => update({ conditions: rule.conditions.filter((_, at) => at !== index) })}><Trash2 size={15} /></button>
      </div>)}
      <button type="button" className="text-button" disabled={rule.conditions.length >= 8} onClick={() => update({ conditions: [...rule.conditions, { field: "description", op: "contains", value: "" }] })}><Plus size={15} /> Add condition</button>
    </fieldset>
    <fieldset className="rule-step"><legend>Then</legend>
      {rule.actions.map((action, index) => <div key={index} className="rule-row">
        <label>Action<select value={action.kind} onChange={(event) => {
          const kind = event.target.value as Action["kind"];
          setAction(index, kind === "allocate" ? { kind, envelope: "", mode: "percent", amount: "10" } : kind === "reserve_bills" ? { kind, days: 14 } : { kind });
        }}>{Object.entries(actions).map(([value, label]) => <option key={value} value={value}>{label}</option>)}</select></label>
        {action.kind === "allocate" && <>
          <label>Envelope<input required maxLength={60} value={action.envelope ?? ""} onChange={(event) => setAction(index, { envelope: event.target.value })} /></label>
          <label>As<select value={action.mode} onChange={(event) => setAction(index, { mode: event.target.value as Action["mode"] })}><option value="percent">Percent of the event</option><option value="fixed">Fixed amount</option></select></label>
          <label>{action.mode === "percent" ? "Percent" : "Amount (CAD)"}<input required inputMode="decimal" value={action.amount ?? ""} onChange={(event) => setAction(index, { amount: event.target.value.trim() })} /></label>
        </>}
        {action.kind === "reserve_bills" && <label>Bills due within (days)<input type="number" min={1} max={31} value={action.days ?? 14} onChange={(event) => setAction(index, { days: Number(event.target.value) })} /></label>}
        {action.kind === "categorize" && <label>Category<input required maxLength={40} value={action.category ?? ""} onChange={(event) => setAction(index, { category: event.target.value })} /></label>}
        {(action.kind === "inbox_item" || action.kind === "notify") && <label>Message<input required maxLength={120} value={action.title ?? ""} onChange={(event) => setAction(index, { title: event.target.value })} /></label>}
        {rule.actions.length > 1 && <button type="button" className="icon-button" aria-label={`Remove action ${index + 1}`} onClick={() => update({ actions: rule.actions.filter((_, at) => at !== index) })}><Trash2 size={15} /></button>}
      </div>)}
      <button type="button" className="text-button" disabled={rule.actions.length >= 8} onClick={() => update({ actions: [...rule.actions, { kind: "summary" }] })}><Plus size={15} /> Add action</button>
    </fieldset>
    <p className="form-note">{describeRule({ ...rule, name: rule.name || "This rule" })} Saving keeps the rule {rule.enabled ? "enabled" : "off"}; preview it to see what it would do before enabling.</p>
    {error && <p className="field-error" role="alert">{error}</p>}
    <button className="button button-primary">Save rule <ArrowRight size={17} /></button>
  </form>;
}
