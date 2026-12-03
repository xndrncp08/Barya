import Dexie, { type EntityTable } from "dexie";
import { ApiError, api, type Draft, type Mutation, type User, type Wallet } from "./model";

type Pending = {
  mutation: Mutation;
  issue?: { code: string; message: string };
};

type Record = { id: string; wallet?: Wallet; queue: Pending[] };
type SessionState = { slot: "active"; user?: User };
const db = new Dexie("barya-wallet") as Dexie & {
  workspaces: EntityTable<Record, "id">;
  sessions: EntityTable<SessionState, "slot">;
};
db.version(1).stores({ workspaces: "&id", sessions: "&slot" });

export async function getSession() { return db.sessions.get("active"); }
export async function setSession(user?: User) { await db.sessions.put({ slot: "active", user }); }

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

export async function enqueue(id: string, draft: Draft) {
  await updateRecord(id, (record) => {
    if (!record.wallet) throw new Error("Connect once to initialize this wallet.");
    const last = record.queue.at(-1)?.mutation.expectedVersion;
    const expectedVersion = last === undefined ? record.wallet.version : last + 1;
    return { ...record, queue: [...record.queue, { mutation: { ...draft, id: crypto.randomUUID(), expectedVersion } }] };
  });
}

export async function replay(id: string, signal: AbortSignal) {
  const flush = async () => {
    while (!signal.aborted && (await getSession())?.user?.id === id) {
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
