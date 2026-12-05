"use client";

import Image from "next/image";
import Link from "next/link";
import { useEffect, useMemo, useState } from "react";
import dynamic from "next/dynamic";
import { QueryClient, QueryClientProvider, keepPreviousData, useQuery, useQueryClient } from "@tanstack/react-query";
import { liveQuery } from "dexie";
import {
  ArrowRight, ArrowUpRight, BookOpen, BriefcaseBusiness, CalendarRange, CircleAlert, Command, FlaskConical, GitBranch, Inbox as InboxIcon, Orbit,
  LogOut, Newspaper, Plus, ReceiptText, Search, Sun, TrendingUp, Wallet as WalletIcon, Workflow,
} from "lucide-react";
import { ApiError, api, currencies, emptyPlans, entryNames, type Account, type Currency, type Draft, type Entry, type Forecast, type Mutation, type User, type Wallet } from "@/lib/model";
import { dateLabel, dayKey } from "@/lib/money";
import { enqueue, getRecord, getSession, replay, resolveQueue, setSession, synchronizeWallet } from "@/lib/offline";
import { AccountRows, EntryAmount, EntryRows } from "./figures";
import { AddForm, Dialog } from "./forms";
import { Reconciliation } from "./reconciliation";
import { Work } from "./work";
import { Paycheques } from "./paycheques";
import { ForecastView } from "./future";
import { Today } from "./today";
import { InboxView, attention } from "./inbox";
import { recordForecast, useForegroundAutopilot, useInbox } from "./queries";

// Larger instruments load when first opened, keeping Today's bundle small.
const loading = () => <p className="empty" role="status">Loading…</p>;
const Chronos = dynamic(() => import("./chronos").then((module) => module.Chronos), { loading });
const Multiverse = dynamic(() => import("./multiverse").then((module) => module.Multiverse), { loading });
const DecisionLab = dynamic(() => import("./decisions").then((module) => module.DecisionLab), { loading });
const Autopilot = dynamic(() => import("./autopilot").then((module) => module.Autopilot), { loading });

const sessionKey = ["session"];
const navigation = [
  { key: "overview", label: "Today", icon: Sun },
  { key: "wallet", label: "Money", icon: WalletIcon },
  { key: "work", label: "Work", icon: BriefcaseBusiness },
  { key: "future", label: "Future", icon: Orbit },
] as const;
type Page = typeof navigation[number]["key"];
// Each workspace holds views with their own deep links. Autopilot sits in Money because its envelopes are
// allocations of money; Today stays a briefing that reports what Autopilot did through the inbox.
const views = {
  overview: [{ key: "overview", label: "Briefing", icon: Newspaper }, { key: "inbox", label: "Inbox", icon: InboxIcon }],
  wallet: [{ key: "wallet", label: "Ledger", icon: BookOpen }, { key: "autopilot", label: "Autopilot", icon: Workflow }],
  work: [{ key: "work", label: "Jobs", icon: BriefcaseBusiness }, { key: "paycheques", label: "Paycheques", icon: ReceiptText }],
  future: [
    { key: "future", label: "Forecast", icon: TrendingUp }, { key: "chronos", label: "Chronos", icon: CalendarRange },
    { key: "multiverse", label: "Multiverse", icon: GitBranch }, { key: "decisions", label: "Decision Lab", icon: FlaskConical },
  ],
} as const;
type Destination = typeof views[Page][number]["key"];
const destinations = Object.values(views).flat();
const pageOf = (destination: Destination) => (Object.keys(views) as Page[]).find((page) => views[page].some(({ key }) => key === destination))!;
const commands = [...navigation, ...destinations.filter(({ key }) => !navigation.some((item) => item.key === key))];
const planChanges: Partial<Record<Mutation["kind"], string>> = {
  employment: "Employment terms", shift: "Shifts", obligation: "Recurring bill", earning: "Irregular pay",
  reconciliation: "Paycheque match", retire: "Removal", reverse: "Transaction reversal", scenario: "Scenario",
  alert: "Inbox decision", preferences: "Sentinel settings", automation: "Autopilot rule",
};
function pendingLabel(mutation: Mutation) {
  if (mutation.statement) return `Pay statement for ${dateLabel(mutation.statement.payDate)}`;
  return mutation.description ?? mutation.name ?? planChanges[mutation.kind] ?? "Change";
}
type Modal = "account" | "expense" | "command" | Entry | { account: Account };

