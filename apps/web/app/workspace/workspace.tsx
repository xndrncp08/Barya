"use client";

import { useEffect, useMemo, useState, type KeyboardEvent } from "react";
import dynamic from "next/dynamic";
import { MotionConfig, motion } from "motion/react";
import { lively, useSpotlight } from "../ui/motion";
import { QueryClient, QueryClientProvider, useQuery, useQueryClient } from "@tanstack/react-query";
import { liveQuery } from "dexie";
import {
  Activity, ArrowRight, BookOpen, BriefcaseBusiness, CalendarRange, CircleAlert, CircleUserRound, FlaskConical, GitBranch, Inbox as InboxIcon, LogOut, Newspaper,
  Orbit, Network, Radio, Rewind, Route, Plus, ReceiptText, Search, ShieldCheck, Sun, TrendingUp, Wallet as WalletIcon, Workflow,
} from "lucide-react";
import { ApiError, api, currencies, emptyPlans, type Account, type Currency, type Draft, type Entry, type Forecast, type GravityID, type Mutation, type User, type Wallet } from "@/lib/model";
import { cents, money, dateLabel, dayKey } from "@/lib/money";
import { enqueue, getRecord, getSession, replay, resolveQueue, setSession, synchronizeWallet } from "@/lib/offline";
import { OrbitMark, Wordmark } from "../ui/orbit";
import { Skeleton, StatusIndicator, Tabs, type SyncState } from "../ui/controls";
import { AddForm, Dialog } from "./forms";
import { Work } from "./work";
import { Paycheques } from "./paycheques";
import { ForecastView } from "./future";
import { Today } from "./today";
import { InboxView, attention } from "./inbox";
import { EntryInspector, Money } from "./money";
import { SignIn } from "./signin";
import { recordForecast, useForegroundAutopilot, useInbox } from "./queries";

// Larger instruments load when first opened, keeping Today's bundle small.
const loading = () => <Skeleton lines={4} label="Loading view" />;
const Reconciliation = dynamic(() => import("./reconciliation").then(module => module.Reconciliation), { loading });
const Security = dynamic(() => import("./security").then(module => module.Security), { loading });
const Chronos = dynamic(() => import("./chronos").then((module) => module.Chronos), { loading });
const Multiverse = dynamic(() => import("./multiverse").then((module) => module.Multiverse), { loading });
const DecisionLab = dynamic(() => import("./decisions").then((module) => module.DecisionLab), { loading });
const Replay = dynamic(() => import("./replay").then(module => module.Replay), { loading });
const Pulse = dynamic(() => import("./pulse").then(module => module.Pulse), { loading });
const BlackBox = dynamic(() => import("./black-box").then(module => module.BlackBox), { loading });
const FlightPlan = dynamic(() => import("./flight-plan").then((module) => module.FlightPlan), { loading });
const Gravity = dynamic(() => import("./gravity").then((module) => module.Gravity), { loading });
const Goals = dynamic(() => import("./goals").then((module) => module.Goals), { loading });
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
    { key: "future", label: "Forecast", icon: TrendingUp }, { key: "replay", label: "Replay", icon: Rewind }, { key: "pulse", label: "Pulse", icon: Activity }, { key: "flight-plan", label: "Flight Plan", icon: Route }, { key: "black-box", label: "Black Box", icon: Radio }, { key: "gravity", label: "Gravity", icon: Network }, { key: "goals", label: "Goals", icon: Orbit }, { key: "chronos", label: "Chronos", icon: CalendarRange },
    { key: "multiverse", label: "Multiverse", icon: GitBranch }, { key: "decisions", label: "Decision Lab", icon: FlaskConical },
  ],
} as const;
type Destination = typeof views[Page][number]["key"];
const destinations = Object.values(views).flat();
const pageOf = (destination: Destination) => (Object.keys(views) as Page[]).find((page) => views[page].some(({ key }) => key === destination))!;
const href = (key: Destination) => key === "overview" ? "/workspace" : `/workspace#${key}`;
const planChanges: Partial<Record<Mutation["kind"], string>> = {
  employment: "Employment terms", shift: "Shifts", obligation: "Recurring bill", earning: "Irregular pay",
  reconciliation: "Paycheque match", retire: "Removal", reverse: "Transaction reversal", scenario: "Scenario", goal: "Savings goal",
  alert: "Inbox decision", preferences: "Sentinel settings", automation: "Autopilot rule",
};
function pendingLabel(mutation: Mutation) {
  if (mutation.statement) return `Pay statement for ${dateLabel(mutation.statement.payDate)}`;
  return mutation.goal?.name ?? mutation.description ?? mutation.name ?? planChanges[mutation.kind] ?? "Change";
}
const toolGroups = [
  ["Plan", ["future","goals","flight-plan"]],
  ["Understand", ["pulse","gravity","black-box"]],
  ["Look back", ["replay","chronos"]],
  ["Compare", ["multiverse","decisions"]],
] as const;

