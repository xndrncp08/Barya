"use client";

import Link from "next/link";
import dynamic from "next/dynamic";
import { useEffect, useId, useRef, useState } from "react";
import { ArrowLeft, ArrowRight, ArrowUpRight, Check, Circle, Eye, EyeOff, Info, MailCheck } from "lucide-react";
import { ApiError, api, type User } from "@/lib/model";
import { emailProblem, passwordChecks, passwordProblem, passwordRules } from "@/lib/auth";
import { setSession } from "@/lib/offline";
import { useMedia } from "../ui/controls";
import { OrbitMark, Wordmark } from "../ui/orbit";

// The living orbit field loads only on the sign-in screen, after the form is usable.
const OrbitScene = dynamic(() => import("../ui/orbit-scene"), { ssr: false });

type Mode = "signin" | "signup" | "forgot" | "sent" | "code";
type Sent = { email: string; kind: "signup" | "recovery" };
const titles: Record<Mode, [string, string]> = {
  signin: ["Sign in to Barya", "Your accounts, work and forecast, in one workspace."],
  signup: ["Create your account", "Start with your email. You confirm it before your workspace opens."],
  forgot: ["Reset your password", "Enter your account's email and we'll send a link to choose a new password."],
  sent: ["Check your email", ""],
  code: ["Enter your verification code", "Open your authenticator app and enter the six-digit code for Barya."],
};

/** Turns an API failure into a sentence the person can act on. */
function explain(error: unknown, fallback: string) {
  if (error instanceof ApiError) {
    if (error.status === 429) return "Too many attempts. Wait a few minutes, then try again.";
    if (error.status >= 500) return "Barya could not reach the sign-in service. Try again in a moment.";
    return error.message || fallback;
  }
  return fallback;
}

export function SignIn({ sampleAvailable, signedIn, expired, logoutNotice, challengeOwner }: {
  sampleAvailable: boolean; signedIn: (user: User) => Promise<void>; expired: boolean; logoutNotice: string; challengeOwner?: string;
}) {
  const [mode, setMode] = useState<Mode>(() => challengeOwner ? "code" : typeof window !== "undefined" && window.location.hash === "#create-account" ? "signup" : "signin");
  // Wake an idle API while the person types; the answer is not needed.
  useEffect(() => { fetch("/api/health").catch(() => undefined); }, []);
  const [email, setEmail] = useState("");
  const showField = useMedia("(min-width: 1024px) and (prefers-reduced-motion: no-preference)");
  const [sent, setSent] = useState<Sent>();
  const heading = useRef<HTMLHeadingElement>(null);
  const first = useRef(true);
  // Moving between steps announces the new heading instead of leaving focus on a vanished control.
  useEffect(() => {
    if (first.current) { first.current = false; return; }
    heading.current?.focus();
  }, [mode]);
  const go = (next: Mode) => setMode(next);
  const [title, lede] = titles[mode];

  return <main className="signin">
    <div className="signin-brand orbital-field" aria-hidden="true">
      {showField && <OrbitScene anchor=".signin-brand > .orbit" />}<span className="grain" />
      <OrbitMark size={220} reveal />
      <p className="signin-motto">Money meets time.</p>
      <p className="signin-brand-note">Your accounts, the hours you work and the cash ahead, on one instrument.</p>
    </div>
    <div className="signin-main">
      <header className="signin-top">
        <Link href="/" className="signin-home" aria-label="Barya home"><OrbitMark size={24} /><Wordmark height={16} /></Link>
      </header>
      <section className="signin-panel" aria-labelledby="signin-heading">
        <div className="signin-mark orbital-field"><OrbitMark size={44} reveal /></div>
        <h1 id="signin-heading" ref={heading} tabIndex={-1}>{title}</h1>
        {lede && <p className="signin-lede">{lede}</p>}
        {mode === "signin" && <SignInForm email={email} setEmail={setEmail} signedIn={signedIn} expired={expired} logoutNotice={logoutNotice}
          forgot={() => go("forgot")} confirmLater={(address) => { setSent({ email: address, kind: "signup" }); go("sent"); }} needsCode={() => go("code")} />}
        {mode === "code" && <CodeForm owner={challengeOwner} signedIn={signedIn} leave={async () => { await api("session/logout", { body: {} }).catch(() => undefined); await setSession(); go("signin"); }} />}
        {mode === "signup" && <SignUpForm email={email} setEmail={setEmail} done={(address) => { setSent({ email: address, kind: "signup" }); go("sent"); }} />}
        {mode === "forgot" && <ForgotForm email={email} setEmail={setEmail} done={(address) => { setSent({ email: address, kind: "recovery" }); go("sent"); }} />}
        {mode === "sent" && sent && <CheckEmail sent={sent} back={() => go(sent.kind === "signup" ? "signup" : "forgot")} signIn={() => go("signin")} />}

        {mode === "signin" && <>
          {sampleAvailable && <SampleButton signedIn={signedIn} />}
          <p className="signin-switch">New to Barya? <button type="button" className="text-link" onClick={() => go("signup")}>Create an account</button></p>
        </>}
        {mode === "signup" && <p className="signin-switch">Already have an account? <button type="button" className="text-link" onClick={() => go("signin")}>Sign in</button></p>}
        {mode === "forgot" && <p className="signin-switch"><button type="button" className="text-link" onClick={() => go("signin")}><ArrowLeft size={14} strokeWidth={1.5} aria-hidden="true" /> Back to sign in</button></p>}
      </section>
    </div>
  </main>;
}

