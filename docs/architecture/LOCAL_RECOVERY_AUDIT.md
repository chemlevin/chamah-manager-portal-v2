# Local recovery audit — execution handoff

Status: **NOT RUN / merge blocked.** No new hosted project or paid resource exists. The free hosted project creation attempt was rejected because the account owner already has two active free projects across organizations. The existing Production project remains unchanged. The current assistant runtime lacks a Docker-compatible runtime and PostgreSQL/Supabase CLI. Execute the steps below only in a local Codex terminal with Docker and Supabase CLI available.

## Scope and guardrails

- Use branch `codex/reconcile-production-main`; do not merge PR #9 until all gates pass.
- Never execute migration repair, db push, remote db reset, or a historical migration against Production or the existing Preview project.
- Do not use the repository's linked Supabase project ID. Use a fresh temporary local work directory and fresh local project ID, with localhost-only binding and no Production credentials.
- Never commit or publish a database dump, actual data, secrets, private inputs, or output containing them. Historical SQL may contain Production-specific values or outbound operations: review for data seeds, scheduled jobs, webhooks, remote calls and destructive actions before execution. Keep real data and the original protected ledger separate from the public repo.
- Do not pause, delete, upgrade or repurpose either existing hosted project. No paid resources.

## Local execution procedure

1. Record the source SHA and verify the installed Supabase CLI, Docker and PostgreSQL 17 support (`supabase --version`, `supabase init --help`, `supabase start --help`, `supabase db reset --help`, `supabase stop --help`, `docker info`). Use the installed/pinned version. Do not install a paid service.
2. Create a fresh local-only temporary work directory outside the repo. Run `supabase init` there and verify its unique local project ID and `[db] major_version = 17`. Never run `supabase link`. Ensure ports are not already in use. Use a dedicated Docker network bound to 127.0.0.1 (documented `docker network create -o com.docker.network.bridge.host_binding_ipv4=127.0.0.1 <unique-network>` and `supabase start --network-id <unique-network>`). Prevent outbound application calls; no real secrets or Production endpoints. Do not expose the stack publicly.
3. Review and copy the repository migration directory into that temporary local project. Run `supabase db reset --local --no-seed` only after verifying the selected local instance. Capture the first error and exact migration filename. Do not treat errors as permission to skip migrations. If the historical chain cannot be replayed cleanly, reconcile the dependencies and build a reviewed schema baseline from authorized, read-only schema extraction from the correct Production project. Keep private material out of public Git; test against a clean local instance again.
4. Compare live catalog definitions, columns, constraints, indexes, functions, views, triggers, grants and RLS with the read-only Production reference. Counts below are only a smoke check, not proof of equivalence. Verify all 10 reports and roles using synthetic fixtures; confirm R09/R10 reconciliation, no recognition of unconfirmed retro, no unauthorized read/write access, and correct financial input handling. Test backup recovery separately using a permitted private backup/restore procedure; never copy real personal or financial data into public Git.
5. Record exact failures and corrected migration provenance in the draft PR. Preserve legacy ledger and both Git histories. Do not mark the restore gate passed until a clean replay and functional/security tests actually succeed. Stop only the temporary local stack with `supabase stop --no-backup` after verifying its project ID; remove only its own temporary network and files after collecting sanitized evidence.

## Read-only reference check

2026-12-12: Production ledger has 405 entries; 204 SQL files under supabase/ in the reviewed branch (201 migrations and 3 other SQL files). 128 ledger entries content-match Git SQL including whitespace/newline variants; none of the three additional SQL files increased that exact-match count. The remaining migration discrepancies require review; absence of a hash match does not imply missing live functionality.

Read-only catalog query (execute on Production via authorized read-only access, then on the local test DB; do not include data rows):
```sql
SELECT n.nspname AS schema,
 count(*) FILTER (WHERE c.relkind IN ('r','p')) AS tables,
 count(*) FILTER (WHERE c.relkind='v') AS views,
 count(*) FILTER (WHERE c.relkind='m') AS materialized_views,
 count(*) FILTER (WHERE c.relkind IN ('r','p') AND c.relrowsecurity) AS rls_tables,
 count(*) FILTER (WHERE c.relkind IN ('i','I')) AS indexes,
 (SELECT count(*) FROM pg_proc p WHERE p.pronamespace=n.oid) AS routines,
 (SELECT count(*) FROM pg_policy p JOIN pg_class t ON t.oid=p.polrelid WHERE t.relnamespace=n.oid) AS policies
FROM pg_namespace n LEFT JOIN pg_class c ON c.relnamespace=n.oid
WHERE n.nspname IN ('public','private')
GROUP BY n.oid,n.nspname ORDER BY 1;
```
Source: Supabase local development documentation https://supabase.com/docs/guides/local-development .

The counts query was executed on Production; no local replay has been performed. See PRODUCTION_RESTORE_GATE.md.