type Modal = "tools" | "account" | "expense" | "command" | Entry | { account: Account };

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
  const [logoutNotice, setLogoutNotice] = useState("");
  const [expired, setExpired] = useState(false);
  const session = useQuery({
    queryKey: sessionKey,
    staleTime: Infinity,
    queryFn: async ({ signal }) => {
      const local = await getSession().catch(() => undefined);
      if (local && !local.user && !local.challenge) return null;
      try {
        const user = await api<User>("me", { signal });
        // A session that still owes its authenticator code does not open the offline wallet.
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
        const current = client.getQueryData<User | null>(sessionKey);
        if (saved?.challenge && current?.mfa === "required") return;
        if (saved && current && current.id !== saved.user?.id) client.setQueryData(sessionKey, null);
      },
      error() { /* A blocked storage permission is surfaced when a wallet is opened. */ },
    });
    return () => subscription.unsubscribe();
  }, [client]);

  async function signedIn(user: User) {
    await setSession(user);
    setLogoutNotice("");
    setExpired(false);
    client.setQueryData(sessionKey, user);
  }

  async function signOut() {
    const result = await api<{ revoked: boolean }>("session/logout", { body: {} }).catch(() => null);
    setLogoutNotice(result?.revoked ? "" : "This workspace is closed. Barya could not confirm server sign-out.");
    await setSession();
    client.setQueryData(sessionKey, null);
  }

  if (session.isPending) return <main className="launch orbital-field"><OrbitMark size={56} reveal /><p role="status" className="inst">Opening Barya…</p></main>;
  if (!session.data || session.data.mfa === "required") return <SignIn sampleAvailable={sampleAvailable} signedIn={signedIn} expired={expired} logoutNotice={logoutNotice}
    challengeOwner={session.data?.id} />;
  const current = session.data;
  return <Desk key={current.id} user={current} signOut={signOut} signInAgain={() => { setExpired(true); client.setQueryData(sessionKey, null); }}
    signedOutWith={async (notice) => { await setSession(); setLogoutNotice(notice); client.setQueryData(sessionKey, null); }} />;
}