function SignInForm({ email, setEmail, signedIn, expired, logoutNotice, forgot, confirmLater, needsCode }: {
  email: string; setEmail: (value: string) => void; signedIn: (user: User) => Promise<void>; expired: boolean; logoutNotice: string;
  forgot: () => void; confirmLater: (email: string) => void; needsCode: () => void;
}) {
  const [password, setPassword] = useState("");
  const [errors, setErrors] = useState<{ email?: string; password?: string }>({});
  const [note, setNote] = useState("");
  const [unconfirmed, setUnconfirmed] = useState("");
  const [busy, setBusy] = useState(false);
  const emailInput = useRef<HTMLInputElement>(null);
  const passwordInput = useRef<HTMLInputElement>(null);

  async function submit() {
    const address = email.trim();
    const found = { email: emailProblem(address), password: password ? undefined : "Enter your password." };
    setErrors(found);
    if (found.email) return emailInput.current?.focus();
    if (found.password) return passwordInput.current?.focus();
    setBusy(true);
    setNote("");
    setUnconfirmed("");
    try {
      const user = await api<User>("session", { body: { email: address, password } });
      await signedIn(user);
      if (user.mfa === "required") needsCode();
    }
    catch (error) {
      if (error instanceof ApiError && error.code === "email_not_confirmed") setUnconfirmed(address);
      else setNote(error instanceof ApiError && error.status === 401 ? "The email or password is not correct." : explain(error, "Barya could not sign you in."));
    } finally { setBusy(false); }
  }

  async function resend() {
    setBusy(true);
    try { await api("account/resend", { body: { email: unconfirmed } }); confirmLater(unconfirmed); }
    catch (error) { setNote(explain(error, "Barya could not send the link.")); }
    finally { setBusy(false); }
  }

  return <>
    {logoutNotice && <p className="notice notice-quiet" role="status">{logoutNotice}</p>}
    {expired && <p className="notice notice-quiet" role="status"><Info size={16} strokeWidth={1.5} aria-hidden="true" />Your session expired. Sign in again; changes saved on this device are kept and will sync.</p>}
    <form className="signin-form" noValidate aria-busy={busy} onSubmit={(event) => { event.preventDefault(); if (!busy) void submit(); }}>
      <EmailField inputRef={emailInput} value={email} change={(value) => { setEmail(value); if (errors.email) setErrors({ ...errors, email: undefined }); }} error={errors.email} autoComplete="username" />
      <PasswordField inputRef={passwordInput} label="Password" value={password} change={(value) => { setPassword(value); if (errors.password) setErrors({ ...errors, password: undefined }); }}
        error={errors.password} autoComplete="current-password" aside={<button type="button" className="text-link" onClick={forgot}>Forgot password?</button>} />
      <button className="button button-primary button-wide" disabled={busy}>{busy ? "Signing in…" : "Sign in"} <ArrowRight size={16} strokeWidth={1.5} aria-hidden="true" /></button>
    </form>
    {unconfirmed && <div className="notice notice-quiet signin-callout" role="alert">
      <MailCheck size={16} strokeWidth={1.5} aria-hidden="true" />
      <span>Confirm your email address to finish signing in. Open the link we sent to {unconfirmed}.</span>
      <button type="button" className="text-link" onClick={() => void resend()} disabled={busy}>Send it again</button>
    </div>}
    {note && <p role="alert" className="field-error signin-error">{note}</p>}
  </>;
}

