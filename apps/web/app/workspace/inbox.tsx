"use client";

import { useState } from "react";
import {
  AlarmClock, ArrowRight, Info, TriangleAlert, BellRing, CalendarClock, CircleAlert, CloudUpload, FileText, Landmark, ReceiptText, SlidersHorizontal, Workflow,
} from "lucide-react";
import type { Draft, Entry, Finding, Inbox, SentinelPreferences, Wallet } from "@/lib/model";
import type { Pending } from "@/lib/offline";
import { cents, dateLabel, dayKey, money, proseDates } from "@/lib/money";
import { addDays } from "@/lib/intelligence";
import { Provenance } from "../ui/figure";
import { Dialog } from "./forms";
import { ReviewRow } from "./paycheques";

type Submit = (draft: Draft) => Promise<void>;
export type Go = (destination: "future" | "decisions" | "paycheques" | "work") => void;
const severities = [
  { key: "critical", title: "Needs action" },
  { key: "warning", title: "Worth checking" },
  { key: "info", title: "For your information" },
] as const;
const severityIcons = { critical: CircleAlert, warning: TriangleAlert, info: Info } as const;
const severityLabels = { critical: "Action", warning: "Check", info: "Note" } as const;
const confidenceNames: Record<Finding["confidence"], string> = { certain: "Certain", likely: "Likely", possible: "Possible" };
const ruleNames: Record<SentinelPreferences["disabled"][number], string> = {
  missing_paycheque: "Missing paycheques", payroll_discrepancy: "Pay that differs from the estimate", cash_shortfall: "Low or negative cash ahead",
  duplicate_charge: "Possible duplicate charges", subscription_increase: "Subscription price increases", large_recurring: "Large recurring costs",
  unusual_spending: "Unusual spending", income_change: "Changes to expected income",
};
const cad = (value: string) => money(cents(value), "CAD");
const signed = (value: string) => `${cents(value) > 0n ? "+" : ""}${cad(value)}`;

/** Finding statuses with this device's queued decisions applied, so a dismissal shows before it syncs. */
export function decided(inbox: Inbox | undefined, queue: Pending[]) {
  const queued = new Map(queue.flatMap(({ mutation }) => mutation.alert ? [[mutation.alert.fingerprint, mutation.alert] as const] : []));
  return (inbox?.findings ?? []).map((finding) => {
    const alert = queued.get(finding.fingerprint);
    return alert ? { ...finding, status: alert.status, snoozedUntil: alert.until } : finding;
  });
}

/** Decisions waiting for the person: open findings, paycheques to confirm and a blocked sync. */
export function attention(inbox: Inbox | undefined, queue: Pending[]) {
  return decided(inbox, queue).filter((finding) => finding.status === "open").length + (inbox?.paycheques.length ?? 0) + (queue[0]?.issue ? 1 : 0);
}