function Desk({ user, signOut, signInAgain, signedOutWith }: { user: User; signOut: () => Promise<void>; signInAgain: () => void; signedOutWith: (notice: string) => Promise<void> }) {
  const client = useQueryClient();
  const walletKey = useMemo(() => ["wallet", user.id], [user.id]);
  const [record, setRecord] = useState<Awaited<ReturnType<typeof getRecord>>>();
  const [cacheError, setCacheError] = useState(false);
  const [destination, setDestination] = useState<Destination>("overview");
  const [replayVersion, setReplayVersion] = useState<number>();
  const [trace, setTrace] = useState<GravityID>();
  const [flight, setFlight] = useState<{ id: string; target: Destination }>();
  const milestone = flight && (destination === flight.target || destination === "flight-plan") &&
    record?.flightPlan?.walletVersion === record?.wallet?.version && record?.flightPlan?.anchorDate === dayKey()
    ? record.flightPlan.milestones.find(s => s.id === flight.id) : undefined;
  const page = pageOf(destination);
  const [horizon, setHorizon] = useState(90);
  // The forecast API reaches 120 days; the flight deck extends to a year from Multiverse.
  const forecastDays = Math.min(horizon, 120);
  const [reviewed, setReviewed] = useState<Record<string, number>>({});
  const [currency, setCurrency] = useState<Currency>("CAD");
  const [filter, setFilter] = useState("");
  const [entryFilter, setEntryFilter] = useState("");
  const [commandFilter, setCommandFilter] = useState("");
  const [modal, setModal] = useState<Modal>();
  const [message, setMessage] = useState("");
  const [offline, setOffline] = useState(false);

  useEffect(() => {
    const subscription = liveQuery(() => getRecord(user.id)).subscribe({ next: setRecord, error: () => setCacheError(true) });
    const fromHash = () => {
      const next = window.location.hash.slice(1);
      if (next !== "black-box") setReplayVersion(undefined);
      if (next !== "gravity") setTrace(undefined);
      setFlight(current => current && (next === current.target || next === "flight-plan") ? current : undefined);
      setDestination(destinations.find(({ key }) => key === next)?.key ?? "overview");
    };
    const connection = () => setOffline(!navigator.onLine);
    const keyboard = (event: globalThis.KeyboardEvent) => {
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === "k") {
        event.preventDefault();
        setCommandFilter("");
        setModal("command");
        return;
      }
      // Keys 1–4 open the workspaces, except while typing, scrubbing a chart or inside a dialog.
      const workspace = ["1", "2", "3", "4"].indexOf(event.key);
      const target = event.target as HTMLElement | null;
      if (workspace < 0 || event.metaKey || event.ctrlKey || event.altKey || document.querySelector("dialog[open]") ||
        target?.closest("input, textarea, select, [contenteditable=true], [role=slider]")) return;
      event.preventDefault();
      const next = navigation[workspace].key;
      window.location.hash = next === "overview" ? "" : next;
      setDestination(next);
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

  async function submit(draft: Draft, basedOn?: number) {
    await enqueue(user.id, draft, basedOn);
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

  const wallet = record?.wallet;
  const plans = wallet?.plans ?? emptyPlans;
  const day = dayKey();
  const seenKey = `barya-forecast-seen:${user.id}:${currency}`;
  // The first forecast a device sees becomes its baseline; later visits explain changes since then.
  const seen = wallet ? Math.min(reviewed[seenKey] ?? storedVersion(seenKey) ?? wallet.version, wallet.version) : undefined;
  const compareVersion = wallet && seen !== undefined && seen < wallet.version ? seen : undefined;
  const forecast = useQuery({
    queryKey: ["forecast", user.id, currency, forecastDays, day, wallet?.version, compareVersion],
    enabled: !!wallet && !offline && ["overview","future","work","decisions"].includes(destination),
    staleTime: 60_000,
    queryFn: ({ signal }) => {
      if (storedVersion(seenKey) === undefined && seen !== undefined) rememberVersion(seenKey, seen);
      return api<Forecast>("forecast", { owner: user.id, signal, body: {
      currency, anchorDate: day, days: forecastDays, ...(compareVersion === undefined ? {} : { compareVersion }),
    } });
    },
  });
  function acknowledge() {
    const version = currentForecast?.walletVersion;
    if (version === undefined) return;
    rememberVersion(seenKey, version);
    setReviewed((current) => ({ ...current, [seenKey]: version }));
  }
  const accounts = wallet?.accounts ?? [];
  const entries = useMemo(() => [...(wallet?.entries ?? [])].sort((first, second) => second.date.localeCompare(first.date)), [wallet]);
  const queue = useMemo(() => record?.queue ?? [], [record]);
  const inbox = useInbox(user.id, wallet?.version, offline);
  useForegroundAutopilot(user.id, wallet?.version, connected && pending === 0);
  const projected = forecast.data;
  useEffect(() => {
    if (projected && projected.anchorDate === day) recordForecast(user.id, projected.currency, day, projected.walletVersion);
  }, [day, projected, user.id]);
  const currentForecast = projected && projected.currency === currency && projected.anchorDate === day &&
    projected.walletVersion === wallet?.version ? projected : undefined;
  const selection = typeof modal === "object" ? modal : undefined;
  const reconciliation = selection && "account" in selection ? selection.account : undefined;
  const detail = selection && "accountId" in selection ? selection : undefined;
  const primary = ["future","goals","pulse"];
  const tabs = page !== "future" ? views[page] : views.future.filter(({key}) =>
    primary.includes(destination) ? primary.includes(key) : key === "future" || key === destination);
  const active = navigation.find(({ key }) => key === page)!;
  const pageIndex = navigation.indexOf(active);
  const syncState: SyncState = authExpired ? "expired" : offline ? "offline" : sync.isError ? "interrupted" : connected ? "connected" : "connecting";
  const syncLabel = { expired: "Session expired", offline: "Offline", interrupted: "Sync interrupted", connected: "Connected", connecting: "Connecting" }[syncState];
  const addLabel = accounts.length ? "Add transaction" : "Add account";
  const inboxCount = inbox.data ? attention(inbox.data, queue) : undefined;
  const openCommand = () => { setCommandFilter(""); setModal("command"); };
  const [securityOpen, setSecurityOpen] = useState(false);
  const spotlight = useSpotlight<HTMLDivElement>();
  const accountTrigger = <button type="button" className="icon-button account-trigger" popoverTarget="account-menu" aria-label="Account"><CircleUserRound size={20} strokeWidth={1.5} aria-hidden="true" /><span className="account-trigger-label">Account</span></button>;

  return <MotionConfig reducedMotion="user"><div className="desk" data-page={page} ref={spotlight}>
    <div className="ambient" aria-hidden="true"><span className="glow-a" /><span className="glow-b" /><span className="glow-c" /></div>
    <a className="skip-link" href="#content">Skip to content</a>
    <div className="rail">
      <a href="/workspace" className="rail-mark" aria-label="Barya overview" onClick={(event) => { event.preventDefault(); go("overview"); }}><OrbitMark size={30} /><Wordmark height={19} /></a>
      <nav aria-label="Workspace" className="rail-nav" style={{ "--index": pageIndex } as React.CSSProperties}>
        {navigation.map(({ key, label, icon: Icon }, index) =>
          <a key={key} href={href(key)} aria-current={page === key ? "page" : undefined} aria-keyshortcuts={String(index + 1)}
            onClick={(event) => { event.preventDefault(); go(key); }}>{page === key && <motion.span layoutId="rail-pill" className="rail-pill" transition={lively} aria-hidden="true" />}<Icon size={20} strokeWidth={1.5} aria-hidden="true" /><span className="rail-label">{label}</span><kbd aria-hidden="true">{index + 1}</kbd></a>)}
      </nav>
      <div className="rail-foot">{user.demo && <span className="unit">Sample</span>}{accountTrigger}</div>
    </div>
    <div id="account-menu" popover="auto" className="popover account-menu">
      <h2>Settings</h2>
      <p className="inst">Signed in{user.demo ? " to the sample workspace" : ""}</p>
      {user.email && <p className="account-email">{user.email}</p>}
      {!user.demo && <button type="button" className="text-button" onClick={() => { document.getElementById("account-menu")?.hidePopover(); setSecurityOpen(true); }}>
        <ShieldCheck size={16} strokeWidth={1.5} aria-hidden="true" /> Security</button>}
      <button type="button" className="text-button" onClick={() => void signOut()}><LogOut size={16} strokeWidth={1.5} aria-hidden="true" /> Sign out</button>
    </div>

    {securityOpen && <Dialog title="Security" close={() => setSecurityOpen(false)} className="dialog-wide">
      <Security user={user} signedOut={async (notice) => { setSecurityOpen(false); await signedOutWith(notice); }} />
    </Dialog>}
    <div className="stage">
      <header className="topbar">
        <div className="topbar-row">
          <a href="/workspace" className="topbar-mark" aria-label="Barya overview" onClick={(event) => { event.preventDefault(); go("overview"); }}><OrbitMark size={24} /></a>
          <h1>{active.label}</h1>
          <time className="topbar-date inst" dateTime={day}>{new Intl.DateTimeFormat("en-CA", { weekday: "short", month: "short", day: "numeric", year: "numeric", timeZone: "UTC" }).format(new Date(`${day}T12:00:00Z`))}</time>
          <span className="topbar-spacer" />
          {(page === "overview" || page === "future") && destination !== "inbox" && destination !== "flight-plan" && destination !== "black-box" && destination !== "pulse" && destination !== "replay" && <label className="currency-picker"><span className="inst" aria-hidden="true">Currency</span>
            <select aria-label="Currency" value={currency} onChange={(event) => setCurrency(event.target.value as Currency)}>{currencies.map((unit) => <option key={unit}>{unit}</option>)}</select></label>}
          <StatusIndicator state={syncState} label={syncLabel} pending={pending} />
          <button className="search-trigger" onClick={openCommand} aria-keyshortcuts="Meta+K Control+K">
            <Search size={16} strokeWidth={1.5} aria-hidden="true" /><span className="search-label">Search or jump to</span><kbd aria-hidden="true">⌘K</kbd>
          </button>
          <span className="topbar-account">{accountTrigger}</span>
          <button className="button button-primary top-add" disabled={!wallet} onClick={() => wallet && setModal(accounts.length ? "expense" : "account")}>
            <Plus size={16} strokeWidth={1.75} aria-hidden="true" /><span className="top-add-label">{addLabel}</span></button>
        </div>
        <div className="topbar-sub">
          <Tabs label={`${active.label} views`} current={destination} onSelect={(key) => go(key as Destination)}
            items={tabs.map(({ key, label }) => ({ key, label, href: href(key), ...(key === "inbox" && inboxCount !== undefined ? { count: inboxCount } : {}) }))} />

          {page === "future" && <button className="text-button tool-trigger" aria-haspopup="dialog" onClick={()=>setModal("tools")}>All tools <Plus size={15} aria-hidden="true"/></button>}
        </div>
      </header>

      <main className="content" id="content">
        {cursorAhead && <div className="notice" role="alert">
          <CircleAlert size={16} strokeWidth={1.5} aria-hidden="true" /><span>This device has a newer ledger revision than the server. Your saved records and drafts are still here. Retry once the server recovers.</span>
          <button className="text-button" onClick={() => void sync.refetch()}>Retry sync</button>
        </div>}
        {authExpired && <div className="notice" role="alert"><CircleAlert size={16} strokeWidth={1.5} aria-hidden="true" /><span>Sign in again to sync. Pending changes are saved on this device.</span><button className="text-button" onClick={signInAgain}>Sign in</button></div>}
        {cacheError && <div className="notice" role="alert"><CircleAlert size={16} strokeWidth={1.5} aria-hidden="true" /><span>Barya needs local storage to save changes on this device.</span></div>}
        {head?.issue && <div className="notice issue" role="alert"><CircleAlert size={16} strokeWidth={1.5} aria-hidden="true" /><div><strong>Review a pending change</strong>
          <p>{pendingLabel(head.mutation)} · {head.issue.message}</p></div>
          <div className="issue-actions">
            {head.issue.code === "version_conflict" && <button className="text-button" onClick={() => void review("retry")} disabled={cursorAhead}>Apply to latest ledger</button>}
            <button className="text-button" onClick={() => void review("discard")} disabled={cursorAhead}>Discard change</button>
          </div>
        </div>}
        <div className="sync-message" role="status">{pending > 0 || !message.startsWith("Change queued") ? message : ""}{pending > 0 && <span> {pending} pending {pending === 1 ? "change" : "changes"}.</span>}</div>
        {!wallet ? <section className="pane opening" aria-labelledby="opening-heading">
          <h2 id="opening-heading">{sync.isError ? "Wallet unavailable" : "Opening your wallet"}</h2>
          <p>{sync.isError ? "Connect to Barya to load your financial records." : "Fetching your accounts and ledger…"}</p>
          {sync.isError && !authExpired ? <button className="button button-outline" onClick={() => void sync.refetch()}>Try again</button> : !sync.isError && <Skeleton lines={5} label="Loading wallet" />}
        </section> : <div className={`view view-${destination}`} key={destination}>
          {milestone && destination !== "flight-plan" && <div className="notice">
            <button className="text-button" onClick={() => go("flight-plan")}>Return to Flight Plan</button>
            <span>{dateLabel(milestone.date)} · {milestone.title}{milestone.amount && " · " + milestone.metric + " " + money(cents(milestone.amount), "CAD")}</span>
          </div>}
          {destination === "overview" && <Today wallet={wallet} currency={currency} forecast={currentForecast} inbox={inbox.data} queue={queue}
            forecastPending={forecast.isFetching && !offline}
            forecastNote={offline || forecast.isError ? "Forecasts need a connection; your saved ledger is still here." : "Projecting your cash…"}
            go={(next) => { if (next === "wallet") setFilter(""); go(next); }} chooseEntry={setModal} acknowledge={acknowledge} reconcile={(account) => setModal({ account })} addAccount={() => setModal("account")} />}
          {destination === "inbox" && <InboxView inbox={inbox.data} loading={inbox.isFetching} failed={inbox.isError || offline} wallet={wallet} queue={queue}
            labels={queue.map(({ mutation }) => pendingLabel(mutation))} submit={submit} go={go} chooseEntry={setModal} review={(decision) => void review(decision)} />}
          {destination === "autopilot" && <Autopilot owner={user.id} wallet={wallet} offline={offline} submit={submit} />}
          {destination === "replay" && <Replay owner={user.id} version={wallet.version} pending={queue.length > 0} offline={offline} cached={record?.playback} />}
          {destination === "pulse" && <Pulse owner={user.id} version={wallet.version} pending={queue.length > 0} offline={offline}
            cached={record?.pulse} go={(next, metric, version) => {
              setCurrency("CAD");
              if (next === "gravity") setTrace(metric.gravityNode);
              if (next === "black-box") setReplayVersion(version);
              if (next === "flight-plan" && metric.milestoneId) setFlight({id:metric.milestoneId, target:next});
              go(next);
            }} />}
          {destination === "black-box" && <BlackBox initial={replayVersion} owner={user.id} wallet={wallet} pending={queue.length > 0} offline={offline}
            cached={record?.recording} chooseEntry={setModal} go={(next, node) => { setTrace(node); setCurrency("CAD"); go(next); }} />}
          {destination === "flight-plan" && <FlightPlan owner={user.id} wallet={wallet} pending={queue.length > 0} offline={offline}
            cached={record?.flightPlan} initial={flight?.id} submit={submit} go={(next, id) => { setFlight({id, target:next}); setCurrency("CAD"); go(next); }} />}
          {destination === "gravity" && <Gravity initial={trace ?? milestone?.gravityNode} owner={user.id} wallet={wallet} currency={currency} offline={offline} pending={queue.length > 0} />}
          {destination === "goals" && <Goals owner={user.id} wallet={wallet} pending={queue.map(({ mutation }) => mutation)} offline={offline} cached={record?.goalForecast} submit={submit} />}
          {destination === "decisions" && <DecisionLab owner={user.id} wallet={wallet} currency={currency} offline={offline} submit={submit}
            payday={currentForecast?.events.find((event) => event.kind === "paycheck")?.date} />}
          {destination === "wallet" && <Money accounts={accounts} entries={entries} filter={filter} setFilter={setFilter} entryFilter={entryFilter} setEntryFilter={setEntryFilter}
            open={setModal} reconcile={(account) => setModal({ account })} addAccount={() => setModal("account")} submit={submit} day={day} failed={setMessage} />}
          {destination === "paycheques" && <Paycheques owner={user.id} wallet={wallet} submit={submit} offline={offline} />}
          {destination === "work" && <Work plans={plans} accounts={accounts} forecast={currentForecast?.currency === "CAD" ? currentForecast : undefined}
            loading={forecast.isFetching} submit={submit} />}
          {destination === "future" && <ForecastView owner={user.id} forecast={currentForecast} wallet={wallet} currency={currency} loading={forecast.isFetching} offline={offline || forecast.isError}
            horizon={horizon} setHorizon={setHorizon} acknowledge={acknowledge} obligations={plans.obligations}
            accounts={accounts.filter((account) => account.kind !== "credit")} submit={submit} />}
          {destination === "multiverse" && <Multiverse owner={user.id} wallet={wallet} currency={currency} offline={offline} submit={submit} openBills={() => go("future")} />}
          {destination === "chronos" && <Chronos owner={user.id} wallet={wallet} currency={currency} offline={offline} chooseEntry={setModal} go={go} />}
        </div>}
      </main>
    </div>

    {(modal === "account" || modal === "expense") && <Dialog title={modal === "account" ? "Add account" : "New transaction"} close={() => setModal(undefined)}>
      <AddForm accounts={accounts} initialKind={modal} submit={submit} />
    </Dialog>}
    {modal === "tools" && <Dialog title="Future tools" close={()=>setModal(undefined)}>
      <div className="future-tools">{toolGroups.map(([title,keys])=><section key={title}>
        <h3 className="inst">{title}</h3>
        {keys.map(key=>{
          const {label,icon:Icon}=views.future.find(v=>v.key===key)!;
          return <a key={key} href={href(key)} aria-current={key===destination?"page":undefined}
            onClick={event=>{event.preventDefault();go(key);}}><Icon size={17} aria-hidden="true"/>{label}</a>;
        })}
      </section>)}</div>
    </Dialog>}
    {modal === "command" && <Dialog title="Find in Barya" close={() => setModal(undefined)} className="palette">
      <CommandPalette filter={commandFilter} setFilter={setCommandFilter} hasWallet={!!wallet} accounts={accounts.length > 0}
        go={go} add={(kind) => setModal(kind)} search={(text) => { setFilter(text); setEntryFilter(""); go("wallet"); }} />
    </Dialog>}
    {reconciliation && <Dialog title={reconciliation.name} close={() => setModal(undefined)}>
      <Reconciliation account={reconciliation} owner={user.id} version={wallet?.version} />
    </Dialog>}
    {detail && <Dialog title={detail.description} close={() => setModal(undefined)}>
      <EntryInspector key={detail.id} entry={detail} accounts={accounts} entries={entries} day={day} submit={submit} failed={setMessage} />
    </Dialog>}
  </div></MotionConfig>;
}

/** ⌘K: jump to any view, start an action, or search the ledger. ↑/↓ move between results. */
function CommandPalette({ filter, setFilter, hasWallet, accounts, go, add, search }: {
  filter: string; setFilter: (value: string) => void; hasWallet: boolean; accounts: boolean; go: (destination: Destination) => void;
  add: (kind: "expense" | "account") => void; search: (text: string) => void;
}) {
  const query = filter.trim().toLowerCase();
  const places = destinations.map((item) => {
    const workspace = navigation.find(({ key }) => key === pageOf(item.key))!;
    const root = navigation.some(({ key }) => key === item.key);
    return { ...item, label: root ? workspace.label : item.label, context: workspace.label, shortcut: root ? String(navigation.indexOf(workspace) + 1) : undefined };
  }).filter(({ label, context }) => `${label} ${context}`.toLowerCase().includes(query));
  const actions = hasWallet ? [
    ...(accounts ? [{ key: "expense" as const, label: "Add transaction" }] : []), { key: "account" as const, label: "Add account" },
  ].filter(({ label }) => label.toLowerCase().includes(query)) : [];
  const keys = (event: KeyboardEvent<HTMLDivElement>) => {
    if (event.key !== "ArrowDown" && event.key !== "ArrowUp") return;
    const items = [...event.currentTarget.querySelectorAll<HTMLElement>("input, .command-item")];
    const at = items.indexOf(document.activeElement as HTMLElement);
    items[Math.min(items.length - 1, Math.max(0, at + (event.key === "ArrowDown" ? 1 : -1)))]?.focus();
    event.preventDefault();
  };
  return <div className="command" onKeyDown={keys}>
    <label className="search-field command-search"><Search size={16} strokeWidth={1.5} aria-hidden="true" />
      <input autoFocus type="search" placeholder="Search transactions or go to a view" aria-label="Command search" value={filter} onChange={(event) => setFilter(event.target.value)}
        onKeyDown={(event) => { if (event.key === "Enter" && hasWallet && filter.trim()) search(filter.trim()); }} /></label>
    {places.length > 0 && <div className="command-group"><p className="inst">Go to</p>
      {places.map(({ key, label, context, icon: Icon, shortcut }) => <button key={key} type="button" className="command-item" onClick={() => go(key)}>
        <Icon size={16} strokeWidth={1.5} aria-hidden="true" /><span>{label}</span>{context !== label && <span className="inst">{context}</span>}
        {shortcut ? <kbd aria-hidden="true">{shortcut}</kbd> : <ArrowRight size={14} strokeWidth={1.5} aria-hidden="true" />}</button>)}</div>}
    {actions.length > 0 && <div className="command-group"><p className="inst">Actions</p>
      {actions.map(({ key, label }) => <button key={key} type="button" className="command-item" onClick={() => add(key)}><Plus size={16} strokeWidth={1.5} aria-hidden="true" /><span>{label}</span></button>)}</div>}
    {hasWallet && query && <div className="command-group"><p className="inst">Ledger</p>
      <button type="button" className="command-item" onClick={() => search(filter.trim())}><Search size={16} strokeWidth={1.5} aria-hidden="true" /><span>Search ledger for “{filter.trim()}”</span><kbd aria-hidden="true">↵</kbd></button></div>}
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