/** The second step for an account with an authenticator: the six-digit code, with one-time-code autofill. */
export function CodeForm({ owner, signedIn, leave }: { owner?: string; signedIn: (user: User) => Promise<void>; leave: () => Promise<void> }) {
  const [code, setCode] = useState("");
  const [error, setError] = useState<string>();
  const [busy, setBusy] = useState(false);
  const input = useRef<HTMLInputElement>(null);
  const id = useId();
  async function submit() {
    const digits = code.replace(/\s/g, "");
    if (!/^[0-9]{6}$/.test(digits)) { setError("Enter the six digits shown in your authenticator app."); return input.current?.focus(); }
    setBusy(true);
    setError(undefined);
    try { await signedIn(await api<User>("account/mfa/verify", { owner, body: { code: digits } })); }
    catch (failure) {
      setCode("");
      setError(explain(failure, "Barya could not check the code."));
      input.current?.focus();
    } finally { setBusy(false); }
  }
  return <>
    <form className="signin-form" noValidate aria-busy={busy} onSubmit={(event) => { event.preventDefault(); if (!busy) void submit(); }}>
      <div className="field">
        <label className="field-label" htmlFor={id}>Verification code</label>
        <input ref={input} id={id} name="code" className="code-input" inputMode="numeric" autoComplete="one-time-code" pattern="[0-9]*" maxLength={7}
          autoFocus value={code} onChange={(event) => { setCode(event.target.value.replace(/[^0-9 ]/g, "")); setError(undefined); }}
          aria-invalid={error ? true : undefined} aria-describedby={error ? `${id}-error` : `${id}-hint`} />
        {error ? <small id={`${id}-error`} className="field-error" role="alert">{error}</small>
          : <small id={`${id}-hint`} className="form-note">Codes change every 30 seconds.</small>}
      </div>
      <button className="button button-primary button-wide" disabled={busy}>{busy ? "Checking…" : "Continue"} <ArrowRight size={16} strokeWidth={1.5} aria-hidden="true" /></button>
    </form>
    <p className="form-note">Lost your authenticator? Use another device where you set up Barya, or contact support to verify your identity. A password reset does not remove the code step.</p>
    <p className="signin-switch"><button type="button" className="text-link" onClick={() => void leave()}><ArrowLeft size={14} strokeWidth={1.5} aria-hidden="true" /> Use a different account</button></p>
  </>;
}

