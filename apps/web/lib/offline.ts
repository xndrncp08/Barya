import Dexie, { type EntityTable } from "dexie";
import { ApiError, api, type Draft, type FlightPlan, type PulseReport, type ReplayPage, type Recording, type Mutation, type MultiverseResult, type User, type Wallet, type WalletFeedPage } from "./model";
import { mergeWalletFeed, parseWalletFeed } from "./wallet-feed";

export type Pending = {
  mutation: Mutation;
  issue?: { code: string; message: string };
};

type Record = { id: string; wallet?: Wallet; goalForecast?: MultiverseResult; flightPlan?: FlightPlan; recording?: Recording; pulse?: PulseReport; playback?: ReplayPage; queue: Pending[] };
type SessionState = { slot: "active"; user?: User; challenge?: true };
const db = new Dexie("barya-wallet") as Dexie & {
  workspaces: EntityTable<Record, "id">;
  sessions: EntityTable<SessionState, "slot">;
};
db.version(1).stores({ workspaces: "&id", sessions: "&slot" });

export async function getSession() { return db.sessions.get("active"); }
export async function setSession(user?: User) {
  // A challenge replaces the sign-out marker so reload can recheck /me. It never authorizes offline access.
  await db.sessions.put(user?.mfa === "required" ? { slot: "active", challenge: true } : { slot: "active", user });
}

/** Removes a workspace's cached wallet, reports and pending changes from this browser. */
export async function forgetWorkspace(id: string) {
  await db.workspaces.delete(id);
}

export async function getRecord(id: string): Promise<Record> {
  return await db.workspaces.get(id) ?? { id, queue: [] };
}

export async function updateRecord(id: string, update: (record: Record) => Record) {
  return db.transaction("rw", db.workspaces, async () => {
    const record = update(await getRecord(id));
    await db.workspaces.put(record);
    return record;
  });
}

export async function saveWallet(id: string, wallet: Wallet) {
  return updateRecord(id, (record) => ({
    ...record,
    wallet: record.wallet && record.wallet.version > wallet.version ? record.wallet : wallet,
  }));
}

async function persistFeedPage(id: string, page: WalletFeedPage) {
  return updateRecord(id, (record) => {
    if (!record.wallet || record.wallet.version !== page.fromVersion) return record;
    const wallet = mergeWalletFeed(record.wallet, page);
    return { ...record, wallet };
  });
}

export async function synchronizeWallet(id: string, signal: AbortSignal) {
  let { wallet } = await getRecord(id);
  const options = { owner: id, signal };
  if (!wallet || wallet.plans.goals === undefined) {
    const latest = await api<Wallet>("wallet", options);
    return (await saveWallet(id, latest)).wallet?.version ?? latest.version;
  }

  while (true) {
    signal.throwIfAborted();
    const page = parseWalletFeed(await api<unknown>(`wallet/feed?after=${wallet.version}`, options), wallet.version);
    if (page.version === wallet.version) return wallet.version;
    const persisted = await persistFeedPage(id, page);
    if (!persisted.wallet) return page.fromVersion;
    wallet = persisted.wallet;
    if (!page.hasMore || wallet.version > page.version) return wallet.version;
  }
}

export async function enqueue(id: string, draft: Draft, basedOn?: number) {
  await updateRecord(id, (record) => {
    if (!record.wallet) throw new Error("Connect once to initialize this wallet.");
    if (basedOn !== undefined && (record.wallet.version !== basedOn || record.queue.length)) {
      throw new Error("Your plan changed. Review the updated milestone before confirming.");
    }
    const last = record.queue.at(-1)?.mutation.expectedVersion;
    const expectedVersion = last === undefined ? record.wallet.version : last + 1;
    return { ...record, queue: [...record.queue, { mutation: { ...draft, id: crypto.randomUUID(), expectedVersion } }] };
  });
}

export async function replay(id: string, signal: AbortSignal) {
  const flush = async () => {
    const active = () => getSession().then((session) => !signal.aborted && session?.user?.id === id);
    if (!await active()) return;
    const queued = (await getRecord(id)).queue[0];
    if (!queued || queued.issue) return;
    // Detect a server rollback before a queued revision can be delivered.
    await synchronizeWallet(id, signal);
    while (await active()) {
      const head = (await getRecord(id)).queue[0];
      if (!head || head.issue) break;
      const mutation = head.mutation;
      try {
        const wallet = await api<Wallet>("wallet/mutations", { owner: id, body: mutation, signal });
        await updateRecord(id, (record) => ({
          ...record,
          wallet: record.wallet && record.wallet.version > wallet.version ? record.wallet : wallet,
          queue: record.queue.filter((item) => item.mutation.id !== mutation.id),
        }));
      } catch (error) {
        if (error instanceof ApiError && error.status >= 400 && error.status < 500 &&
            error.status !== 401 && error.status !== 429) {
          await updateRecord(id, (record) => ({
            ...record,
            queue: record.queue.map((item) => item.mutation.id === mutation.id
              ? { ...item, issue: { code: error.code, message: error.message } } : item),
          }));
          break;
        }
        throw error;
      }
    }
  };
  if (navigator.locks) await navigator.locks.request(`barya-wallet-${id}`, { signal }, flush);
  else await flush();
}

export async function resolveQueue(id: string, pendingId: string, decision: "retry" | "discard", wallet: Wallet) {
  let reviewed = false;
  await updateRecord(id, (record) => {
    const head = record.queue[0];
    if (!head?.issue || head.mutation.id !== pendingId) return record;
    reviewed = true;
    const latest = record.wallet && record.wallet.version > wallet.version ? record.wallet : wallet;
    const next = record.queue.slice(1);
    if (decision === "discard") {
      const following = next[0];
      if (following && !following.issue) {
        next[0] = { ...following, issue: { code: "version_conflict", message: "An earlier pending change was discarded. Review this change against the current ledger." } };
      }
      return { ...record, wallet: latest, queue: next };
    }
    return {
      ...record,
      wallet: latest,
      queue: [{ mutation: { ...head.mutation, id: crypto.randomUUID(), expectedVersion: latest.version } }, ...next],
    };
  });
  return reviewed;
}
