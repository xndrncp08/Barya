import type { Currency, Entry, Wallet } from "./model";

export function cents(amount: string): bigint {
  if (!/^-?\d+(\.\d{1,2})?$/.test(amount)) throw new RangeError("Expected an exact decimal amount");
  const [whole, fraction = ""] = amount.replace(/^-/, "").split(".");
  const value = BigInt(whole) * 100n + BigInt(fraction.padEnd(2, "0"));
  return amount.startsWith("-") ? -value : value;
}

export function money(amount: bigint, currency: Currency) {
  const absolute = amount < 0n ? -amount : amount;
  const whole = absolute / 100n;
  const fraction = String(absolute % 100n).padStart(2, "0");
  const formatter = new Intl.NumberFormat("en-CA", { style: "currency", currency, minimumFractionDigits: 2 });
  const signed = amount < 0n ? (whole === 0n ? -0 : -whole) : whole;
  return formatter.formatToParts(signed).map((part) => part.type === "fraction" ? fraction : part.value).join("");
}

export function dayKey(date = new Date()) {
  return [date.getFullYear(), String(date.getMonth() + 1).padStart(2, "0"), String(date.getDate()).padStart(2, "0")].join("-");
}

export function dateLabel(date: string, short = false) {
  return new Intl.DateTimeFormat("en-CA", {
    timeZone: "UTC", month: "short", day: "numeric", ...(short ? {} : { year: "numeric" }),
  }).format(new Date(`${date}T12:00:00Z`));
}

function effects(
  entry: Entry,
  originals: Map<string, Entry>,
  allowed: Set<string>,
  multiplier = 1n,
): bigint {
  if (entry.kind === "reversal") {
    const original = entry.reversalOf && originals.get(entry.reversalOf);
    return original && original.kind !== "reversal" ? effects(original, originals, allowed, -1n) : 0n;
  }
  const value = cents(entry.amount) * multiplier;
  const first = allowed.has(entry.accountId);
  if (entry.kind === "transfer") {
    return (first ? -value : 0n) + (entry.counterpartyId && allowed.has(entry.counterpartyId) ? value : 0n);
  }
  return first ? (entry.kind === "expense" ? -value : value) : 0n;
}

export function history(wallet: Wallet, currency: Currency, days: number, end = dayKey()) {
  const allowed = new Set(wallet.accounts.filter((account) => account.currency === currency && account.kind !== "credit").map(({ id }) => id));
  const originals = new Map(wallet.entries.map((entry) => [entry.id, entry]));
  const daily = new Map<string, bigint>();
  const dates = Array.from({ length: days }, (_, index) => {
    const date = new Date(`${end}T12:00:00Z`);
    date.setUTCDate(date.getUTCDate() - (days - index - 1));
    return date.toISOString().slice(0, 10);
  });
  let balance = 0n;
  for (const entry of wallet.entries) {
    if (entry.currency !== currency || entry.date > end) continue;
    const delta = effects(entry, originals, allowed);
    if (entry.date < dates[0]) balance += delta;
    else daily.set(entry.date, (daily.get(entry.date) ?? 0n) + delta);
  }
  return dates.map((date) => {
    const change = daily.get(date) ?? 0n;
    balance += change;
    return { date, balance, change };
  });
}

export function monthActivity(wallet: Wallet, currency: Currency, today = dayKey()) {
  let inflow = 0n;
  let outflow = 0n;
  const originals = new Map(wallet.entries.map((entry) => [entry.id, entry]));
  for (const entry of wallet.entries) {
    if (entry.currency !== currency || entry.date.slice(0, 7) !== today.slice(0, 7) || entry.date > today) continue;
    const original = entry.reversalOf ? originals.get(entry.reversalOf) : entry;
    const amount = cents(entry.amount) * (entry.kind === "reversal" ? -1n : 1n);
    if (original?.kind === "income") inflow += amount;
    if (original?.kind === "expense") outflow += amount;
  }
  return { inflow, outflow };
}

/** "Fri Nov 20", with the year when it differs from the reference date's year. */
export function dayLabel(date: string, reference = dayKey()) {
  return new Intl.DateTimeFormat("en-CA", {
    timeZone: "UTC", weekday: "short", month: "short", day: "numeric", ...(date.slice(0, 4) === reference.slice(0, 4) ? {} : { year: "numeric" }),
  }).format(new Date(`${date}T12:00:00Z`)).replace(/,(?= \d{4})/, "").replace(/^(\w+),/, "$1");
}

/** Rewrites ISO dates inside server prose ("due 2026-11-20") as readable dates ("due Fri Nov 20"). */
export function proseDates(text: string, reference = dayKey()) {
  return text.replace(/\b(\d{4}-\d{2}-\d{2})\b/g, (date) => Number.isNaN(Date.parse(`${date}T12:00:00Z`)) ? date : dayLabel(date, reference));
}
