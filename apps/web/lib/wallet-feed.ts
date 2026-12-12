import { z } from "zod";
import { ApiError, currencies, emptyPlans, type Entry, type Wallet, type WalletFeedPage } from "./model";

const revision = z.number().int().nonnegative();
const identifier = z.guid();
const currency = z.enum(currencies);
const amount = z.string().regex(/^-?\d+\.\d{2}$/);
const goal = z.object({
      id: identifier, name: z.string().min(1).max(80), target: amount, deadline: z.iso.date(), startDate: z.iso.date(),
      priority: z.number().int().min(1).max(5), strategy: z.enum(["weekly", "payday"]),
      amount: amount.optional(), percent: z.number().int().min(1).max(100).optional(), envelope: z.string().max(60).optional(),
}).refine((item) => item.strategy === "weekly" ? item.amount !== undefined && item.percent === undefined : item.amount === undefined && item.percent !== undefined);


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
  planChanges: z.number().int().nonnegative(),
  plans: z.object({
    employments: z.array(z.object({
      id: identifier, name: z.string(), accountId: identifier, payType: z.enum(["hourly", "salary"]),
      rates: z.array(z.object({ from: z.iso.date(), amount })).min(1).max(50), weeklyHours: amount.optional(),
      frequency: z.enum(["weekly", "biweekly", "semimonthly", "monthly"]), periodEnd: z.iso.date(),
      payDelayDays: z.number().int().min(0).max(31), payDateRule: z.enum(["exact", "previous_business_day", "next_business_day"]),
      vacation: z.object({ treatment: z.enum(["none", "per_cheque", "accrued"]), percent: amount }),
      holiday: z.object({ eligible: z.boolean(), normalDays: z.array(z.number().int().min(0).max(6)).max(7) }),
      federalClaim: amount.optional(), provincialClaim: amount.optional(),
      deductions: z.array(z.object({ name: z.string(), kind: z.enum(["fixed", "percent"]), amount, timing: z.enum(["pretax", "posttax"]) })).max(10),
      ytd: z.object({ asOf: z.iso.date(), pensionable: amount, cpp: amount, cpp2: amount, ei: amount }).optional(),
      province: z.literal("AB"), timezone: z.string(), startDate: z.iso.date().optional(), endDate: z.iso.date().optional(),
    })),
    shifts: z.array(z.object({
      id: identifier, employmentId: identifier, date: z.iso.date(), start: z.string().regex(/^\d{2}:\d{2}$/),
      end: z.string().regex(/^\d{2}:\d{2}$/), breakMinutes: z.number().int().min(0).max(720),
      source: z.enum(["manual", "calendar", "ics"]), sourceUid: z.string().optional(),
    })),
    obligations: z.array(z.object({
      id: identifier, name: z.string(), accountId: identifier, amount, cadence: z.enum(["weekly", "biweekly", "monthly"]),
      firstDue: z.iso.date(), endsOn: z.iso.date().optional(),
    })),
    earnings: z.array(z.object({
      id: identifier, employmentId: identifier, payDate: z.iso.date(), kind: z.enum(["bonus", "commission", "retroactive", "other"]),
      amount, description: z.string(),
    })),
    links: z.array(z.object({
      id: identifier, employmentId: identifier, periodEnd: z.iso.date(), decision: z.enum(["matched", "rejected"]),
      entryIds: z.array(identifier).min(1).max(5),
    })),
    statements: z.array(z.object({
      id: identifier, employmentId: identifier, documentHash: z.string().optional(), source: z.enum(["pdf", "image", "manual"]),
      periodStart: z.iso.date().optional(), periodEnd: z.iso.date(), payDate: z.iso.date(), hours: amount.optional(),
      employer: z.string().optional(), overtimeHours: amount.optional(), vacationPay: amount.optional(), holidayPay: amount.optional(),
      gross: amount, net: amount, cpp: amount.optional(), cpp2: amount.optional(), ei: amount.optional(),
      federalTax: amount.optional(), provincialTax: amount.optional(), incomeTax: amount.optional(), otherDeductions: amount.optional(),
      ytd: z.object({ asOf: z.iso.date(), pensionable: amount, cpp: amount, cpp2: amount, ei: amount }).optional(),
    })),
    // Scenario changes are validated by the server; the client keeps them as received.
    goals: z.array(goal).max(25).optional(),
    scenarios: z.array(z.object({
      id: identifier, name: z.string(), parentId: identifier.optional(), baseVersion: revision, goal: goal.optional(),
      refresh: z.enum(["live", "pinned"]), archived: z.boolean(), changes: z.array(z.looseObject({ kind: z.string() })).max(40),
    })),
  }).optional(),
});

function malformed() {
  return new ApiError("invalid_wallet_feed", "The wallet update could not be verified.", 502);
}

export function parseWalletFeed(input: unknown, after: number): WalletFeedPage {
  const result = feed.safeParse(input);
  if (!result.success) throw malformed();
  const page = result.data;
  const revisions = page.version - after;
  const hasRecords = page.accounts.length > 0 || page.entries.length > 0 || page.planChanges > 0;
  if (page.fromVersion !== after || revisions < 0 || revisions > 100 ||
      (page.planChanges > 0) !== !!page.plans || page.planChanges > revisions ||
      (revisions === 0 && (hasRecords || page.hasMore)) || (revisions > 0 && !hasRecords) ||
      page.entries.length > revisions || page.entries.some((entry, index) => index > 0 && entry.date > page.entries[index - 1].date)) {
    throw malformed();
  }
  // Scenario changes are validated by the server and kept as received.
  return page as WalletFeedPage;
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
  if (additions.size !== page.entries.length || mutations.size + page.planChanges !== page.version - wallet.version) throw malformed();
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
  return { version: page.version, accounts, entries, plans: page.plans ?? wallet.plans ?? emptyPlans };
}
