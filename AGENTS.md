# Barya

- Read `docs/BUILD_STATE.md` before expanding the product. Verify one end-to-end workflow before adding another.
- Keep browser, iOS, and Go API behavior aligned. Update `packages/api-contracts/barya.openapi.yaml` and regenerate TypeScript types after a contract edit.
- Preserve exact minor-unit accounting, idempotency, tenant ownership, and append-only financial history. Run isolated PostgreSQL tests for ledger changes.
- Use synthetic data and isolated worktrees for concurrent or destructive tests. Keep credentials, statements, and receipts out of Git.
- The Orbit reference controls the production mark. Current artwork is provisional until compared against Option 02.
- Prepare deployment changes locally. Production migrations, publication, purchases, and paid services need explicit authorization.
- Run graphify for explicit `/graphify` requests.
