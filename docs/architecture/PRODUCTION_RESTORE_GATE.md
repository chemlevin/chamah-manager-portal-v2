# Production restore gate — 2026-12-11

Status: BLOCKED pending isolated database restore; do not merge PR #9 yet.
Scope: 405 Production migration ledger entries and 201 SQL files in the migration directory of commit 142890a2b6b1e9f661bdbdfb80e5c085c6321754. This is a source inventory, not a schema comparison or recovery test.

Content-equivalence audit (Git blob hash with original SQL and whitespace/newline variants):
- 128 content matches, including 84 under different version identifiers.
- 7 intentional public replay variants omit confidential data and data-specific checks.
- 33 other version matches with different contents.
- 20 same-name matches with unverified contents.
- 217 without a match in the migration directory. Standalone patches and superseding definitions require separate review; this does not prove missing functionality.

Vercel: preview deployments disabled by settings update for chamah-portal and cmh-ops; dedicated preview project unchanged. Production alias and ten-report registry verified active. No production credentials, database records or domain assignments changed.

Restore gate:
1. Establish reviewed canonical schema baseline from the protected migration ledger and live catalog; preserve historical ledger and all Git parents. Never run historic migrations blindly against live Production.
2. Create an isolated clean Supabase branch (requires explicit cost authorization). Replay baseline and subsequent schema migrations with no production data. Compare tables, views, functions, constraints, indexes, triggers, RLS and grants.
3. Seed synthetic fixtures privately, verify all ten report routes, director-only access and R09/R10 reconciliation. Test protected backup recovery separately.
4. Approve PR only once isolated replay and access tests pass. No forced merge or migration repair without evidence.
