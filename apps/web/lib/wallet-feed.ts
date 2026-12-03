import { z } from "zod";
import { ApiError, currencies, type Entry, type Wallet, type WalletFeedPage } from "./model";

const revision = z.number().int().nonnegative();
const identifier = z.guid();
const currency = z.enum(currencies);
const amount = z.string().regex(/^-?\d+\.\d{2}$/);
const feed = z.object({
  fromVersion: revision,
  version: revision,
  hasMore: z.boolean(),
  accounts: z.array(z.object({
    id: identifier,
    name: z.string(),
    kind: z.enum(["cash", "chequing", "savings", "credit"]),
    currency,
    balance: amount,
  })).max(200),
  entries: z.array(z.object({
    id: identifier,
    kind: z.enum(["expense", "income", "transfer", "opening", "reversal"]),
    description: z.string(),
    date: z.iso.date(),
    currency,
    amount,
    accountId: identifier,
    counterpartyId: identifier.optional(),
    reversalOf: identifier.optional(),
  })).max(100),
});

function malformed() {
  return new ApiError("invalid_wallet_feed", "The wallet update could not be verified.", 502);
}

export function parseWalletFeed(input: unknown, after: number): WalletFeedPage {
  const result = feed.safeParse(input);
  if (!result.success) throw malformed();
  const page = result.data;
  const revisions = page.version - after;
  const hasRecords = page.accounts.length > 0 || page.entries.length > 0;
  if (page.fromVersion !== after || revisions < 0 || revisions > 100 ||
      (revisions === 0 && (hasRecords || page.hasMore)) || (revisions > 0 && !hasRecords) ||
      page.entries.length > revisions || page.entries.some((entry, index) => index > 0 && entry.date > page.entries[index - 1].date)) {
    throw malformed();
  }
  return page;
}

export function mergeWalletFeed(wallet: Wallet, page: WalletFeedPage): Wallet {
  if (wallet.version !== page.fromVersion) throw malformed();
  if (page.version === wallet.version) return wallet;

  const accountUpdates = new Map(page.accounts.map((account) => [account.id, account]));
  const affectedAccounts = new Set(accountUpdates.keys());
  if (affectedAccounts.size !== page.accounts.length) throw malformed();
  const accounts = wallet.accounts.map((account) => {
    const next = accountUpdates.get(account.id);
    if (!next) return account;
    if (next.kind !== account.kind || next.currency !== account.currency) throw malformed();
    accountUpdates.delete(account.id);
    return next;
  });
  accounts.push(...accountUpdates.values());

  const knownEntries = new Set(wallet.entries.map(({ id }) => id));
  const additions = new Set(page.entries.map(({ id }) => id));
  const mutations = new Set([...accountUpdates.keys(), ...additions]);
  if (additions.size !== page.entries.length || mutations.size !== page.version - wallet.version) throw malformed();
  for (const entry of page.entries) {
    if (knownEntries.has(entry.id) || !affectedAccounts.has(entry.accountId) ||
        (entry.counterpartyId && !affectedAccounts.has(entry.counterpartyId)) ||
        (entry.reversalOf && !knownEntries.has(entry.reversalOf) && !additions.has(entry.reversalOf))) {
      throw malformed();
    }
  }

  // Keep the server's posting order for entries with the same effective date.
  const entries: Entry[] = [];
  let existing = 0;
  for (const entry of page.entries) {
    while (existing < wallet.entries.length && wallet.entries[existing].date > entry.date) {
      entries.push(wallet.entries[existing++]);
    }
    entries.push(entry);
  }
  while (existing < wallet.entries.length) entries.push(wallet.entries[existing++]);
  return { version: page.version, accounts, entries };
}