export function InboxView({ inbox, loading, failed, wallet, queue, labels, submit, go, chooseEntry, review }: {
  inbox?: Inbox; loading: boolean; failed: boolean; wallet: Wallet; queue: Pending[]; labels: string[]; submit: Submit; go: Go;
  chooseEntry: (entry: Entry) => void; review: (decision: "retry" | "discard") => void;
}) {
  const today = dayKey();
  // Decisions made here stay applied until the inbox is read at a later version, so nothing flickers back.
  const [local, setLocal] = useState<Map<string, { status: Finding["status"]; until?: string; at: number }>>(new Map());
  const findings = decided(inbox, queue).map((finding) => {
    const mine = local.get(finding.fingerprint);
    return mine && inbox && inbox.walletVersion <= mine.at ? { ...finding, status: mine.status, snoozedUntil: mine.until } : finding;
  });
  const open = findings.filter((finding) => finding.status === "open");
  const closed = findings.filter((finding) => finding.status !== "open");
  // Until the person chooses, the first open finding is expanded, including when the inbox loads after the view.
  const [picked, setExpanded] = useState<string | null>();
  if (picked === undefined && open.length) setExpanded(open[0].fingerprint);
  const expanded = picked ?? undefined;
  const [selected, setSelected] = useState<Set<string>>(new Set());
  const [settings, setSettings] = useState(false);
  const [sent, setSent] = useState<Set<string>>(new Set());
  const entries = new Map(wallet.entries.map((entry) => [entry.id, entry]));
  const decide = (finding: Finding, status: "dismissed" | "snoozed" | "resolved" | "open") => {
    const until = status === "snoozed" ? addDays(today, 7) : undefined;
    setLocal((current) => new Map(current).set(finding.fingerprint, { status, until, at: inbox?.walletVersion ?? 0 }));
    return submit({ kind: "alert", alert: { fingerprint: finding.fingerprint, status, ...(until ? { until } : {}) } });
  };
  const infoOpen = open.filter((finding) => finding.severity === "info");
  const chosen = infoOpen.filter((finding) => selected.has(finding.fingerprint));
  const paycheques = inbox?.paycheques ?? [];
  const sections = [
    ...(queue.length ? [{ id: "inbox-device", label: "On this device", count: queue.length }] : []),
    ...severities.map(({ key, title }) => ({ id: `inbox-${key}`, label: title, count: open.filter((finding) => finding.severity === key).length })),
    { id: "inbox-paycheques", label: "Paycheques", count: paycheques.length },
    { id: "inbox-bills", label: "Bills this week", count: inbox?.bills.length ?? 0 },
    { id: "inbox-autopilot", label: "Autopilot", count: inbox?.automations?.length ?? 0 },
  ];
  const summary = !inbox ? (failed ? "Reconnect to see Sentinel findings. Changes saved on this device are listed below." : "Checking your plan for anything that needs you…")
    : open.length + paycheques.length === 0 ? "Nothing needs a decision right now." :
      [open.length && `${open.length} ${open.length === 1 ? "finding" : "findings"} to review`, paycheques.length && `${paycheques.length} ${paycheques.length === 1 ? "paycheque" : "paycheques"} to confirm`].filter(Boolean).join(" · ");

  return <div className="inbox">
    <header className="inbox-head">
      <div><p className="eyebrow">Sentinel · {inbox ? `ledger version ${inbox.walletVersion}` : "inbox"}</p><h2 aria-live="polite">{summary}</h2></div>
      <button className="button button-outline" onClick={() => setSettings(true)} disabled={!inbox}><SlidersHorizontal size={16} /> Sentinel settings</button>
    </header>
    <nav className="inbox-rail" aria-label="Inbox sections">{sections.map((section) => <button key={section.id} type="button"
      onClick={() => document.getElementById(section.id)?.scrollIntoView({ behavior: matchMedia("(prefers-reduced-motion: reduce)").matches ? "auto" : "smooth", block: "start" })}>
      <span>{section.label}</span><span className="figure">{section.count}</span></button>)}</nav>

    <div className="inbox-stream">
      {queue.length > 0 && <section id="inbox-device" className="inbox-group" aria-labelledby="device-heading">
        <h3 id="device-heading"><CloudUpload size={16} aria-hidden="true" /> On this device</h3>
        <ul className="local-list">{queue.map((item, index) => <li key={item.mutation.id} className={item.issue ? "blocked" : undefined}>
          <span><strong>{labels[index]}</strong><small>{item.issue ? item.issue.message : index === 0 ? "Sending to Barya" : "Waiting to sync"}</small></span>
          {index === 0 && item.issue && <span className="local-actions">
            {item.issue.code === "version_conflict" && <button className="text-button" onClick={() => review("retry")}>Apply to latest ledger</button>}
            <button className="text-button danger" onClick={() => review("discard")}>Discard change</button>
          </span>}
        </li>)}</ul>
      </section>}

      {loading && !inbox && <p className="empty" role="status">Reading your plan…</p>}
      {severities.map(({ key, title }) => {
        const group = open.filter((finding) => finding.severity === key);
        if (!group.length) return null;
        return <section key={key} id={`inbox-${key}`} className={`inbox-group severity-${key}`} aria-labelledby={`${key}-heading`}>
          <h3 id={`${key}-heading`}><span className="severity-mark" aria-hidden="true" />{title}<span className="figure muted">{group.length}</span></h3>
          {key === "info" && group.length > 1 && <div className="bulk-bar">
            <label className="check"><input type="checkbox" checked={chosen.length === group.length} onChange={(event) =>
              setSelected(new Set(event.target.checked ? group.map(({ fingerprint }) => fingerprint) : []))} />Select all</label>
            <button className="text-button" disabled={!chosen.length} onClick={async () => {
              for (const finding of chosen) await decide(finding, "dismissed");
              setSelected(new Set());
            }}>Dismiss {chosen.length || ""} selected</button>
          </div>}
          <ol className="finding-list">{group.map((finding) => <FindingRow key={finding.fingerprint} finding={finding} entries={entries}
            open={expanded === finding.fingerprint} toggle={() => setExpanded(expanded === finding.fingerprint ? null : finding.fingerprint)}
            selectable={key === "info"} selected={selected.has(finding.fingerprint)} select={(on) => {
              const next = new Set(selected);
              if (on) next.add(finding.fingerprint); else next.delete(finding.fingerprint);
              setSelected(next);
            }}
            decide={(status) => decide(finding, status)} go={go} chooseEntry={chooseEntry} />)}</ol>
        </section>;
      })}

      {paycheques.length > 0 && <section id="inbox-paycheques" className="inbox-group" aria-labelledby="paycheque-heading">
        <h3 id="paycheque-heading"><ReceiptText size={16} aria-hidden="true" /> Paycheques to confirm</h3>
        <ol className="review-list inbox-reviews">{paycheques.map((item) => {
          const key = `${item.employmentId}:${item.periodEnd}`;
          const act = async (draft: Draft) => { setSent(new Set(sent).add(key)); await submit(draft); };
          return <ReviewRow key={key} item={item} entries={entries} busy={sent.has(key)} employers={wallet.plans.employments.length} explain={false}
            confirm={(candidate, decision) => act({ kind: "reconciliation", reconciliation: {
              id: crypto.randomUUID(), employmentId: item.employmentId, periodEnd: item.periodEnd, decision, entryIds: candidate.entryIds,
            } })}
            undo={(id) => act({ kind: "retire", retire: { kind: "reconciliation", id } })} />;
        })}</ol>
      </section>}

      {(inbox?.bills.length ?? 0) > 0 && <section id="inbox-bills" className="inbox-group" aria-labelledby="bills-heading">
        <h3 id="bills-heading"><CalendarClock size={16} aria-hidden="true" /> Bills due in 7 days</h3>
        <ul className="record-list">{inbox!.bills.map((bill) => <li key={`${bill.id}-${bill.date}`}>
          <button className="record" onClick={() => go("future")}><Landmark size={16} aria-hidden="true" />
            <span><strong>{bill.description}</strong><small>Due {dateLabel(bill.date)} · planned</small></span>
            <span className="figure">{cad(bill.amount)}</span></button>
        </li>)}</ul>
      </section>}

      {(inbox?.automations?.length ?? 0) > 0 && <section id="inbox-autopilot" className="inbox-group" aria-labelledby="autopilot-heading">
        <h3 id="autopilot-heading"><Workflow size={16} aria-hidden="true" /> From Autopilot</h3>
        <ul className="record-list">{inbox!.automations!.map((message, index) => <li key={`${message.title}-${index}`} className="message">
          {message.notify ? <BellRing size={16} aria-label="Notification" /> : <Workflow size={16} aria-hidden="true" />}
          <span><strong>{message.title}</strong>{message.detail && <small>{message.detail}</small>}</span>
        </li>)}</ul>
      </section>}

      {inbox && !open.length && !paycheques.length && !queue.length && <p className="inbox-clear">You’re up to date. Sentinel rechecks whenever your ledger or plans change.</p>}

      {closed.length > 0 && <details className="inbox-closed">
        <summary>Dismissed and snoozed <span className="figure muted">{closed.length}</span></summary>
        <ul className="record-list">{closed.map((finding) => <li key={finding.fingerprint} className="message">
          {finding.status === "snoozed" ? <AlarmClock size={16} aria-hidden="true" /> : <CircleAlert size={16} aria-hidden="true" />}
          <span><strong>{proseDates(finding.title)}</strong><small>{finding.status === "snoozed" ? `Snoozed until ${dateLabel(finding.snoozedUntil ?? today)}` : finding.status === "resolved" ? "Resolved" : "Dismissed"}</small></span>
          <button className="text-button" onClick={() => void decide(finding, "open")}>Reopen</button>
        </li>)}</ul>
      </details>}
      {inbox && <p className="form-note">Sentinel reads posted entries, plans, a 60-day forecast and paycheque review at one ledger version. It reports observations; it never changes your ledger. <Provenance items={[["Ledger version", `v${inbox.walletVersion}`], ["Calculation", inbox.calculationVersion]]} /></p>}
    </div>

    {settings && inbox && <Dialog title="Sentinel settings" close={() => setSettings(false)}>
      <Preferences current={inbox.preferences} submit={async (preferences) => { await submit({ kind: "preferences", preferences }); setSettings(false); }} />
    </Dialog>}
  </div>;
}