function SignUpForm({ email, setEmail, done }: { email: string; setEmail: (value: string) => void; done: (email: string) => void }) {
  const [password, setPassword] = useState("");
  const [confirm, setConfirm] = useState("");
  const [errors, setErrors] = useState<{ email?: string; password?: string; confirm?: string }>({});
  const [note, setNote] = useState("");
  const [busy, setBusy] = useState(false);
  const emailInput = useRef<HTMLInputElement>(null);
  const passwordInput = useRef<HTMLInputElement>(null);
  const confirmInput = useRef<HTMLInputElement>(null);

  async function submit() {
    const address = email.trim();
    const found = {
      email: emailProblem(address),
      password: passwordProblem(password, address),
      confirm: !confirm ? "Enter the password again." : confirm !== password ? "The passwords do not match." : undefined,
    };
    setErrors(found);
    if (found.email) return emailInput.current?.focus();
    if (found.password) return passwordInput.current?.focus();
    if (found.confirm) return confirmInput.current?.focus();
    setBusy(true);
    setNote("");
    try { await api("account", { body: { email: address, password } }); done(address); }
    catch (error) {
      if (error instanceof ApiError && error.code === "weak_password") { setErrors({ password: error.message }); passwordInput.current?.focus(); }
      else if (error instanceof ApiError && error.code === "invalid_email") { setErrors({ email: error.message }); emailInput.current?.focus(); }
      else setNote(explain(error, "Barya could not create your account."));
    } finally { setBusy(false); }
  }

  return <>
    <form className="signin-form" noValidate aria-busy={busy} onSubmit={(event) => { event.preventDefault(); if (!busy) void submit(); }}>
      <EmailField inputRef={emailInput} value={email} change={(value) => { setEmail(value); if (errors.email) setErrors({ ...errors, email: undefined }); }} error={errors.email} autoComplete="username" />
      <PasswordField inputRef={passwordInput} label="Password" value={password} change={(value) => { setPassword(value); if (errors.password) setErrors({ ...errors, password: undefined }); }}
        error={errors.password} autoComplete="new-password" rules describedBy="password-checks" />
      <Checklist id="password-checks" password={password} email={email} />
      <PasswordField inputRef={confirmInput} label="Confirm password" value={confirm} change={(value) => { setConfirm(value); if (errors.confirm) setErrors({ ...errors, confirm: undefined }); }}
        error={errors.confirm} autoComplete="new-password" />
      <button className="button button-primary button-wide" disabled={busy}>{busy ? "Creating account…" : "Create account"} <ArrowRight size={16} strokeWidth={1.5} aria-hidden="true" /></button>
    </form>
    {note && <p role="alert" className="field-error signin-error">{note}</p>}
  </>;
}

function ForgotForm({ email, setEmail, done }: { email: string; setEmail: (value: string) => void; done: (email: string) => void }) {
  const [error, setError] = useState<string>();
  const [note, setNote] = useState("");
  const [busy, setBusy] = useState(false);
  const input = useRef<HTMLInputElement>(null);
  async function submit() {
    const address = email.trim();
    const problem = emailProblem(address);
    setError(problem);
    if (problem) return input.current?.focus();
    setBusy(true);
    setNote("");
    try { await api("account/recover", { body: { email: address } }); done(address); }
    catch (failure) { setNote(explain(failure, "Barya could not send the link.")); }
    finally { setBusy(false); }
  }
  return <>
    <form className="signin-form" noValidate aria-busy={busy} onSubmit={(event) => { event.preventDefault(); if (!busy) void submit(); }}>
      <EmailField inputRef={input} value={email} change={(value) => { setEmail(value); setError(undefined); }} error={error} autoComplete="username" />
      <button className="button button-primary button-wide" disabled={busy}>{busy ? "Sending link…" : "Send reset link"} <ArrowRight size={16} strokeWidth={1.5} aria-hidden="true" /></button>
    </form>
    {note && <p role="alert" className="field-error signin-error">{note}</p>}
  </>;
}

/** The same message whether or not the address has an account, with a rate-limited way to send again. */
export function CheckEmail({ sent, back, signIn }: { sent: Sent; back: () => void; signIn: () => void }) {
  const [wait, setWait] = useState(60);
  const [note, setNote] = useState("");
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    if (wait <= 0) return;
    const timer = window.setTimeout(() => setWait(wait - 1), 1000);
    return () => window.clearTimeout(timer);
  }, [wait]);
  async function again() {
    setBusy(true);
    setNote("");
    try {
      await api(sent.kind === "signup" ? "account/resend" : "account/recover", { body: { email: sent.email } });
      setWait(60);
      setNote("Sent. The newest link replaces the earlier one.");
    } catch (error) { setNote(explain(error, "Barya could not send the link.")); }
    finally { setBusy(false); }
  }
  return <div className="check-email" role="status">
    <span className="check-email-icon" aria-hidden="true"><MailCheck size={22} strokeWidth={1.5} /></span>
    <p>{sent.kind === "signup"
      ? <>We sent a confirmation link to <strong>{sent.email}</strong>. Open it to finish creating your account. It works once and expires in one hour.</>
      : <>If <strong>{sent.email}</strong> belongs to a Barya account, a reset link is on its way. It works once and expires in one hour.</>}</p>
    <p className="form-note">{sent.kind === "signup" ? "Already have an account with this address? Sign in, or reset your password." : "Check spam if it hasn’t arrived in a few minutes."}</p>
    <button type="button" className="button button-outline button-wide" onClick={() => void again()} disabled={busy || wait > 0}>
      {wait > 0 ? `Send again in ${wait}s` : busy ? "Sending…" : "Send again"}</button>
    {note && <p className="form-note" aria-live="polite">{note}</p>}
    <p className="signin-switch">
      <button type="button" className="text-link" onClick={back}>Use a different email</button>
      <span aria-hidden="true"> · </span>
      <button type="button" className="text-link" onClick={signIn}>Back to sign in</button>
    </p>
  </div>;
}

