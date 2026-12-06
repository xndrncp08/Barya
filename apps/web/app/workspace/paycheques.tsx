"use client";

import { useState } from "react";
import { keepPreviousData, useQuery } from "@tanstack/react-query";
import { ArrowRight, CircleAlert, CircleCheck, CircleDashed, Clock3, FileText, ShieldCheck, Trash2, Undo2 } from "lucide-react";
import { api, type Draft, type Entry, type ParsedStatement, type PaychequeReview, type Wallet } from "@/lib/model";
import { cents, dateLabel, dayKey, money } from "@/lib/money";
import { sha256Hex, statementFields, statementOf, type FieldName, type YtdFields } from "@/lib/payroll";
import { Dialog } from "./forms";

type Submit = (draft: Draft) => Promise<void>;
type Review = PaychequeReview["paycheques"][number];
type Candidate = Review["candidates"][number];

const statuses: Record<Review["status"], { label: string; icon: typeof Clock3 }> = {
  reconciled: { label: "Reconciled", icon: CircleCheck },
  candidates: { label: "Deposit found", icon: CircleDashed },
  upcoming: { label: "Upcoming", icon: Clock3 },
  awaiting: { label: "Awaiting deposit", icon: Clock3 },
  missing: { label: "No deposit found", icon: CircleAlert },
};
const cad = (value: string) => money(cents(value), "CAD");
const signed = (value: string) => `${cents(value) > 0n ? "+" : cents(value) < 0n ? "−" : ""}${money(cents(value) < 0n ? -cents(value) : cents(value), "CAD")}`;
const days = (offset: number) => offset === 0 ? "on the pay date" : `${offset} ${offset === 1 ? "day" : "days"} from the pay date`;

export function Paycheques({ owner, wallet, submit, offline }: { owner: string; wallet: Wallet; submit: Submit; offline: boolean }) {
  const today = dayKey();
  const [importing, setImporting] = useState(false);
  const [sent, setSent] = useState<{ key: string; version: number }>();
  const review = useQuery({
    queryKey: ["paycheques", owner, today, wallet.version],
    enabled: !offline,
    placeholderData: keepPreviousData,
    queryFn: ({ signal }) => api<PaychequeReview>("paycheques/review", { owner, signal, body: { anchorDate: today } }),
  });
  const entries = new Map(wallet.entries.map((entry) => [entry.id, entry]));
  const employers = wallet.plans.employments;
  const act = async (key: string, draft: Draft) => {
    setSent({ key, version: review.data?.walletVersion ?? wallet.version });
    await submit(draft);
  };
  const busy = (key: string) => sent?.key === key && sent.version === (review.data?.walletVersion ?? wallet.version);

  if (!employers.length) return <section className="pane work-empty"><FileText size={20} strokeWidth={1.5} aria-hidden="true" />
    <h2>Add a job first</h2><p>Paycheque review compares estimated pay from your employers with the deposits in your ledger.</p></section>;

  return <div className="review-layout">
    <section className="review-intro">
      <p>Barya lines up each estimated paycheque with income in your ledger near its pay date. You decide every match; nothing is confirmed automatically.</p>
      <button className="button button-outline" onClick={() => setImporting(true)}><FileText size={16} /> Import pay statement</button>
    </section>

    <section className="pane" aria-labelledby="review-heading">
      <header className="pane-head"><h2 id="review-heading">Paycheques</h2><span className="inst">Last 60 days and next 14</span></header>
      {review.isError ? <p className="empty">{offline ? "Reconnect to review paycheques against your deposits." : review.error.message}</p> :
        !review.data ? <p className="empty" role="status">Comparing paycheques with your deposits…</p> :
        !review.data.paycheques.length ? <p className="empty">No estimated paycheques fall in this window yet.</p> :
        <><div className="review-columns" aria-hidden="true"><span>Status</span><span>Paycheque</span><span>Estimated net</span></div>
        <ol className="review-list">{review.data.paycheques.map((item, index, all) => {
          const key = `${item.employmentId}:${item.periodEnd}`;
          return <ReviewRow key={key} item={item} entries={entries} busy={busy(key)} employers={employers.length}
            explain={item.status === "missing" && all.findIndex(({ status }) => status === "missing") === index}
            confirm={(candidate, decision) => act(key, { kind: "reconciliation", reconciliation: {
              id: crypto.randomUUID(), employmentId: item.employmentId, periodEnd: item.periodEnd, decision, entryIds: candidate.entryIds,
            } })}
            undo={(id) => act(key, { kind: "retire", retire: { kind: "reconciliation", id } })} />;
        })}</ol></>}
    </section>

    <StatementList wallet={wallet} submit={submit} />

    {importing && <Dialog title="Import pay statement" close={() => setImporting(false)}>
      <StatementImport owner={owner} wallet={wallet} submit={async (draft) => { await submit(draft); setImporting(false); }} />
    </Dialog>}
  </div>;
}