function FindingRow({ finding, entries, open, toggle, selectable, selected, select, decide, go, chooseEntry }: {
  finding: Finding; entries: Map<string, Entry>; open: boolean; toggle: () => void; selectable: boolean; selected: boolean; select: (on: boolean) => void;
  decide: (status: "dismissed" | "snoozed" | "resolved") => Promise<void>; go: Go; chooseEntry: (entry: Entry) => void;
}) {
  const body = `finding-${finding.fingerprint.replace(/[^a-z0-9]/gi, "-")}`;
  const entry = finding.records.map((record) => record.id && entries.get(record.id)).find(Boolean) || undefined;
  const run = (kind: Finding["actions"][number]["kind"]) => {
    switch (kind) {
      case "dismiss": return void decide("dismissed");
      case "resolve": return void decide("resolved");
      case "snooze": return void decide("snoozed");
      case "open_forecast": return go("future");
      case "decision": return go("decisions");
      case "edit_employment": return go("work");
      case "review_entry": return entry ? chooseEntry(entry) : undefined;
      default: return go("paycheques");
    }
  };
  const actions = [...finding.actions];
  if (!actions.some(({ kind }) => kind === "snooze")) actions.push({ kind: "snooze", label: "Snooze 7 days" });
  if (!actions.some(({ kind }) => kind === "dismiss")) actions.push({ kind: "dismiss", label: "Dismiss" });
  const Severity = severityIcons[finding.severity];
  return <li className={`finding severity-${finding.severity}`}>
    <div className="finding-line">
      <span className="finding-status"><Severity size={14} strokeWidth={1.5} aria-hidden="true" />{severityLabels[finding.severity]}</span>
      {selectable && <input type="checkbox" className="finding-select" checked={selected} onChange={(event) => select(event.target.checked)} aria-label={`Select “${proseDates(finding.title)}”`} />}
      <button className="finding-toggle" aria-expanded={open} aria-controls={body} onClick={toggle}>
        <span className="finding-title">{proseDates(finding.title)}</span>
        <span className="finding-meta">{confidenceNames[finding.confidence]}{finding.impact && <> · <span className={`figure ${cents(finding.impact) < 0n ? "negative" : ""}`}>{signed(finding.impact)}</span></>}</span>
      </button>
    </div>
    {open && <div className="finding-body" id={body}>
      <dl className="finding-facts">
        <div><dt>What happened</dt><dd>{proseDates(finding.title)}</dd></div>
        <div><dt>Why it matters</dt><dd>{proseDates(finding.why)}</dd></div>
        {finding.impact && <div><dt>Impact</dt><dd className="figure">{signed(finding.impact)}</dd></div>}
        <div><dt>Confidence</dt><dd>{confidenceNames[finding.confidence]}. {proseDates(finding.limitations)}</dd></div>
      </dl>
      {finding.records.length > 0 && <ul className="record-previews" aria-label="Records">{finding.records.map((record, index) => {
        const linked = record.id ? entries.get(record.id) : undefined;
        const open = linked ? () => chooseEntry(linked) : record.kind === "obligation" ? () => go("future") : ["paycheque", "statement"].includes(record.kind) ? () => go("paycheques") : undefined;
        const content = <>{record.kind === "statement" ? <FileText size={15} aria-hidden="true" /> : <ReceiptText size={15} aria-hidden="true" />}
          <span><strong>{proseDates(record.description)}</strong><small>{[recordNames[record.kind] ?? record.kind, record.date && dateLabel(record.date)].filter(Boolean).join(" · ")}</small></span>
          {record.amount && <span className="figure">{cad(record.amount)}</span>}</>;
        return <li key={`${record.kind}-${record.id ?? ""}-${index}`}>{open ? <button className="record" onClick={open}>{content}<ArrowRight size={14} aria-hidden="true" /></button> : <span className="record">{content}</span>}</li>;
      })}</ul>}
      <div className="finding-actions">{actions.map((action) => <button key={action.kind}
        className={action.kind === "dismiss" || action.kind === "snooze" || action.kind === "resolve" ? "text-button" : "button button-outline"}
        onClick={() => run(action.kind)} disabled={action.kind === "review_entry" && !entry}>{action.label}</button>)}</div>
    </div>}
  </li>;
}