export function Workspace({ sampleAvailable }: { sampleAvailable: boolean }) {
  useEffect(() => {
    if (process.env.NODE_ENV !== "production" || !("serviceWorker" in navigator)) return;
    void navigator.serviceWorker.register("/workspace-worker.js").then(() => navigator.serviceWorker.ready).then((registration) => {
      const assets = performance.getEntriesByType("resource").map((entry) => entry.name).filter((name) => {
        const url = new URL(name);
        return url.origin === location.origin && (url.pathname.startsWith("/_next/static/") || url.pathname.startsWith("/brand/"));
      });
      registration.active?.postMessage({ type: "PREFETCH_SHELL", assets });
    }).catch(() => undefined);
  }, []);
  const [client] = useState(() => new QueryClient({ defaultOptions: { queries: { retry: false, networkMode: "always" } } }));
  return <QueryClientProvider client={client}><SessionGate sampleAvailable={sampleAvailable} /></QueryClientProvider>;
}

function SessionGate({ sampleAvailable }: { sampleAvailable: boolean }) {
  const client = useQueryClient();
  const session = useQuery({
    queryKey: sessionKey,
    staleTime: Infinity,
    queryFn: async ({ signal }) => {
      const local = await getSession().catch(() => undefined);
      if (local && !local.user) return null;
      try {
        const user = await api<User>("me", { signal });
        await setSession(user).catch(() => undefined);
        return user;
      } catch (error) {
        if (error instanceof ApiError && error.status === 401) return null;
        return local?.user ?? null;
      }
    },
  });

  useEffect(() => {
    const subscription = liveQuery(getSession).subscribe({
      next(saved) {
        if (saved && client.getQueryData<User | null>(sessionKey)?.id !== saved.user?.id) {
          if (!saved.user || client.getQueryData(sessionKey)) client.setQueryData(sessionKey, null);
        }
      },
      error() { /* A blocked storage permission is surfaced when a wallet is opened. */ },
    });
    return () => subscription.unsubscribe();
  }, [client]);

  async function signedIn(user: User) {
    await setSession(user);
    client.setQueryData(sessionKey, user);
  }

  async function signOut() {
    await api("session/logout", { body: {} }).catch(() => undefined);
    await setSession();
    client.setQueryData(sessionKey, null);
  }

  if (session.isPending) return <main className="workspace-loading"><Image src="/brand/symbol.svg" alt="" width={54} height={54} /><p role="status">Opening Barya…</p></main>;
  if (!session.data) return <SignIn sampleAvailable={sampleAvailable} signedIn={signedIn} />;
  const current = session.data;
  return <Desk key={current.id} user={current} signOut={signOut} signInAgain={() => client.setQueryData(sessionKey, null)} />;
}