function SampleButton({ signedIn }: { signedIn: (user: User) => Promise<void> }) {
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState("");
  return <>
    <div className="signin-or" aria-hidden="true"><span>or</span></div>
    <button className="button button-outline button-wide" disabled={busy} onClick={async () => {
      setBusy(true);
      try { await signedIn(await api<User>("session/sample", { body: {} })); }
      catch (error) { setNote(explain(error, "The sample workspace is unavailable.")); }
      finally { setBusy(false); }
    }}>Open sample workspace <ArrowUpRight size={16} strokeWidth={1.5} aria-hidden="true" /></button>
    {note && <p role="alert" className="field-error signin-error">{note}</p>}
  </>;
}

export function EmailField({ inputRef, value, change, error, autoComplete }: {
  inputRef: React.RefObject<HTMLInputElement | null>; value: string; change: (value: string) => void; error?: string; autoComplete: string;
}) {
  const id = useId();
  return <div className="field">
    <label className="field-label" htmlFor={id}>Email</label>
    <input ref={inputRef} id={id} name="email" type="email" autoComplete={autoComplete} inputMode="email" autoCapitalize="none" spellCheck={false} required
      value={value} onChange={(event) => change(event.target.value)} aria-invalid={error ? true : undefined} aria-describedby={error ? `${id}-error` : undefined} />
    {error && <small id={`${id}-error`} className="field-error">{error}</small>}
  </div>;
}

export function PasswordField({ inputRef, label, value, change, error, autoComplete, aside, rules, describedBy }: {
  inputRef: React.RefObject<HTMLInputElement | null>; label: string; value: string; change: (value: string) => void; error?: string;
  autoComplete: "current-password" | "new-password"; aside?: React.ReactNode; rules?: boolean; describedBy?: string;
}) {
  const id = useId();
  const [visible, setVisible] = useState(false);
  const described = [error ? `${id}-error` : "", describedBy ?? ""].filter(Boolean).join(" ") || undefined;
  return <div className="field">
    <span className="field-head"><label className="field-label" htmlFor={id}>{label}</label>{aside}</span>
    <span className="password-field">
      <input ref={inputRef} id={id} name={autoComplete === "new-password" ? "new-password" : "password"} type={visible ? "text" : "password"} autoComplete={autoComplete}
        {...(rules ? { passwordrules: passwordRules } : {})} required value={value} onChange={(event) => change(event.target.value)}
        aria-invalid={error ? true : undefined} aria-describedby={described} />
      <button type="button" className="icon-button" aria-label={`Show ${label.toLowerCase()}`} aria-pressed={visible} onClick={() => setVisible(!visible)}>
        {visible ? <EyeOff size={16} strokeWidth={1.5} aria-hidden="true" /> : <Eye size={16} strokeWidth={1.5} aria-hidden="true" />}</button>
    </span>
    {error && <small id={`${id}-error`} className="field-error">{error}</small>}
  </div>;
}

export function Checklist({ id, password, email }: { id: string; password: string; email: string }) {
  return <ul id={id} className="password-checks" aria-label="Password requirements">
    {passwordChecks(password, email).map((check) => <li key={check.label} className={check.met ? "met" : undefined}>
      {check.met ? <Check size={14} strokeWidth={2} aria-hidden="true" /> : <Circle size={14} strokeWidth={1.5} aria-hidden="true" />}
      <span>{check.label}<span className="visually-hidden">{check.met ? ", done" : ", not yet"}</span></span>
    </li>)}
  </ul>;
}
