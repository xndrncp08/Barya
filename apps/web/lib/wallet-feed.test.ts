import { test } from "node:test";
import assert from "node:assert/strict";
import type { Account, Entry, Wallet } from "./model";
import { mergeWalletFeed, parseWalletFeed } from "./wallet-feed";

const bank: Account = { id: "024d3af1-5379-49aa-9d89-ec8dc2869f08", name: "Bank", kind: "chequing", currency: "CAD", balance: "100.00" };
const savings: Account = { id: "f6626e87-4311-4a0b-90c9-e7d826ee47f8", name: "Savings", kind: "savings", currency: "CAD", balance: "0.00" };
const opening: Entry = {
  id: bank.id, kind: "opening", description: "Opening balance", date: "2026-12-01", currency: "CAD",
  amount: "100.00", accountId: bank.id,
};
const transfer: Entry = {
  id: "77b41ecb-21b7-4978-80d4-6dfad79e001e", kind: "transfer", description: "Save after payday", date: opening.date,
  currency: "CAD", amount: "20.30", accountId: bank.id, counterpartyId: savings.id,
};
const reversal: Entry = {
  ...transfer, id: "aa32d329-56c4-429a-88b7-3053f066d8ed", kind: "reversal", description: "Correct transfer", reversalOf: transfer.id,
};

test("merges paged account balances and append-only entries without losing posting order", () => {
  const initial: Wallet = { version: 1, accounts: [bank], entries: [opening] };
  const first = mergeWalletFeed(initial, parseWalletFeed({
    fromVersion: 1, version: 3, hasMore: true,
    accounts: [{ ...bank, balance: "79.70" }, { ...savings, balance: "20.30" }], entries: [transfer],
  }, 1));
  assert.deepEqual(first.accounts.map(({ balance }) => balance), ["79.70", "20.30"]);
  assert.deepEqual(first.entries.map(({ id }) => id), [transfer.id, opening.id]);

  const last = mergeWalletFeed(first, parseWalletFeed({
    fromVersion: 3, version: 4, hasMore: false, accounts: [bank, savings], entries: [reversal],
  }, 3));
  assert.deepEqual(last, { version: 4, accounts: [bank, savings], entries: [reversal, transfer, opening] });
  assert.deepEqual(initial, { version: 1, accounts: [bank], entries: [opening] });
});

test("rejects malformed revisions, overlapping entries and invalid money without changing the snapshot", () => {
  const current: Wallet = { version: 1, accounts: [bank], entries: [opening] };
  const empty = { fromVersion: 1, version: 1, hasMore: false, accounts: [], entries: [] };
  assert.equal(mergeWalletFeed(current, parseWalletFeed(empty, 1)), current);
  assert.throws(() => parseWalletFeed({ ...empty, fromVersion: 0 }, 1), /verified/);
  assert.throws(() => parseWalletFeed({ ...empty, hasMore: true }, 1), /verified/);
  assert.throws(() => parseWalletFeed({ ...empty, version: 2 }, 1), /verified/);
  assert.throws(() => parseWalletFeed({ ...empty, version: 2, accounts: [{ ...bank, balance: "9.999" }] }, 1), /verified/);
  assert.throws(() => mergeWalletFeed(current, parseWalletFeed({
    ...empty, version: 2, accounts: [bank], entries: [opening],
  }, 1)), /verified/);
  assert.throws(() => mergeWalletFeed(current, parseWalletFeed({
    ...empty, version: 2, accounts: [bank], entries: [transfer],
  }, 1)), /verified/);
  assert.throws(() => mergeWalletFeed(current, parseWalletFeed({
    ...empty, version: 4, accounts: [bank, savings], entries: [transfer],
  }, 1)), /verified/);
  assert.equal(current.entries.length, 1);
});