function Deposits({ ids, entries }: { ids: string[]; entries: Map<string, Entry> }) {
  return <ul className="deposit-list">{ids.map((id) => {
    const entry = entries.get(id);
    return <li key={id}>{entry ? <>{entry.description}<span>{dateLabel(entry.date, true)} · {cad(entry.amount)}</span></> : "Deposit"}</li>;
  })}</ul>;
}

export function ReviewRow({ item, entries, busy, employers, explain, confirm, undo }: {
  item: Review; entries: Map<string, Entry>; busy: boolean; employers: number; explain: boolean;
  confirm: (candidate: Candidate, decision: "matched" | "rejected") => Promise<void>; undo: (id: string) => Promise<void>;
}) {
  const status = statuses[item.status];
  // The API can send null when no deposit qualifies; treat it as an empty list.
  const candidates = item.candidates ?? [];
  return <li className={`review-row status-${item.status}`}>
    <div className="review-head">
      <span className="status-tag"><status.icon size={14} aria-hidden="true" />{status.label}</span>
      <div>
        <strong>{employers > 1 ? `${item.employer} · ` : ""}{dateLabel(item.payDate)}</strong>
        <small>Period {dateLabel(item.periodStart, true)} – {dateLabel(item.periodEnd, true)}</small>
      </div>
      <span className="review-expected"><strong className="figure">{cad(item.expectedNet)}</strong><small>Estimated net</small></span>
    </div>

    {item.link && <div className="review-body">
      <p className="match-summary">Deposited <strong className="figure">{cad(item.link.actual)}</strong>, <span className="figure">{signed(item.link.difference)}</span> against the estimate.</p>
      <Deposits ids={item.link.entryIds} entries={entries} />
      <button className="text-button" disabled={busy} onClick={() => void undo(item.link!.id)}><Undo2 size={15} /> Undo match</button>
    </div>}

    {candidates.length > 0 && <ol className="candidate-list" aria-label={`Possible deposits for ${dateLabel(item.payDate)}`}>
      {candidates.map((candidate) => <li key={candidate.entryIds.join()} className={`candidate confidence-${candidate.confidence}`}>
        <span className="confidence">{candidate.confidence === "strong" ? "Strong match" : "Possible match"}</span>
        <div className="candidate-main">
          <Deposits ids={candidate.entryIds} entries={entries} />
          <span className="figure candidate-figures"><strong>{cad(candidate.actual)}</strong> actual · {cad(item.expectedNet)} expected · <span className="muted">{signed(candidate.difference)} · {days(candidate.dayOffset)}</span></span>
          <ul className="reasons">{candidate.reasons.map((reason) => <li key={reason}>{reason}</li>)}</ul>
        </div>
        <div className="candidate-actions">
          <button className="button button-outline" disabled={busy} onClick={() => void confirm(candidate, "matched")}>Confirm match</button>
          <button className="text-button" disabled={busy} onClick={() => void confirm(candidate, "rejected")}>Not this deposit</button>
        </div>
      </li>)}
    </ol>}

    {explain && <p className="form-note review-body">No income within five days of the pay date is within 25% of the estimate. Record the deposit in Money if it arrived.</p>}

    {item.statement && item.statement.lines.length > 0 && <table className="statement-compare">
      <caption>Compared with your pay statement</caption>
      <thead><tr><th scope="col">Line</th><th scope="col">Estimate</th><th scope="col">Statement</th></tr></thead>
      <tbody>{item.statement.lines.map((line) => <tr key={line.name} className={line.flagged ? "flagged" : undefined}>
        <th scope="row">{line.flagged && <CircleAlert size={14} aria-label="Differs" />}{line.name}</th>
        <td className="figure">{cad(line.expected)}</td><td className="figure">{cad(line.statement)}</td>
      </tr>)}</tbody>
    </table>}
    {item.statement?.lines.some((line) => line.flagged) && <p className="form-note review-body">Flagged lines differ by more than $1.00 and 1%. Check hours, TD1 claims and deductions in the employment terms.</p>}
  </li>;
}

