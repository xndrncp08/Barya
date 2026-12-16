import { addDays } from "@/lib/intelligence";
import type { ChartMarker } from "./ui/chart";

// Synthetic sample for the landing page: 30 posted days and 60 projected, fortnightly pay and planned bills.
export const today = 30;
export const payday = 34;
const length = 91;
export const dates = Array.from({ length }, (_, i) => addDays("2026-11-01", i));
export const events: { index: number; label: string; amount: bigint; mark: ChartMarker["mark"] }[] = [];
for (const at of [6, 20, 34, 48, 62, 76, 90]) events.push({ index: at, label: "Paycheque", amount: 114_680n, mark: "pay" });
for (const at of [15, 45, 75]) events.push({ index: at, label: "Rent", amount: -124_000n, mark: "bill" });
for (const at of [22, 52, 82]) events.push({ index: at, label: "Phone plan", amount: -4_700n, mark: "bill" });
events.sort((a, b) => a.index - b.index);

export const balances: bigint[] = [];
let running = 96_420n;
for (let i = 0; i < length; i++) {
  if (i > 0 && i <= today && i % 2 === 0) running -= BigInt((i * 37) % 25 + 12) * 100n;
  for (const event of events) if (event.index === i) running += event.amount;
  balances.push(running);
}

const lowest = (from: number, to: number) => balances.slice(from, to).reduce((a, b) => a < b ? a : b);
/** Available before payday: the lowest projected cash from today until the paycheque arrives. */
export const beforePayday = lowest(today, payday);
/** The lowest projected cash over the next 60 days. */
export const lowestAhead = lowest(today, today + 61);
export const nextBill = events.find((event) => event.mark === "bill" && event.index > today)!;
export const nextPay = events.find((event) => event.mark === "pay" && event.index > today)!;
