import { createHash } from "node:crypto";

const { BARYA_API_URL = "http://127.0.0.1:8080", BARYA_DEMO_TOKEN } = process.env;
if (!BARYA_DEMO_TOKEN) throw new Error("A local demo token is required.");
const base = new URL(BARYA_API_URL);
if (!["localhost", "127.0.0.1", "[::1]"].includes(base.hostname)) throw new Error("Samples are restricted to loopback.");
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
console.log(`Seeded synthetic wallet at version ${wallet.version}.`);