function StatementList({ wallet, submit }: { wallet: Wallet; submit: Submit }) {
  const [removing, setRemoving] = useState<string>();
  const statements = [...wallet.plans.statements].sort((a, b) => b.payDate.localeCompare(a.payDate));
  if (!statements.length) return null;
  const names = new Map(wallet.plans.employments.map((job) => [job.id, job.name]));
  return <section className="pane" aria-labelledby="statements-heading">
    <header className="pane-head"><h2 id="statements-heading">Pay statements</h2><span className="inst">{statements.length} imported</span></header>
    <ul className="bill-list">{statements.map((statement) => <li key={statement.id}>
      <FileText size={17} aria-hidden="true" className="muted" />
      <div><strong>{names.get(statement.employmentId) ?? "Employer"} · {dateLabel(statement.payDate)}</strong>
        <small>Gross {cad(statement.gross)} · {statement.ytd ? "with year-to-date figures" : "no year-to-date figures"} · {statement.source === "pdf" ? "from PDF" : "entered"}</small></div>
      <strong className="figure">{cad(statement.net)}</strong>
      {removing === statement.id ?
        <button className="text-button danger" onClick={() => void submit({ kind: "retire", retire: { kind: "statement", id: statement.id } }).then(() => setRemoving(undefined))}>Confirm remove</button> :
        <button className="icon-button" aria-label={`Remove statement for ${dateLabel(statement.payDate)}`} onClick={() => setRemoving(statement.id)}><Trash2 size={16} /></button>}
    </li>)}</ul>
  </section>;
}

type Read = { parsed: ParsedStatement; hash: string; source: "pdf" | "manual"; values: Partial<Record<FieldName, string>>; ytd: YtdFields; keepYtd: boolean };
const confidence = { high: "High confidence", medium: "Medium confidence", low: "Low confidence" };

