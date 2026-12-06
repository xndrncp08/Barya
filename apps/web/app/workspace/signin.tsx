"use client";

import Link from "next/link";
import { useRef, useState } from "react";
import { ArrowRight, ArrowUpRight, Eye, EyeOff, Info } from "lucide-react";
import { ApiError, api, type User } from "@/lib/model";
import { OrbitMark, Wordmark } from "../ui/orbit";

type Errors = { email?: string; password?: string };

export function SignIn({ sampleAvailable, signedIn, expired, logoutNotice }: { sampleAvailable: boolean; signedIn: (user: User) => Promise<void>; expired: boolean; logoutNotice: string }) {
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState("");
  const [errors, setErrors] = useState<Errors>({});
  const [visible, setVisible] = useState(false);
  const email = useRef<HTMLInputElement>(null);
  const password = useRef<HTMLInputElement>(null);

  async function enter(path: string, body: unknown) {
    setBusy(true);
    setNote("");
    try { await signedIn(await api<User>(path, { body })); }
    catch (error) {
      setNote(error instanceof ApiError && error.status === 401 ? "The email or password is not correct." :
        error instanceof Error ? error.message : "Barya could not sign you in.");
    } finally { setBusy(false); }
  }

  return <main className="signin">
    <div className="signin-brand" aria-hidden="true">
      <OrbitMark size={220} reveal />
      <p className="signin-motto">Money meets time.</p>
      <p className="signin-brand-note">Your accounts, the hours you work and the cash ahead, on one instrument.</p>
    </div>
    <div className="signin-main">
    <header className="signin-top">
      <Link href="/" className="signin-home" aria-label="Barya home"><OrbitMark size={24} /><Wordmark height={16} /></Link>
    </header>
    <section className="signin-panel" aria-labelledby="signin-heading">
      <OrbitMark size={56} reveal className="signin-mark" />
      <h1 id="signin-heading">Sign in to Barya</h1>
      <p className="signin-lede">Your accounts, work and forecast, in one workspace.</p>
      {logoutNotice && <p className="notice notice-quiet" role="status">{logoutNotice}</p>}
      {expired && <p className="notice notice-quiet" role="status"><Info size={16} strokeWidth={1.5} aria-hidden="true" />Your session expired. Sign in again; changes saved on this device are kept and will sync.</p>}
      <form className="signin-form" noValidate onSubmit={(event) => {
        event.preventDefault();
        const data = new FormData(event.currentTarget);
        const address = String(data.get("email") ?? "").trim();
        const secret = String(data.get("password") ?? "");
        const found: Errors = {
          ...(!address ? { email: "Enter your email address." } : !email.current?.validity.valid ? { email: "Enter an email address like name@example.com." } : {}),
          ...(!secret ? { password: "Enter your password." } : {}),
        };
        setErrors(found);
        if (found.email) return email.current?.focus();
        if (found.password) return password.current?.focus();
        void enter("session", { email: address, password: secret });
      }}>
        <label className="field"><span className="field-label">Email</span>
          <input ref={email} name="email" type="email" autoComplete="username" inputMode="email" required aria-invalid={errors.email ? true : undefined}
            aria-describedby={errors.email ? "email-error" : undefined} onInput={() => errors.email && setErrors({ ...errors, email: undefined })} />
          {errors.email && <small id="email-error" className="field-error">{errors.email}</small>}
        </label>
        <div className="field"><label className="field-label" htmlFor="signin-password">Password</label>
          <span className="password-field">
            <input ref={password} id="signin-password" name="password" type={visible ? "text" : "password"} autoComplete="current-password" required aria-invalid={errors.password ? true : undefined}
              aria-describedby={errors.password ? "password-error" : undefined} onInput={() => errors.password && setErrors({ ...errors, password: undefined })} />
            <button type="button" className="icon-button" aria-label="Show password" aria-pressed={visible} onClick={() => setVisible(!visible)}>
              {visible ? <EyeOff size={16} strokeWidth={1.5} aria-hidden="true" /> : <Eye size={16} strokeWidth={1.5} aria-hidden="true" />}</button>
          </span>
          {errors.password && <small id="password-error" className="field-error">{errors.password}</small>}
        </div>
        <button className="button button-primary button-wide" disabled={busy}>{busy ? "Signing in…" : "Sign in"} <ArrowRight size={16} strokeWidth={1.5} aria-hidden="true" /></button>
      </form>
      {note && <p role="alert" className="field-error signin-error">{note}</p>}
      {sampleAvailable && <>
        <div className="signin-or" aria-hidden="true"><span>or</span></div>
        <button className="button button-outline button-wide" onClick={() => void enter("session/sample", {})} disabled={busy}>Open sample workspace <ArrowUpRight size={16} strokeWidth={1.5} aria-hidden="true" /></button>
      </>}
      <p className="signin-foot">Accounts are created by the administrator.</p>
    </section>
    </div>
  </main>;
}
