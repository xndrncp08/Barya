"use client";

import Link from "next/link";
import { useRouter, useSearchParams } from "next/navigation";
import { useEffect, useRef, useState } from "react";
import { ArrowRight, Check } from "lucide-react";
import { ApiError, api } from "@/lib/model";
import { emailProblem, passwordProblem } from "@/lib/auth";
import { OrbitMark, Wordmark } from "../../ui/orbit";
import { CheckEmail, Checklist, EmailField, PasswordField } from "../../workspace/signin";

type State = "ready" | "checking" | "recovery" | "changed" | "expired" | "invalid" | "failed";
type Kind = "signup" | "recovery";
type Link = { tokenHash?: string; refreshToken?: string; grant?: string; type?: Kind; failure?: "expired" | "invalid" };

const kind = (value: string | null): Kind | undefined => value === "recovery" || value === "signup" ? value : undefined;

/**
 * Barya's own email templates put a token hash in the query. Supabase's default links verify on Supabase first and
 * return here with the session, or the reason it failed, in the fragment. A reset Barya requested also returns with a
 * single-use grant in the query, which the API spends to accept the session as a recovery.
 */
function readLink(query: URLSearchParams, fragment: string): Link {
  const hash = new URLSearchParams(fragment.replace(/^#/, ""));
  const error = hash.get("error_code") ?? query.get("error_code") ?? hash.get("error") ?? query.get("error");
  if (error) return { failure: error === "otp_expired" ? "expired" : "invalid", type: kind(hash.get("type") ?? query.get("type")) };
  const refreshToken = hash.get("refresh_token");
  if (refreshToken) return { refreshToken, grant: query.get("grant") ?? undefined, type: kind(hash.get("type")) };
  return { tokenHash: query.get("token_hash") ?? undefined, type: kind(query.get("type")) };
}

/**
 * Completes an email link. The one-time token is spent only when the person presses the button: mail scanners
 * fetch links and some run their scripts, but none press buttons, so a scan cannot use up the link.
 */
export function ConfirmLink() {
  const params = useSearchParams();
  const [link, setLink] = useState(() => readLink(params, ""));
  const { type } = link;
  // A fragment is only readable in the browser, so a link without a token hash waits for it before saying anything.
  const [state, setState] = useState<State>(link.tokenHash && type ? "ready" : "checking");
  const [email, setEmail] = useState("");
  const [codeRequired, setCodeRequired] = useState(false);
  const started = useRef(false);

  /* eslint-disable react-hooks/set-state-in-effect -- the fragment exists only in the browser and is read once, after hydration */
  useEffect(() => {
    if (link.tokenHash) return;
    const found = readLink(params, window.location.hash);
    // A session or error in the fragment leaves the address bar and history at once.
    if (window.location.hash) window.history.replaceState(null, "", "/auth/confirm");
    setLink(found);
    if (found.failure) setState(found.failure);
    // Supabase already spent the email token, so there is nothing for a mail scanner to use up; finish straight away.
    else if (found.refreshToken && found.type) verify(found);
    else setState("invalid");
  // Runs once for the link the page opened with.
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);
  /* eslint-enable react-hooks/set-state-in-effect */

  function verify(current: Link = link) {
    const { tokenHash, refreshToken, grant, type } = current;
    if (started.current || !(tokenHash || refreshToken) || !type) return;
    started.current = true;
    setState("checking");
    // Once the token is spent or refused, keep it out of history and bookmarks; a network failure keeps it for a reload.
    const forget = () => window.history.replaceState(null, "", "/auth/confirm");
    api<{ recovery: boolean; email?: string; mfa?: string }>("account/verify", { body: tokenHash ? { tokenHash, type } : { refreshToken, grant, type } })
      .then((result) => {
        forget();
        if (result.recovery) { setEmail(result.email ?? ""); setCodeRequired(result.mfa === "required"); setState("recovery"); }
        else window.location.replace("/workspace");
      })
      .catch((error) => {
        const expired = error instanceof ApiError && (error.code === "link_expired" || error.status === 410);
        if (expired) forget();
        if (!expired) started.current = false;
        setState(expired ? "expired" : "failed");
      });
  }

  const copy: Record<State, [string, string]> = {
    ready: type === "recovery" ? ["Reset your password", "Continue to choose a new password for your Barya account."]
      : ["Confirm your email", "Confirm this address to finish creating your Barya account."],
    checking: [type === "recovery" ? "Checking your reset link" : type === "signup" ? "Confirming your email" : "Checking your link", "One moment."],
    recovery: ["Choose a new password", "This signs out your other devices. You then sign in with the new password."],
    changed: ["Password updated", "Sign in with your new password. Your other devices were signed out."],
    expired: ["This link has expired", "Links work once and for one hour. Request a new one below."],
    invalid: ["This link is incomplete", "Open the latest email from Barya, or request a new link."],
    failed: ["We couldn't check this link", "Barya could not reach the sign-in service. Try again in a moment."],
  };
  const [title, lede] = copy[state];

  return <main className="signin signin-single">
    <div className="signin-main">
      <header className="signin-top">
        <Link href="/" className="signin-home" aria-label="Barya home"><OrbitMark size={24} /><Wordmark height={16} /></Link>
      </header>
      <section className="signin-panel" aria-labelledby="confirm-heading" aria-busy={state === "checking"}>
        <OrbitMark size={56} reveal={state === "checking"} />
        <h1 id="confirm-heading">{title}</h1>
        <p className="signin-lede" role="status">{lede}</p>
        {(state === "ready" || state === "failed") && <button className="button button-primary button-wide" onClick={() => verify()}>
          {type === "recovery" ? "Continue" : "Confirm email address"} <ArrowRight size={16} strokeWidth={1.5} aria-hidden="true" /></button>}
        {state === "recovery" && <NewPassword email={email} codeRequired={codeRequired} done={() => setState("changed")} expired={() => setState("expired")} />}
        {state === "changed" && <Link className="button button-primary button-wide" href="/workspace"><Check size={16} strokeWidth={1.5} aria-hidden="true" /> Sign in</Link>}
        {(state === "expired" || state === "invalid") && <Renew kind={type ?? "recovery"} />}
        {state !== "changed" && state !== "checking" && <p className="signin-switch"><Link className="text-link" href="/workspace">Back to sign in</Link></p>}
      </section>
    </div>
  </main>;
}

function NewPassword({ email, codeRequired, done, expired }: { email: string; codeRequired: boolean; done: () => void; expired: () => void }) {
  const [needCode, setNeedCode] = useState(codeRequired);
  const [code, setCode] = useState("");
  const [password, setPassword] = useState("");
  const [confirm, setConfirm] = useState("");
  const [errors, setErrors] = useState<{ password?: string; confirm?: string }>({});
  const [note, setNote] = useState("");
  const [busy, setBusy] = useState(false);
  const first = useRef<HTMLInputElement>(null);
  const second = useRef<HTMLInputElement>(null);
  async function submit() {
    const found = { password: passwordProblem(password, email), confirm: !confirm ? "Enter the password again." : confirm !== password ? "The passwords do not match." : undefined };
    setErrors(found);
    if (found.password) return first.current?.focus();
    if (found.confirm) return second.current?.focus();
    if (needCode && !/^[0-9]{6}$/.test(code)) { setNote("Enter the six-digit code from your authenticator app."); return; }
    setBusy(true);
    setNote("");
    try {
      // A reset link proves the email, not the authenticator, so an account with one confirms the code first.
      if (needCode) await api("account/mfa/verify", { body: { code } });
      await api("account/password", { body: { password } });
      done();
    }
    catch (error) {
      if (error instanceof ApiError && error.code === "mfa_required") { setNeedCode(true); setNote("Enter the code from your authenticator app to finish the reset."); }
      else if (error instanceof ApiError && error.code === "invalid_code") { setCode(""); setNote(error.message); }
      else if (error instanceof ApiError && error.code === "link_expired") expired();
      else if (error instanceof ApiError && (error.code === "weak_password" || error.code === "same_password")) { setErrors({ password: error.message }); first.current?.focus(); }
      else setNote(error instanceof ApiError && error.status === 429 ? "Too many attempts. Wait a few minutes, then try again." : "Barya could not update your password. Try again.");
    } finally { setBusy(false); }
  }
  return <>
    <form className="signin-form" noValidate aria-busy={busy} onSubmit={(event) => { event.preventDefault(); if (!busy) void submit(); }}>
      {/* Lets password managers file the new password under the right account. */}
      <input type="email" name="email" autoComplete="username" value={email} readOnly hidden />
      <PasswordField inputRef={first} label="New password" value={password} change={(value) => { setPassword(value); setErrors({ ...errors, password: undefined }); }}
        error={errors.password} autoComplete="new-password" rules describedBy="reset-checks" />
      <Checklist id="reset-checks" password={password} email={email} />
      {needCode && <label className="field"><span className="field-label">Authenticator code</span>
        <input className="code-input" name="code" inputMode="numeric" autoComplete="one-time-code" pattern="[0-9]*" maxLength={6} value={code}
          onChange={(event) => setCode(event.target.value.replace(/[^0-9]/g, ""))} /></label>}
      <PasswordField inputRef={second} label="Confirm new password" value={confirm} change={(value) => { setConfirm(value); setErrors({ ...errors, confirm: undefined }); }}
        error={errors.confirm} autoComplete="new-password" />
      <button className="button button-primary button-wide" disabled={busy}>{busy ? "Updating password…" : "Update password"} <ArrowRight size={16} strokeWidth={1.5} aria-hidden="true" /></button>
    </form>
    {note && <p role="alert" className="field-error signin-error">{note}</p>}
  </>;
}

function Renew({ kind }: { kind: "signup" | "recovery" }) {
  const router = useRouter();
  const [email, setEmail] = useState("");
  const [error, setError] = useState<string>();
  const [sent, setSent] = useState(false);
  const [note, setNote] = useState("");
  const [busy, setBusy] = useState(false);
  const input = useRef<HTMLInputElement>(null);
  if (sent) return <CheckEmail sent={{ email: email.trim(), kind }} back={() => setSent(false)} signIn={() => router.push("/workspace")} />;
  return <>
    <form className="signin-form" noValidate aria-busy={busy} onSubmit={async (event) => {
      event.preventDefault();
      if (busy) return;
      const problem = emailProblem(email.trim());
      setError(problem);
      if (problem) return input.current?.focus();
      setBusy(true);
      try { await api(kind === "signup" ? "account/resend" : "account/recover", { body: { email: email.trim() } }); setSent(true); }
      catch (failure) { setNote(failure instanceof ApiError && failure.status === 429 ? "Too many attempts. Wait a few minutes, then try again." : "Barya could not send the link."); }
      finally { setBusy(false); }
    }}>
      <EmailField inputRef={input} value={email} change={(value) => { setEmail(value); setError(undefined); }} error={error} autoComplete="username" />
      <button className="button button-primary button-wide" disabled={busy}>{busy ? "Sending…" : kind === "signup" ? "Send a new confirmation link" : "Send a new reset link"}</button>
    </form>
    {note && <p role="alert" className="field-error signin-error">{note}</p>}
  </>;
}
