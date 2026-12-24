# Barya

Engineering conventions for everyone working in this repository. `docs/BUILD_STATE.md` records what is built and verified; `docs/ARCHITECTURE.md` explains how; `docs/FEATURE_PARITY.md` tracks web and iOS parity.

## Working rules

- Read `docs/BUILD_STATE.md` before expanding the product. Verify one end-to-end workflow before adding another, and record verification results there.
- Keep browser, iOS, and Go API behavior aligned. Update `packages/api-contracts/barya.openapi.yaml` and run `npm run generate:api` after a contract edit. Deploy additive API changes before clients that depend on them.
- Use synthetic data and isolated worktrees for concurrent or destructive tests. Keep credentials, statements, receipts and calendar exports out of Git.
- Never edit a migration listed in `supabase/migrations/applied.sha256`; add a new migration instead.
- Prepare deployment changes locally. Production migrations, publication, purchases, and paid services need explicit authorization.
- The Orbit reference controls the production mark. Current artwork is provisional until compared against Option 02.
- Run graphify for explicit `/graphify` requests.

## Financial integrity

- Money is exact: integer minor units in Go and SQL, `bigint` in TypeScript, `big.Rat` for rate arithmetic. Never use binary floating point for an authoritative amount.
- The ledger is append-only. Corrections are reversals. Erasing a whole account through `barya.erase_wallet()` is the only deletion. Plan records (employment, shifts, obligations) are versioned with the wallet revision: a change closes the current row once (`valid_to`) and inserts a replacement. The runtime role cannot update anything else.
- Every derived result must be reproducible from a wallet version. Forecasts read only records that existed at the requested version and report their calculation and rule versions.
- Payroll rules are versioned per CRA T4127 edition and selected by pay date. Add a new edition as a new rule set with its source, extend the reconciliation test, and never reuse rules for a year without published values.
- Label results by basis: confirmed (posted), estimated (calculated), planned (user-entered). Hypothetical scenarios never write to the ledger.
- Preserve idempotency and tenant ownership: client-generated mutation IDs, expected versions, forced RLS, composite ownership keys. Feed pages must account for every revision (`planChanges`).

## Product structure

- Workspaces are Today, Money, Work and Future. Add a module inside an existing workspace with contextual navigation and a deep link; do not add navigation for features that are not built.
- Intelligence is deterministic first. Optional language models may explain verified results but never produce balances, deductions, payroll or forecasts, and financial data is not sent to external AI providers by default.

## Writing and history

- Commit messages, documentation, comments and interface copy describe the product and its engineering. Do not add coding-assistant attribution, co-author trailers for tools, or references to prompts or agent sessions.
- Local tooling directories (`.claude/`, `.codex/`, `.cursor/`, `.agents/`) stay untracked.

## Verify

```sh
npm run check && npm test && npm run build
supabase/tests/local-postgres.sh          # migrations, RLS policy tests, Go race and integration tests
scripts/with-local-wallet.sh npm run test:e2e   # BARYA_LOCAL_PORT and BARYA_BROWSER_PORT isolate concurrent runs
xcodebuild -project apps/ios/Barya.xcodeproj -scheme Barya -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -only-testing:BaryaTests test
```
