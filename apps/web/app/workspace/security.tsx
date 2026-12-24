"use client";

import { useId, useRef, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { ArrowRight, Copy, Download, KeyRound, LogOut, ShieldCheck, Smartphone } from "lucide-react";
import { ApiError, api, type User } from "@/lib/model";
import { forgetWorkspace } from "@/lib/offline";
import { passwordProblem } from "@/lib/auth";
import { Checklist, PasswordField } from "./signin";

type Factor = { id: string; friendlyName: string; createdAt?: string };
type Info = { email: string; mfa?: string; assurance?: string; recentUntil: number; factors: Factor[] };
type Enrollment = { factorId: string; secret: string; uri: string; qrCode: string };
type Step = { kind: "idle" } | { kind: "password" } | { kind: "setup" } | { kind: "scan"; enrollment: Enrollment } | { kind: "remove"; factor: Factor } | { kind: "everywhere" } | { kind: "delete" };

function explain(error: unknown, fallback: string) {
  if (error instanceof ApiError) return error.status === 429 ? "Too many attempts. Wait a few minutes, then try again." : error.message || fallback;
  return fallback;
}

/** Password, two-step verification, session controls, data export and account deletion. Sensitive changes confirm the
 *  password (and code) first. */
export function Security({ user, signedOut }: { user: User; signedOut: (notice: string) => Promise<void> }) {
  const client = useQueryClient();
  const info = useQuery({ queryKey: ["security", user.id], queryFn: ({ signal }) => api<Info>("account/security", { owner: user.id, signal }) });
  const [step, setStep] = useState<Step>({ kind: "idle" });
  const [note, setNote] = useState("");
  const [exporting, setExporting] = useState(false);
  const enabled = (info.data?.factors.length ?? 0) > 0;
  const refresh = () => client.invalidateQueries({ queryKey: ["security", user.id] });

  async function download() {
    setExporting(true);
    setNote("");
    try {
      const data = await api<unknown>("account/export", { owner: user.id });
      const url = URL.createObjectURL(new Blob([JSON.stringify(data, null, 2)], { type: "application/json" }));
      Object.assign(document.createElement("a"), { href: url, download: `barya-export-${new Date().toLocaleDateString("en-CA")}.json` }).click();
      setTimeout(() => URL.revokeObjectURL(url), 60_000);
      setNote("Your data is downloaded.");
    } catch (error) { setNote(explain(error, "Barya could not prepare your data.")); }
    finally { setExporting(false); }
  }

  if (user.demo) return <p className="form-note">The sample workspace has no account security settings.</p>;
  if (!info.data) return <p className="form-note" role="status">{info.isError ? explain(info.error, "Barya could not load your security settings.") : "Loading security settings…"}</p>;

  return <div className="security">
    {note && <p className="notice notice-quiet" role="status"><ShieldCheck size={16} strokeWidth={1.5} aria-hidden="true" />{note}</p>}

    <section aria-labelledby="security-password">
      <h3 id="security-password"><KeyRound size={16} strokeWidth={1.5} aria-hidden="true" /> Password</h3>
      <p className="form-note">Signed in as {info.data.email}. Changing your password signs you out on every device.</p>
      {step.kind === "password" ? <ChangePassword email={info.data.email} mfa={enabled} cancel={() => setStep({ kind: "idle" })}
        done={() => signedOut("Password changed. Sign in with your new password on each device.")} />
        : <button className="button button-outline" onClick={() => { setNote(""); setStep({ kind: "password" }); }}>Change password</button>}
    </section>

    <section aria-labelledby="security-mfa">
      <h3 id="security-mfa"><Smartphone size={16} strokeWidth={1.5} aria-hidden="true" /> Two-step verification
        <span className={`rule-state ${enabled ? "on" : ""}`}>{enabled ? "On" : "Off"}</span></h3>
      <p className="form-note">{enabled
        ? "Signing in asks for a code from your authenticator app, and so does a password reset."
        : "Add a code from an authenticator app, such as Passwords on iPhone or Mac, to every sign-in."}</p>
      {enabled && <ul className="record-list">{info.data.factors.map((factor) => <li key={factor.id} className="message">
        <Smartphone size={16} strokeWidth={1.5} aria-hidden="true" />
        <span><strong>Authenticator app</strong><small>Added {factor.createdAt ? new Date(factor.createdAt).toLocaleDateString() : ""}</small></span>
        <button className="text-button" onClick={() => setStep({ kind: "remove", factor })}>Remove</button>
      </li>)}</ul>}
      {step.kind === "setup" && <Confirm mfa={enabled} label="Continue" cancel={() => setStep({ kind: "idle" })} run={async () => {
        setStep({ kind: "scan", enrollment: await api<Enrollment>("account/mfa/enroll", { owner: user.id, body: {} }) });
      }} />}
      {step.kind === "scan" && <Scan enrollment={step.enrollment} cancel={() => setStep({ kind: "idle" })} done={async () => {
        setStep({ kind: "idle" });
        setNote("Two-step verification is on. Keep a second authenticator as a backup.");
        await refresh();
      }} />}
      {step.kind === "remove" && <Confirm mfa label="Remove authenticator" destructive cancel={() => setStep({ kind: "idle" })} run={async () => {
        await api("account/mfa/remove", { owner: user.id, body: { factorId: step.factor.id } });
        setStep({ kind: "idle" });
        setNote(info.data!.factors.length > 1 ? "Authenticator removed." : "Two-step verification is off.");
        await refresh();
      }} />}
      {step.kind === "idle" && <button className="button button-outline" onClick={() => { setNote(""); setStep({ kind: "setup" }); }}>
        {enabled ? "Add a backup authenticator" : "Set up authenticator app"}</button>}
      <details className="security-help"><summary>If you lose your authenticator</summary>
        <p>Barya has no backup codes. Add a second authenticator now, on another device or a password manager you can recover, so one loss never locks you out.
          If every authenticator is gone, contact support from your account email; we verify your identity before removing two-step verification. A password reset alone never removes it.</p></details>
    </section>

    <section aria-labelledby="security-sessions">
      <h3 id="security-sessions"><LogOut size={16} strokeWidth={1.5} aria-hidden="true" /> Sessions</h3>
      <p className="form-note">Sign out other browsers and devices if one is lost or shared. Signing out everywhere includes this browser.</p>
      <div className="form-actions">
        <button className="button button-outline" onClick={async () => {
          try { await api("account/sessions/revoke", { body: { scope: "others" } }); setNote("Other devices are signed out."); }
          catch (error) { setNote(explain(error, "Barya could not sign out other devices.")); }
        }}>Sign out other devices</button>
        {step.kind === "everywhere"
          ? <button className="button button-danger" onClick={async () => {
            await api("account/sessions/revoke", { body: { scope: "global" } }).catch(() => undefined);
            await signedOut("Signed out on every device.");
          }}>Confirm: sign out everywhere</button>
          : <button className="text-button danger" onClick={() => setStep({ kind: "everywhere" })}>Sign out everywhere</button>}
      </div>
    </section>

    <section aria-labelledby="security-data">
      <h3 id="security-data"><Download size={16} strokeWidth={1.5} aria-hidden="true" /> Your data</h3>
      <p className="form-note">Download every record Barya keeps for this account as a JSON file: accounts, entries, work, bills, goals, scenarios and settings, with their history.</p>
      <button className="button button-outline" disabled={exporting} aria-busy={exporting} onClick={() => void download()}>{exporting ? "Preparing…" : "Download your data"}</button>
      <p className="form-note">Deleting your account signs out every device and permanently erases your wallet, its history and your sign-in. Changes waiting to sync are discarded. This cannot be undone.</p>
      {step.kind === "delete"
        ? <Confirm mfa={enabled} label="Delete account permanently" destructive cancel={() => setStep({ kind: "idle" })} run={async () => {
          let notice = "Your account and wallet were deleted.";
          try { await api("account/delete", { owner: user.id, body: { confirm: "delete" } }); }
          catch (failure) {
            // The wallet is erased and every session ended; only the sign-in remains, so sign in again to finish.
            if (!(failure instanceof ApiError && failure.code === "deletion_incomplete")) throw failure;
            notice = failure.message;
          }
          await forgetWorkspace(user.id);
          await signedOut(notice);
        }} />
        : <button className="text-button danger" onClick={() => { setNote(""); setStep({ kind: "delete" }); }}>Delete account</button>}
    </section>
  </div>;
}

/** Confirms the current password, and the code when two-step verification is on, then runs the change. */
function Confirm({ mfa, label, destructive = false, cancel, run }: { mfa: boolean; label: string; destructive?: boolean; cancel: () => void; run: () => Promise<void> }) {
  const [password, setPassword] = useState("");
  const [code, setCode] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const input = useRef<HTMLInputElement>(null);
  return <form className="stack-form security-confirm" noValidate aria-busy={busy} onSubmit={async (event) => {
    event.preventDefault();
    if (busy) return;
    if (!password) { setError("Enter your current password."); return input.current?.focus(); }
    if (mfa && !/^[0-9]{6}$/.test(code)) { setError("Enter the six-digit code from your authenticator app."); return; }
    setBusy(true);
    setError("");
    try {
      await api("account/reauthenticate", { body: { password, ...(mfa ? { code } : {}) } });
      await run();
    } catch (failure) { setError(explain(failure, "Barya could not confirm it's you.")); setCode(""); }
    finally { setBusy(false); }
  }}>
    <p className="form-note">Confirm it’s you to continue.</p>
    <PasswordField inputRef={input} label="Current password" value={password} change={setPassword} autoComplete="current-password" />
    {mfa && <CodeField value={code} change={setCode} />}
    {error && <p className="field-error" role="alert">{error}</p>}
    <div className="form-actions">
      <button type="button" className="text-button" onClick={cancel}>Cancel</button>
      <button className={destructive ? "button button-danger" : "button button-primary"} disabled={busy}>{busy ? "Confirming…" : label} <ArrowRight size={16} aria-hidden="true" /></button>
    </div>
  </form>;
}

function Scan({ enrollment, cancel, done }: { enrollment: Enrollment; cancel: () => void; done: () => Promise<void> }) {
  const [code, setCode] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [copied, setCopied] = useState(false);
  const key = enrollment.secret.replace(/(.{4})/g, "$1 ").trim();
  // Supabase sends the SVG unencoded after the comma, which browsers refuse; encode it into a valid data URI.
  const svg = enrollment.qrCode.slice(enrollment.qrCode.indexOf(",") + 1);
  const qr = svg.trimStart().startsWith("<") ? `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}` : enrollment.qrCode;
  return <form className="stack-form security-scan" noValidate aria-busy={busy} onSubmit={async (event) => {
    event.preventDefault();
    if (busy) return;
    if (!/^[0-9]{6}$/.test(code)) { setError("Enter the six-digit code your authenticator shows for Barya."); return; }
    setBusy(true);
    setError("");
    try { await api("account/mfa/verify", { body: { factorId: enrollment.factorId, code } }); await done(); }
    catch (failure) { setError(explain(failure, "Barya could not check the code.")); setCode(""); }
    finally { setBusy(false); }
  }}>
    <ol className="scan-steps">
      <li>Scan this code with your authenticator app, or <a href={enrollment.uri}>open it in your authenticator</a>.</li>
      <li>Then enter the six-digit code it shows for Barya.</li>
    </ol>
    {/* eslint-disable-next-line @next/next/no-img-element -- a data URI from the API, not an optimizable asset */}
    <img className="scan-qr" src={qr} width={176} height={176} alt="QR code to add Barya to an authenticator app" />
    <p className="form-note">Can’t scan? Enter this setup key: <code className="setup-key" data-testid="setup-key">{key}</code>
      <button type="button" className="text-button" onClick={() => { void navigator.clipboard?.writeText(enrollment.secret); setCopied(true); }}>
        <Copy size={14} aria-hidden="true" /> {copied ? "Copied" : "Copy"}</button></p>
    <CodeField value={code} change={setCode} />
    {error && <p className="field-error" role="alert">{error}</p>}
    <div className="form-actions">
      <button type="button" className="text-button" onClick={cancel}>Cancel</button>
      <button className="button button-primary" disabled={busy}>{busy ? "Checking…" : "Turn on two-step verification"}</button>
    </div>
  </form>;
}

function ChangePassword({ email, mfa, cancel, done }: { email: string; mfa: boolean; cancel: () => void; done: () => Promise<void> }) {
  const [next, setNext] = useState("");
  const [again, setAgain] = useState("");
  const [error, setError] = useState("");
  const first = useRef<HTMLInputElement>(null);
  const second = useRef<HTMLInputElement>(null);
  const [ready, setReady] = useState(false);
  if (!ready) return <Confirm mfa={mfa} label="Continue" cancel={cancel} run={async () => setReady(true)} />;
  return <form className="stack-form security-confirm" noValidate onSubmit={async (event) => {
    event.preventDefault();
    const problem = passwordProblem(next, email) ?? (next !== again ? "The passwords do not match." : undefined);
    if (problem) { setError(problem); return (next !== again && !passwordProblem(next, email) ? second : first).current?.focus(); }
    try { await api("account/password", { body: { password: next } }); await done(); }
    catch (failure) { setError(explain(failure, "Barya could not change your password.")); }
  }}>
    <input type="email" name="email" autoComplete="username" value={email} readOnly hidden />
    <PasswordField inputRef={first} label="New password" value={next} change={(value) => { setNext(value); setError(""); }} autoComplete="new-password" rules describedBy="new-checks" />
    <Checklist id="new-checks" password={next} email={email} />
    <PasswordField inputRef={second} label="Confirm new password" value={again} change={(value) => { setAgain(value); setError(""); }} autoComplete="new-password" />
    {error && <p className="field-error" role="alert">{error}</p>}
    <div className="form-actions">
      <button type="button" className="text-button" onClick={cancel}>Cancel</button>
      <button className="button button-primary">Change password</button>
    </div>
  </form>;
}

function CodeField({ value, change }: { value: string; change: (value: string) => void }) {
  const id = useId();
  return <label className="field" htmlFor={id}><span className="field-label">Authenticator code</span>
    <input id={id} className="code-input" name="code" inputMode="numeric" autoComplete="one-time-code" pattern="[0-9]*" maxLength={6} value={value}
      onChange={(event) => change(event.target.value.replace(/[^0-9]/g, ""))} /></label>;
}