function SignIn({ sampleAvailable, signedIn }: { sampleAvailable: boolean; signedIn: (user: User) => Promise<void> }) {
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState("");
  async function enter(path: string, body: unknown) {
    setBusy(true);
    setNote("");
    try { await signedIn(await api<User>(path, { body })); }
    catch (error) { setNote(error instanceof Error ? error.message : "Barya could not sign you in."); }
    finally { setBusy(false); }
  }
  return <main className="signin">
    <section className="signin-brand">
      <Link href="/" aria-label="Barya home"><Image src="/brand/wordmark-dark.svg" alt="" width={136} height={44} priority /></Link>
      <Image className="signin-orbit" src="/brand/orbit.svg" alt="" width={420} height={420} />
      <p>Money meets <em>time.</em></p>
    </section>
    <section className="signin-form">
      <div>
        <h1>Open your workspace.</h1>
        <p>Sign in with your Barya account.</p>
        <form className="stack-form" onSubmit={(event) => {
          event.preventDefault();
          const data = new FormData(event.currentTarget);
          void enter("session", { email: data.get("email"), password: data.get("password") });
        }}>
          <label>Email<input name="email" type="email" autoComplete="username" required /></label>
          <label>Password<input name="password" type="password" autoComplete="current-password" required /></label>
          <button className="button button-primary" disabled={busy}>Sign in <ArrowRight size={17} /></button>
        </form>
        {sampleAvailable && <button className="button button-outline sample-button" onClick={() => void enter("session/sample", {})} disabled={busy}>Open sample workspace <ArrowUpRight size={17} /></button>}
        {note && <p role="alert" className="field-error">{note}</p>}
      </div>
    </section>
  </main>;
}