const recordNames: Record<string, string> = {
  paycheque: "Estimated paycheque", paycheck: "Paycheque estimate", deposit: "Deposit", entry: "Ledger entry", statement: "Pay statement",
  obligation: "Planned bill", scheduled: "Posted entry",
};

function Preferences({ current, submit }: { current: SentinelPreferences; submit: (preferences: SentinelPreferences) => Promise<void> }) {
  const [disabled, setDisabled] = useState(new Set(current.disabled));
  const [threshold, setThreshold] = useState(current.lowBalance ?? "");
  const [error, setError] = useState("");
  return <form className="stack-form" onSubmit={async (event) => {
    event.preventDefault();
    if (threshold && !/^\d{1,10}(\.\d{1,2})?$/.test(threshold)) return setError("Enter a threshold of zero or more with up to two decimal places.");
    try { await submit({ disabled: [...disabled], ...(threshold ? { lowBalance: threshold } : {}) }); }
    catch (failure) { setError(failure instanceof Error ? failure.message : "Barya could not save these settings."); }
  }}>
    <fieldset className="rule-toggles"><legend>Watch for</legend>
      {(Object.keys(ruleNames) as (keyof typeof ruleNames)[]).map((rule) => <label key={rule} className="check">
        <input type="checkbox" checked={!disabled.has(rule)} onChange={(event) => {
          const next = new Set(disabled);
          if (event.target.checked) next.delete(rule); else next.add(rule);
          setDisabled(next);
        }} />{ruleNames[rule]}</label>)}
    </fieldset>
    <label>Warn when projected cash falls below (CAD)<input inputMode="decimal" value={threshold} placeholder="0.00" onChange={(event) => setThreshold(event.target.value.trim())} /></label>
    <p className="form-note">A turned-off rule stops producing findings on every device. Decisions you made about earlier findings are kept.</p>
    {error && <p className="field-error" role="alert">{error}</p>}
    <button className="button button-primary">Save settings <ArrowRight size={17} /></button>
  </form>;
}