function StatementImport({ owner, wallet, submit }: { owner: string; wallet: Wallet; submit: Submit }) {
  const [employmentId, setEmploymentId] = useState(wallet.plans.employments[0].id);
  const [text, setText] = useState("");
  const [read, setRead] = useState<Read>();
  const [status, setStatus] = useState("");
  const [error, setError] = useState("");

  async function parse(extracted: string, source: Read["source"]) {
    setError("");
    if (!extracted.trim()) return setError(source === "pdf" ? "This PDF has no selectable text. Paste the figures instead." : "Paste the text of a pay statement.");
    if (extracted.length > 60_000) return setError("This text is longer than a pay statement. Paste only the statement.");
    setStatus("Finding the figures…");
    try {
      const [hash, parsed] = await Promise.all([sha256Hex(extracted), api<ParsedStatement>("statements/parse", { owner, body: { text: extracted } })]);
      const field = (name: FieldName) => parsed.fields.find((item) => item.name === name);
      setRead({
        parsed, hash, source,
        values: Object.fromEntries(parsed.fields.map((item) => [item.name, item.value])),
        ytd: { pensionable: "", cpp: field("cpp")?.ytd ?? "", cpp2: field("cpp2")?.ytd ?? "", ei: field("ei")?.ytd ?? "" },
        keepYtd: parsed.fields.some((item) => item.ytd),
      });
    } catch (failure) { setError(failure instanceof Error ? failure.message : "Barya could not read this statement."); }
    finally { setStatus(""); }
  }

  if (!read) return <div className="stack-form">
    <p className="privacy-note"><ShieldCheck size={18} aria-hidden="true" />Your statement file stays on this device. Barya extracts its text here and sends only that text to Barya’s own server to find the figures. Nothing is saved until you confirm.</p>
    <label>Employer<select value={employmentId} onChange={(event) => setEmploymentId(event.target.value)}>
      {wallet.plans.employments.map((job) => <option key={job.id} value={job.id}>{job.name}</option>)}</select></label>
    <label>Statement PDF<input type="file" accept="application/pdf,.pdf" disabled={!!status} onChange={async (event) => {
      const file = event.target.files?.[0];
      if (!file) return;
      if (file.size > 10_000_000) return setError("Choose a statement PDF under 10 MB.");
      setStatus("Reading the PDF on this device…");
      try {
        const { pdfText } = await import("@/lib/pdf-text");
        await parse(await pdfText(file), "pdf");
      } catch { setStatus(""); setError("Choose a readable PDF of up to 10 pages, or paste the statement text."); }
    }} /></label>
    <details className="paste-text">
      <summary>Paste statement text instead</summary>
      <label>Statement text<textarea value={text} rows={7} onChange={(event) => setText(event.target.value)} placeholder={"Pay date: Nov 27, 2026\nGross pay 1,376.00 25,410.00\nNet pay 1,137.92 21,004.26"} /></label>
      <button type="button" className="button button-outline" disabled={!!status} onClick={() => void parse(text, "manual")}>Read text <ArrowRight size={16} /></button>
    </details>
    {status && <p role="status" className="form-note">{status}</p>}
    {error && <p className="field-error" role="alert">{error}</p>}
  </div>;

  const fields = new Map(read.parsed.fields.map((item) => [item.name, item]));
  const setValue = (name: FieldName, value: string) => setRead({ ...read, values: { ...read.values, [name]: value } });
  const setYtd = (name: keyof YtdFields, value: string) => setRead({ ...read, ytd: { ...read.ytd, [name]: value } });
  return <form className="stack-form" noValidate onSubmit={async (event) => {
    event.preventDefault();
    const statement = statementOf({ id: crypto.randomUUID(), employmentId, source: read.source, documentHash: read.hash, values: read.values, ...(read.keepYtd ? { ytd: read.ytd } : {}) });
    if (typeof statement === "string") return setError(statement);
    setError("");
    await submit({ kind: "statement", statement });
  }}>
    <p className="form-note">Check each figure against your statement. Blank figures were not found and stay off the record unless you enter them.</p>
    <ol className="statement-fields">{statementFields.map(([name, label]) => {
      const found = fields.get(name);
      return <li key={name}>
        <label>{label}<input type={name === "payDate" || name === "periodStart" || name === "periodEnd" ? "date" : "text"} inputMode={name === "employer" || name.endsWith("Date") || name.startsWith("period") ? undefined : "decimal"}
          value={read.values[name] ?? ""} onChange={(event) => setValue(name, event.target.value)} /></label>
        <p className="provenance">{found ? <><span className={`confidence-${found.confidence}`}>{confidence[found.confidence]}</span> · Line {found.line}: <q>{found.source}</q></> : <span className="muted">Not found</span>}</p>
      {name === "otherDeductions" && read.parsed.deductions?.map((item) =>
          <p key={item.line} className="provenance">Line {item.line}: <q>{item.source}</q></p>)}
      </li>;
    })}</ol>
    {read.parsed.checks.length > 0 && <ul className="check-list">{read.parsed.checks.map((check) => <li key={check.name} className={check.passed ? "passed" : "failed"}>
      {check.passed ? <CircleCheck size={16} aria-label="Passed" /> : <CircleAlert size={16} aria-label="Needs attention" />}<div><strong>{check.name}</strong><small>{check.detail}</small></div>
    </li>)}</ul>}
    <fieldset className="ytd-fields">
      <legend><label className="check"><input type="checkbox" checked={read.keepYtd} onChange={(event) => setRead({ ...read, keepYtd: event.target.checked })} />Keep year-to-date figures</label></legend>
      <p className="form-note">They replace Barya’s running CPP and EI totals for later cheques this year.</p>
      {read.keepYtd && <div className="field-grid">
        {([["pensionable", "Pensionable earnings YTD"], ["cpp", "CPP YTD"], ["cpp2", "CPP2 YTD"], ["ei", "EI YTD"]] as const).map(([name, label]) =>
          <label key={name}>{label}<input inputMode="decimal" value={read.ytd[name]} placeholder="Not found" onChange={(event) => setYtd(name, event.target.value.trim())} /></label>)}
      </div>}
    </fieldset>
    <p className="form-note">Checks reflect the original extraction. Read by {read.parsed.parser}. The figures you confirm are recorded as the employer’s statement; Barya never fills a missing figure from its estimate.</p>
    {error && <p className="field-error" role="alert">{error}</p>}
    <div className="form-actions">
      <button type="button" className="text-button" onClick={() => { setRead(undefined); setError(""); }}>Start over</button>
      <button className="button button-primary">Import statement <ArrowRight size={17} /></button>
    </div>
  </form>;
}