function Desk({ user, signOut, signInAgain }: { user: User; signOut: () => Promise<void>; signInAgain: () => void }) {
  const client = useQueryClient();
  const walletKey = useMemo(() => ["wallet", user.id], [user.id]);
  const [record, setRecord] = useState<Awaited<ReturnType<typeof getRecord>>>();
  const [cacheError, setCacheError] = useState(false);
  const [destination, setDestination] = useState<Destination>("overview");
  const page = pageOf(destination);
  const [horizon, setHorizon] = useState(60);
  const [reviewed, setReviewed] = useState<Record<string, number>>({});
  const [currency, setCurrency] = useState<Currency>("CAD");
  const [filter, setFilter] = useState("");
  const [entryFilter, setEntryFilter] = useState("");
  const [commandFilter, setCommandFilter] = useState("");
  const [modal, setModal] = useState<Modal>();
  const [message, setMessage] = useState("");
  const [offline, setOffline] = useState(false);
  const [reversing, setReversing] = useState(false);

  useEffect(() => {
    const subscription = liveQuery(() => getRecord(user.id)).subscribe({ next: setRecord, error: () => setCacheError(true) });
    const fromHash = () => {
      const next = window.location.hash.slice(1);
      setDestination(destinations.find(({ key }) => key === next)?.key ?? "overview");
    };
    const connection = () => setOffline(!navigator.onLine);
    const keyboard = (event: KeyboardEvent) => {
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === "k") {
        event.preventDefault();
        setCommandFilter("");
        setModal("command");
      }
    };
    fromHash();
    connection();
    window.addEventListener("hashchange", fromHash);
    window.addEventListener("online", connection);
    window.addEventListener("offline", connection);
    window.addEventListener("keydown", keyboard);
    return () => {
      subscription.unsubscribe();
      window.removeEventListener("hashchange", fromHash);
      window.removeEventListener("online", connection);
      window.removeEventListener("offline", connection);
      window.removeEventListener("keydown", keyboard);
    };
  }, [user.id]);

  const sync = useQuery({
    queryKey: walletKey,
    // shortcut: foreground polling, add Realtime wakeups after hosted verification.
    refetchInterval: offline ? false : 4000,
    queryFn: ({ signal }) => synchronizeWallet(user.id, signal),
  });

  const head = record?.queue[0];
  const headID = head?.mutation.id;
  const headBlocked = !!head?.issue;
  const pending = record?.queue.length ?? 0;
  const authExpired = sync.error instanceof ApiError && sync.error.status === 401;
  const cursorAhead = sync.error instanceof ApiError && sync.error.code === "cursor_ahead";
  const connected = !offline && !sync.isError && sync.isSuccess;
  useEffect(() => {
    if (!headID || headBlocked || offline || authExpired || cursorAhead) return;
    const controller = new AbortController();
    const flush = async () => {
      try { await replay(user.id, controller.signal); }
      catch (error) {
        if (!controller.signal.aborted && error instanceof ApiError && (error.status === 401 || error.code === "cursor_ahead")) {
          void client.invalidateQueries({ queryKey: walletKey });
        }
      }
    };
    void flush();
    const timer = window.setInterval(() => void flush(), 4000);
    return () => { controller.abort(); window.clearInterval(timer); };
  }, [authExpired, client, cursorAhead, headID, headBlocked, offline, user.id, walletKey]);

  function go(next: Destination) {
    window.location.hash = next === "overview" ? "" : next;
    setDestination(next);
    setModal(undefined);
  }

  async function submit(draft: Draft) {
    await enqueue(user.id, draft);
    setModal(undefined);
    setMessage(connected ? "Change queued for sync." : "Saved on this device. It will sync when Barya reconnects.");
  }

  async function review(decision: "retry" | "discard") {
    if (!headID || cursorAhead) return;
    setMessage("");
    try {
      const latest = await api<Wallet>("wallet", { owner: user.id });
      const reviewed = await resolveQueue(user.id, headID, decision, latest);
      if (!reviewed) return;
      setMessage(decision === "discard" ? "Queued change discarded." : "Queued change resubmitted against the latest ledger.");
    } catch (error) {
      setMessage(error instanceof Error ? error.message : "Barya could not refresh the ledger.");
    }
  }

  function chooseEntry(entry: Entry) {
    setReversing(false);
    setModal(entry);
  }

  const wallet = record?.wallet;
  const plans = wallet?.plans ?? emptyPlans;
  const day = dayKey();
  const seenKey = `barya-forecast-seen:${user.id}:${currency}`;
  // The first forecast a device sees becomes its baseline; later visits explain changes since then.
  const seen = wallet ? Math.min(reviewed[seenKey] ?? storedVersion(seenKey) ?? wallet.version, wallet.version) : undefined;
  const compareVersion = wallet && seen !== undefined && seen < wallet.version ? seen : undefined;
  const forecast = useQuery({
    queryKey: ["forecast", user.id, currency, horizon, day, wallet?.version, compareVersion],
    enabled: !!wallet && !offline,
    placeholderData: keepPreviousData,
    queryFn: ({ signal }) => {
      if (storedVersion(seenKey) === undefined && seen !== undefined) rememberVersion(seenKey, seen);
      return api<Forecast>("forecast", { owner: user.id, signal, body: {
      currency, anchorDate: day, days: horizon, ...(compareVersion === undefined ? {} : { compareVersion }),
    } });
    },
  });
  function acknowledge() {
    const version = forecast.data?.walletVersion;
    if (version === undefined) return;
    rememberVersion(seenKey, version);
    setReviewed((current) => ({ ...current, [seenKey]: version }));
  }
  const accounts = wallet?.accounts ?? [];
  const entries = useMemo(() => [...(wallet?.entries ?? [])].sort((first, second) => second.date.localeCompare(first.date)), [wallet]);
  const visible = entries.filter((entry) =>
    (!entryFilter || entry.kind === entryFilter) &&
    `${entry.description} ${entryNames[entry.kind]} ${accounts.find(({ id }) => id === entry.accountId)?.name ?? ""}`.toLowerCase().includes(filter.trim().toLowerCase()));
  const queue = useMemo(() => record?.queue ?? [], [record]);
  const inbox = useInbox(user.id, wallet?.version, offline);
  useForegroundAutopilot(user.id, wallet?.version, connected && pending === 0);
  const projected = forecast.data;
  useEffect(() => {
    if (projected && projected.anchorDate === day) recordForecast(user.id, projected.currency, day, projected.walletVersion);
  }, [day, projected, user.id]);
  const currentForecast = forecast.data?.currency === currency ? forecast.data : undefined;
  const selection = typeof modal === "object" ? modal : undefined;
  const reconciliation = selection && "account" in selection ? selection.account : undefined;
  const detail = selection && "accountId" in selection ? selection : undefined;
  const wasReversed = detail && entries.some((entry) => entry.reversalOf === detail.id);
  const activeNavigation = navigation.find(({ key }) => key === page)!;

  return <div className="desk">
    <a className="skip-link" href="#content">Skip to content</a>
    <aside className="sidebar">
      <Link href="/workspace" className="workspace-brand" aria-label="Barya overview" onClick={(event) => { event.preventDefault(); go("overview"); }}>
        <Image src="/brand/wordmark.svg" alt="" width={117} height={39} className="wordmark-light" priority />
        <Image src="/brand/wordmark-dark.svg" alt="" width={117} height={39} className="wordmark-dark" priority />
      </Link>
      <nav aria-label="Workspace">{navigation.map(({ key, label, icon: Icon }) =>
        <a key={key} href={key === "overview" ? "/workspace" : `/workspace#${key}`} aria-current={page === key ? "page" : undefined}
          onClick={(event) => { event.preventDefault(); go(key); }}><Icon size={20} strokeWidth={1.65} /><span>{label}</span></a>)}</nav>
      <div className="sidebar-footer">
        {user.demo && <span className="sample-label">Sample</span>}
        <span className={`sync-dot ${connected ? "synced" : ""}`} />
        <span>{authExpired ? "Session expired" : offline ? "Offline" : sync.isError ? "Sync interrupted" : connected ? "Connected" : "Connecting"}</span>
        <button className="icon-button" aria-label="Sign out" onClick={() => void signOut()}><LogOut size={17} /></button>
      </div>
    </aside>
    <main className="work-main" id="content">
      <header className="desk-bar">
        <span className="breadcrumb"><activeNavigation.icon size={17} /> <span>{activeNavigation.label}</span></span>
        <button className="search-trigger" onClick={() => { setCommandFilter(""); setModal("command"); }}>
          <Search size={16} aria-hidden="true" /><span className="search-label">Search or jump to…</span><kbd aria-hidden="true"><Command size={12} /> K</kbd>
        </button>
        <button className="button button-primary top-add" disabled={!wallet} onClick={() => wallet && setModal(accounts.length ? "expense" : "account")}><Plus size={18} /><span>{accounts.length ? "Add transaction" : "Add account"}</span></button>
      </header>
      <div className="workspace-body">
        {cursorAhead && <div className="notice" role="alert">
          <CircleAlert size={18} /><span>This device has a newer ledger revision than the server. Your saved records and drafts are still here. Retry once the server recovers.</span>
          <button className="text-button" onClick={() => void sync.refetch()}>Retry sync</button>
        </div>}
        {authExpired && <div className="notice" role="alert"><CircleAlert size={18} /><span>Sign in again to sync. Pending changes are saved on this device.</span><button className="text-button" onClick={signInAgain}>Sign in</button></div>}
        {cacheError && <div className="notice" role="alert"><CircleAlert size={18} /><span>Barya needs local storage to save changes on this device.</span></div>}
        {head?.issue && <div className="notice issue" role="alert"><CircleAlert size={18} /><div><strong>Review a pending change</strong>
          <p>{pendingLabel(head.mutation)} · {head.issue.message}</p></div>
          <div className="issue-actions">
            {head.issue.code === "version_conflict" && <button className="text-button" onClick={() => void review("retry")} disabled={cursorAhead}>Apply to latest ledger</button>}
            <button className="text-button" onClick={() => void review("discard")} disabled={cursorAhead}>Discard change</button>
          </div>
        </div>}
        <div className="sync-message" role="status">{pending > 0 || !message.startsWith("Change queued") ? message : ""}{pending > 0 && <span> {pending} pending {pending === 1 ? "change" : "changes"}.</span>}</div>
        {!wallet ? <section className="panel loading-panel"><h1>{sync.isError ? "Wallet unavailable" : "Opening your wallet"}</h1><p>{sync.isError ? "Connect to Barya to load your financial records." : "Fetching your accounts and ledger…"}</p>
          {sync.isError && !authExpired && <button className="button button-outline" onClick={() => void sync.refetch()}>Try again</button>}</section>
          : <>
            <div className="page-heading">
              <div><p className="heading-date">{new Intl.DateTimeFormat("en-CA", { dateStyle: "full", timeZone: "UTC" }).format(new Date(`${day}T12:00:00Z`))}</p>
                <h1>{activeNavigation.label}</h1></div>
              {(page === "overview" || page === "future") && destination !== "inbox" && <label className="currency-picker"><span>Currency</span><select value={currency} onChange={(event) => setCurrency(event.target.value as Currency)}>{currencies.map((unit) => <option key={unit}>{unit}</option>)}</select></label>}
              {page === "wallet" && <button className="button button-outline" onClick={() => setModal("account")}><Plus size={17} /> Add account</button>}
            </div>
            <nav className="subnav" aria-label={`${activeNavigation.label} views`}>{views[page].map(({ key, label, icon: Icon }) =>
              <a key={key} href={key === "overview" ? "/workspace" : `/workspace#${key}`} aria-current={destination === key ? "page" : undefined}
                onClick={(event) => { event.preventDefault(); go(key); }}><Icon size={16} />{label}{key === "inbox" && inbox.data ? <span className="count figure">{attention(inbox.data, queue)}</span> : null}</a>)}</nav>
            {destination === "overview" && <Today wallet={wallet} currency={currency} forecast={currentForecast} inbox={inbox.data} queue={queue}
              forecastNote={offline || forecast.isError ? "Forecasts need a connection; your saved ledger is still here." : "Projecting your cash…"}
              go={(next) => { if (next === "wallet") setFilter(""); go(next); }} chooseEntry={chooseEntry} acknowledge={acknowledge} reconcile={(account) => setModal({ account })} />}
            {destination === "inbox" && <InboxView inbox={inbox.data} loading={inbox.isFetching} failed={inbox.isError || offline} wallet={wallet} queue={queue}
              labels={queue.map(({ mutation }) => pendingLabel(mutation))} submit={submit} go={go} chooseEntry={chooseEntry} review={(decision) => void review(decision)} />}
            {destination === "autopilot" && <Autopilot owner={user.id} wallet={wallet} offline={offline} submit={submit} />}
            {destination === "decisions" && <DecisionLab owner={user.id} wallet={wallet} currency={currency} offline={offline} submit={submit}
              payday={currentForecast?.events.find((event) => event.kind === "paycheck")?.date} />}
            {destination === "wallet" && <div className="wallet-grid">
              <section className="panel"><header className="panel-header"><h2>Accounts</h2></header><AccountRows accounts={accounts} reconcile={(account) => setModal({ account })} /></section>
              <section className="panel">
                <header className="panel-header"><h2>Ledger</h2><span className="muted">{visible.length} entries</span></header>
                <div className="ledger-filters">
                  <label className="filter-box"><Search size={16} /><input type="search" value={filter} onChange={(event) => setFilter(event.target.value)} aria-label="Search transactions" placeholder="Search transactions" /></label>
                  <select value={entryFilter} onChange={(event) => setEntryFilter(event.target.value)} aria-label="Filter transaction type"><option value="">All types</option>
                    {Object.entries(entryNames).map(([value, label]) => <option key={value} value={value}>{label}</option>)}</select>
                </div>
                <EntryRows accounts={accounts} entries={visible} choose={chooseEntry} />
              </section>
            </div>}
            {destination === "paycheques" && <Paycheques owner={user.id} wallet={wallet} submit={submit} offline={offline} />}
            {destination === "work" && <Work plans={plans} accounts={accounts} forecast={forecast.data?.currency === "CAD" ? forecast.data : undefined}
              loading={forecast.isFetching} submit={submit} />}
            {destination === "future" && <ForecastView forecast={forecast.data} currency={currency} loading={forecast.isFetching} offline={offline || forecast.isError}
              horizon={horizon} setHorizon={setHorizon} acknowledge={acknowledge} obligations={plans.obligations}
              accounts={accounts.filter((account) => account.kind !== "credit")} submit={submit} />}
            {destination === "multiverse" && <Multiverse owner={user.id} wallet={wallet} currency={currency} offline={offline} submit={submit} openBills={() => go("future")} />}
            {destination === "chronos" && <Chronos owner={user.id} wallet={wallet} currency={currency} offline={offline} chooseEntry={chooseEntry} go={go} />}
          </>}
      </div>
    </main>
    {(modal === "account" || modal === "expense") && <Dialog title={modal === "account" ? "Add account" : "New transaction"} close={() => setModal(undefined)}>
      <AddForm accounts={accounts} initialKind={modal} submit={submit} />
    </Dialog>}
    {modal === "command" && <Dialog title="Find in Barya" close={() => setModal(undefined)}>
      <div className="command-list"><label className="filter-box"><Search size={17} /><input autoFocus type="search" placeholder="Search transactions or go to a view" aria-label="Command search" value={commandFilter} onChange={(event) => setCommandFilter(event.target.value)} /></label>
        {commands.filter(({ label }) => label.toLowerCase().includes(commandFilter.toLowerCase())).map(({ key, label, icon: Icon }) =>
          <button key={key} onClick={() => go(key)}><Icon size={18} />{label}<ArrowRight size={16} /></button>)}
        {wallet && commandFilter.trim() && <button onClick={() => { setFilter(commandFilter.trim()); setEntryFilter(""); go("wallet"); }}><Search size={18} />Search ledger for “{commandFilter.trim()}”<ArrowRight size={16} /></button>}
      </div>
    </Dialog>}
    {reconciliation && <Dialog title={reconciliation.name} close={() => setModal(undefined)}>
      <Reconciliation account={reconciliation} owner={user.id} version={wallet?.version} />
    </Dialog>}
    {detail && <Dialog title={detail.description} close={() => { setModal(undefined); setReversing(false); }}>
      <div className="entry-detail">
        <EntryAmount entry={detail} />
        <dl><div><dt>Type</dt><dd>{entryNames[detail.kind]}</dd></div><div><dt>Date</dt><dd>{dateLabel(detail.date)}</dd></div>
          <div><dt>Account</dt><dd>{accounts.find(({ id }) => id === detail.accountId)?.name}</dd></div>
          {detail.counterpartyId && <div><dt>To account</dt><dd>{accounts.find(({ id }) => id === detail.counterpartyId)?.name}</dd></div>}</dl>
        {wasReversed && <p className="muted">This entry has been reversed.</p>}
        {!wasReversed && detail.kind !== "reversal" && detail.date <= day && (reversing ? <>
          <p>Post a matching reversal dated today? The original entry stays in your ledger.</p>
          <button className="button button-primary" onClick={() => void submit({ kind: "reverse", entryId: detail.id, date: day }).then(() => setReversing(false)).catch((error) => setMessage(error.message))}>Confirm reversal</button>
        </> : <button className="button button-outline" onClick={() => setReversing(true)}>Reverse entry</button>)}
      </div>
    </Dialog>}
  </div>;
}

function storedVersion(key: string) {
  try {
    const value = localStorage.getItem(key);
    return value !== null && Number.isSafeInteger(Number(value)) ? Number(value) : undefined;
  } catch { return undefined; }
}

function rememberVersion(key: string, version: number) {
  try { localStorage.setItem(key, String(version)); } catch { /* Without storage the review baseline lasts this session. */ }
}
