import { createHash } from "node:crypto";

const { BARYA_API_URL = "http://127.0.0.1:8080", BARYA_DEMO_TOKEN } = process.env;
if (!BARYA_DEMO_TOKEN) throw new Error("A local demo token is required.");
const base = new URL(BARYA_API_URL);
// Synthetic samples only go to a loopback or private-network development API, never a hosted one.
const privateHost = /^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(base.hostname);
if (!["localhost", "127.0.0.1", "[::1]"].includes(base.hostname) && !privateHost) throw new Error("Samples are restricted to local development APIs.");
const authorization = { Authorization: `Bearer ${BARYA_DEMO_TOKEN}` };

async function request(path, body) {
  const response = await fetch(new URL(path, base), {
    method: body ? "POST" : "GET",
    headers: body ? { ...authorization, "Content-Type": "application/json" } : authorization,
    body: body && JSON.stringify(body),
    signal: AbortSignal.timeout(5000),
  });
  if (!response.ok) throw new Error(`Sample wallet request failed (${response.status}): ${await response.text()}`);
  return response.json();
}

function date(daysAgo) {
  const date = new Date();
  date.setHours(12, 0, 0, 0);
  date.setDate(date.getDate() - daysAgo);
  return [date.getFullYear(), String(date.getMonth() + 1).padStart(2, "0"), String(date.getDate()).padStart(2, "0")].join("-");
}
function fixtureId(name) {
  const hex = createHash("sha256").update(`barya synthetic wallet v1:${name}`).digest("hex");
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-4${hex.slice(13, 16)}-8${hex.slice(17, 20)}-${hex.slice(20, 32)}`;
}

let wallet = await request("/v1/wallet");
if (wallet.version > 0) {
  console.log("Sample wallet already contains activity.");
  process.exit(0);
}
async function post(key, draft) {
  wallet = await request("/v1/wallet/mutations", { id: fixtureId(key), expectedVersion: wallet.version, ...draft });
}
for (const [name, accountKind, amount] of [
  ["Everyday Chequing", "chequing", "1160.00"],
  ["Rainy Day Savings", "savings", "1485.75"],
  ["Travel Card", "credit", "-284.60"],
]) {
  await post(name, { name, accountKind, amount, kind: "account", date: date(70), currency: "CAD" });
}
const accountId = wallet.accounts.find(({ name }) => name === "Everyday Chequing").id;
const savings = wallet.accounts.find(({ name }) => name === "Rainy Day Savings").id;
const card = wallet.accounts.find(({ name }) => name === "Travel Card").id;
for (const [description, kind, amount, offset, account = accountId, destination] of [
  ["October rent", "expense", "820.00", 29],
  ["Co-op groceries", "expense", "86.70", 24],
  ["Payroll deposit", "income", "1380.45", 19],
  ["Phone plan", "expense", "47.00", 16],
  ["Transit reload", "expense", "70.00", 13],
  ["Market groceries", "expense", "62.24", 12, card],
  ["Household supplies", "expense", "39.50", 10],
  ["Savings allocation", "transfer", "215.00", 8, accountId, savings],
  ["Payroll deposit", "income", "1406.25", 5],
  ["Neighbourhood market", "expense", "79.60", 4],
  ["Internet", "expense", "55.00", 3],
  ["Driftwood Coffee", "expense", "5.75", 1, card],
  ["Phone reimbursement", "income", "41.00", 0],
]) {
  await post(`${description}:${offset}`, { description, kind, amount, date: date(offset), accountId: account, ...(destination ? { counterpartyId: destination } : {}) });
}
// A biweekly Alberta job paid six days after each period, with shifts around today so paycheques and
// the forecast have recorded work to estimate from.
const job = fixtureId("Riverside Grocery");
const anchor = new Date();
anchor.setHours(12, 0, 0, 0);
const periodEnd = new Date(anchor);
periodEnd.setDate(periodEnd.getDate() - ((periodEnd.getDay() + 1) % 7) - 7); // a recent Saturday
const local = (value) => [value.getFullYear(), String(value.getMonth() + 1).padStart(2, "0"), String(value.getDate()).padStart(2, "0")].join("-");
await post("employment", { kind: "employment", employment: {
  id: job, name: "Riverside Grocery", accountId, payType: "hourly", rates: [{ from: "2026-01-01", amount: "21.50" }],
  frequency: "biweekly", periodEnd: local(periodEnd), payDelayDays: 6, payDateRule: "previous_business_day",
  vacation: { treatment: "per_cheque", percent: "4" }, holiday: { eligible: true, normalDays: [1, 3, 5, 6] }, deductions: [],
  province: "AB", timezone: "America/Edmonton",
} });
const shifts = [];
for (const [offset, start, end] of [[-18, "09:00", "17:30"], [-16, "12:00", "20:30"], [-14, "09:00", "17:30"], [-9, "09:00", "17:30"], [-7, "12:00", "20:30"], [-4, "09:00", "17:30"], [-2, "16:00", "00:30"],
  [1, "09:00", "17:30"], [3, "12:00", "20:30"], [5, "09:00", "18:30"], [8, "09:00", "17:30"], [10, "12:00", "20:30"], [12, "09:00", "17:30"]]) {
  shifts.push({ id: fixtureId(`shift:${offset}`), employmentId: job, date: date(-offset), start, end, breakMinutes: 30, source: "manual" });
}
await post("shifts", { kind: "shift", shifts });
for (const [name, amount, due] of [["Rent", "820.00", 27], ["Phone plan", "47.00", 14], ["Internet", "55.00", 27]]) {
  await post(`bill:${name}`, { kind: "obligation", obligation: {
    id: fixtureId(`bill:${name}`), name, accountId, amount, cadence: "monthly", firstDue: date(-due),
  } });
}

// A weekend second job: claim code 0 because the basic amounts are claimed at the main job, accrued
// vacation, and a bonus paid with an upcoming cheque.
const second = fixtureId("Harbour Bookshop");
const sunday = new Date(anchor);
sunday.setDate(sunday.getDate() - sunday.getDay() - 7);
await post("employment:second", { kind: "employment", employment: {
  id: second, name: "Harbour Bookshop", accountId, payType: "hourly", rates: [{ from: "2026-01-01", amount: "18.25" }],
  frequency: "weekly", periodEnd: local(sunday), payDelayDays: 5, payDateRule: "exact",
  vacation: { treatment: "accrued", percent: "4" }, holiday: { eligible: false, normalDays: [] },
  federalClaim: "0.00", provincialClaim: "0.00", deductions: [], province: "AB", timezone: "America/Edmonton",
} });
const weekends = [];
for (const offset of [-8, -1, 6, 13, 20]) { // Saturdays around today
  const day = new Date(sunday);
  day.setDate(day.getDate() + offset);
  weekends.push({ id: fixtureId(`shift:second:${offset}`), employmentId: second, date: local(day), start: "10:00", end: "16:00", breakMinutes: 30, source: "manual" });
}
await post("shifts:second", { kind: "shift", shifts: weekends });
await post("earning:bonus", { kind: "earning", earning: {
  id: fixtureId("earning:bonus"), employmentId: second, payDate: date(-10), kind: "bonus", amount: "150.00", description: "Holiday season bonus",
} });

// A deposit near the most recent past Riverside paycheque, priced from the server's own estimate, so
// paycheque review has a strong candidate to confirm.
const today = date(0);
const review = await request("/v1/paycheques/review", { anchorDate: today });
const paid = review.paycheques.find((item) => item.employmentId === job && item.payDate <= today && item.expectedNet !== "0.00");
if (paid) {
  const [whole, fraction] = paid.expectedNet.split(".");
  const minor = BigInt(whole) * 100n + BigInt(fraction) - 42n;
  const deposited = new Date(`${paid.payDate}T12:00:00`);
  deposited.setDate(deposited.getDate() + 1);
  await post("deposit:riverside", { kind: "income", description: "Riverside Grocery payroll", accountId,
    amount: `${minor / 100n}.${String(minor % 100n).padStart(2, "0")}`, date: local(deposited) < today ? local(deposited) : today });
}
console.log(`Seeded synthetic wallet at version ${wallet.version}.`);
