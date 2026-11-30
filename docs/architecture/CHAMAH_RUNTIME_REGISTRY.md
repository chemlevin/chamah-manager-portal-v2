# CHAMAH Runtime Registry

Status: Authoritative

This is the only authoritative current-runtime identity registry. All other documents must refer to it and must not duplicate or override its values.

Status values: `VERIFIED`, `UNKNOWN`, `BLOCKED`, `STALE`.

Verification date for entries below: `2026-11-30`.

## Repository

| Field | Value | Status | Evidence |
|---|---|---|---|
| Active branch | `codex/oauth-canonical-host` | VERIFIED | Git inspection, 2026-11-21 |
| Active deployed implementation commit | `06750b239d673670f035ad32ad3cdd9dc596c95c` | VERIFIED | Git inspection, remote branch push, runtime-health, and deployed source hash, 2026-11-30 |
| Working tree | Dirty | VERIFIED | Git inspection, 2026-11-21 |

## Production

| Field | Value | Status | Evidence |
|---|---|---|---|
| Vercel project | `chamah-portal` | VERIFIED | Vercel read-only evidence, 2026-11-21 |
| Vercel project ID | `prj_6IND7ee2E9s3KispBh6iBDWwQo6X` | VERIFIED | Vercel read-only evidence, 2026-11-21 |
| Canonical alias | `https://chamah-portal.vercel.app` | VERIFIED | Vercel read-only evidence, 2026-11-21 |
| READY deployment | `dpl_D49qNeQLZHtdTHk3xcrVioAjPmc5` | VERIFIED | `chamah-portal.vercel.app` alias read-back and Vercel deployment inspection, 2026-11-30 |
| Serving deployment SHA | `06750b239d673670f035ad32ad3cdd9dc596c95c` | VERIFIED | Runtime-health read-back, clean release-worktree deployment, and deployed `api/mcp.js` SHA-1 match, 2026-11-30 |
| Supabase project | `vyyfuaqmbxvfqgbfqooc` / `chamah-manager` | VERIFIED CONFIGURATION | Vercel Production environment metadata and Supabase project read-back, 2026-11-23 |
| Edge Function versions | Not established in this registry | UNKNOWN | Requires Production inspection |
| MCP origin/catalog | `https://chamah-portal.vercel.app/api/mcp`; MCP 1.10.0 deployed Director catalog includes generic budget actuals plus governed employee-allocation and department-expense-policy Preview/Approval/Commit/Read-back | VERIFIED DEPLOYED ARTIFACT / CURRENT CONNECTOR CATALOG CACHED | Runtime-health, deployed `api/mcp.js` SHA-1 `ad3cfcc271f2416dea02030396b90a80828e4d58`, authenticated Director profile, and database RPC execution, 2026-11-30 |
| OAuth issuer | `https://vyyfuaqmbxvfqgbfqooc.supabase.co/auth/v1` | VERIFIED CONFIGURATION | Production runtime contract and authenticated live connector, 2026-11-29 |

## Code Preview

| Field | Value | Status | Evidence |
|---|---|---|---|
| Vercel project | `chamah-manager-portal-v2-preview` | VERIFIED | Vercel project and domain read-back, 2026-11-23 |
| Vercel project ID | `prj_TLJVhQfA8oTkM5MCqfehqmBfVGwy` | VERIFIED | Vercel and `.vercel/project.json`, 2026-11-21 |
| Preview origin | `https://chamah-director-preview.vercel.app` | VERIFIED AS CONFIGURED | Vercel environment evidence, 2026-11-21 |
| READY deployment | `dpl_4CYtYbJb7QxqF1UCkhFjmaureHAC` | VERIFIED | Canonical alias inspection and runtime-health read-back, 2026-11-30 |
| Serving deployment SHA | `06750b239d673670f035ad32ad3cdd9dc596c95c` | VERIFIED | Runtime-health read-back, 2026-11-30 |
| Supabase project | `iwsbjudahtjyigecymzd` / `chamah-manager-preview` | VERIFIED ISOLATED CANDIDATE | Supabase project read-back; distinct project/org/host from Production, 2026-11-23 |
| Business-data use | Allowed only through Preview target after Director access and backfill authorization checks | VERIFIED MAPPING / OPERATIONS PENDING | Vercel Preview target metadata, Supabase project read-back, 2026-11-23 |

## Business-data Preview

| Field | Value | Status | Evidence |
|---|---|---|---|
| Vercel project | `chamah-manager-portal-v2-preview` / `prj_TLJVhQfA8oTkM5MCqfehqmBfVGwy` | VERIFIED | `chamah-director-preview.vercel.app` domain read-back, 2026-11-23 |
| Supabase project | `iwsbjudahtjyigecymzd` / `chamah-manager-preview` | VERIFIED ISOLATED | Supabase project read-back; distinct from Production `vyyfuaqmbxvfqgbfqooc`, 2026-11-23 |
| MCP/OAuth identity | `https://chamah-director-preview.vercel.app` / `https://iwsbjudahtjyigecymzd.supabase.co/auth/v1` | VERIFIED CONFIGURATION | Non-secret Preview environment metadata, 2026-11-23 |
| Business-data ingestion | Pending Director-approved Preview backfill scope and authenticated Director verification | BLOCKED PENDING AUTHORIZATION | Governance rule |

### Environment mapping conflict — verified 2026-11-23

- Canonical Production alias `https://chamah-portal.vercel.app` is attached to Vercel project `prj_6IND7ee2E9s3KispBh6iBDWwQo6X` (`chamah-portal`) and its Production environment metadata identifies Supabase `vyyfuaqmbxvfqgbfqooc`.
- Canonical Preview alias `https://chamah-director-preview.vercel.app` is attached to Vercel project `prj_TLJVhQfA8oTkM5MCqfehqmBfVGwy` (`chamah-manager-portal-v2-preview`) and its Preview environment metadata identifies Supabase `iwsbjudahtjyigecymzd`.
- The Preview Vercel project also contains stale `production`-target variables whose non-secret metadata identifies `iwsbjudahtjyigecymzd` and `chamah-director-preview.vercel.app`. These do not change the verified canonical Preview target, but must not be treated as Production identity.
- `cmh-ops` is a separate Vercel project (`prj_GBZ13QkCzik7cHYDqKRFDLBDUUwT`) with domains `chamah-manager-portal-v2.vercel.app` and `cmh-ops-chamah.vercel.app`; it is not the canonical Production or Preview portal.
- Candidate Supabase isolation read-back found zero foreign servers and no `postgres_fdw`/`dblink` extensions. This proves database-level link absence for the inspected candidate, not application-level authorization or deployment readiness.

## Accessible Supabase project

| Field | Value | Status | Evidence |
|---|---|---|---|
| Project | `chamah-manager` / `vyyfuaqmbxvfqgbfqooc` | VERIFIED | Supabase read-only evidence, 2026-11-21 |
| Status | `ACTIVE_HEALTHY` | VERIFIED | Supabase read-only evidence, 2026-11-21 |
| Environment relationship | Not established | UNKNOWN | Requires environment-specific verification |

## Edge Functions observed

| Function | Version | JWT | Status | Evidence |
|---|---:|---|---|---|
| `portal-mcp-server` | 2 | enabled | VERIFIED | Supabase read-only evidence |
| `portal-mcp-readonly` | 2 | enabled | VERIFIED | Supabase read-only evidence |
| `portal-users` | 9 | enabled | VERIFIED | Supabase read-only evidence |
| `portal-workforce-workbench` | 25 | enabled | VERIFIED | Supabase read-only evidence |
| `portal-oauth-callback-relay` | 3 | disabled | VERIFIED | Supabase read-only evidence |
| `portal-bank-workbench` | 20 | enabled | VERIFIED | Supabase read-only evidence |
| `portal-runtime-config` | 3 | enabled | VERIFIED | Supabase read-only evidence |
| `portal-settings` | 4 | enabled | VERIFIED | Supabase read-only evidence |
| `portal-bank-transfer-workbench` | 6 | enabled | VERIFIED | Supabase read-only evidence |

## Canonical Preview Operational Workspace

| Field | Value | Status | Evidence |
|---|---|---|---|
| Connector classification | Current Operational Workspace | VERIFIED IN SOURCE / PREVIEW DEPLOYMENT | `api/mcp.js`, `api/mcp-operational-workspace.js` |
| Canonical endpoint | `https://chamah-director-preview.vercel.app/api/mcp` | VERIFIED | Preview routing and runtime contract |
| Compatibility endpoint | `https://chamah-director-preview.vercel.app/api/mcp-operational-workspace` | COMPATIBILITY ONLY | Same handler; not a separate connector identity |
| Vercel project | `prj_TLJVhQfA8oTkM5MCqfehqmBfVGwy` | VERIFIED | Preview deployment evidence |
| Deployment | `dpl_4CYtYbJb7QxqF1UCkhFjmaureHAC` | VERIFIED | Active canonical alias assignment and READY deployment, 2026-11-30 |
| Runtime commit | `06750b239d673670f035ad32ad3cdd9dc596c95c` | VERIFIED | Clean release-worktree deployment and runtime-health read-back, 2026-11-30 |
| Supabase project | `iwsbjudahtjyigecymzd` | VERIFIED CONFIGURATION | Preview environment evidence |
| Database fix | `20261122200000_preview_digest_qualified_staging_fix` applied | VERIFIED | Qualified `extensions.digest(convert_to(...,'UTF8'),'sha256')`; live SQL read-back, 2026-11-22 |
| Canonical lineage migration | `20261123185627_canonical_lineage_and_query_resolver` applied | VERIFIED PREVIEW ONLY | Supabase migration read-back, 2026-11-23 |
| Director backfill migration | `20261123200000_director_preview_historical_backfill` applied | VERIFIED PREVIEW ONLY | Supabase migration and routine read-back, 2026-11-23; no backfill run yet |
| OAuth issuer | `https://iwsbjudahtjyigecymzd.supabase.co/auth/v1` | VERIFIED CONFIGURATION | Preview metadata evidence |
| Allowed tools | Read-only operational catalog/report/analysis/search tools plus staging/batch evidence tools | VERIFIED IN SOURCE / LIVE CONNECTOR | Read tools route to read-only RPCs; staging route remains isolated to `prepare_operational_batch` |
| Approval/commit/canonical writes | Ordinary approval/commit absent; dedicated Director backfill only | VERIFIED IN SOURCE | Preview handler boundary; dedicated RPC writes lineage/entity-links/review-items only |

| Active connector reachability | VERIFIED | Current `Chamah Operational Workspace` connector succeeded against canonical alias, 2026-11-23 |

The Preview `/api/mcp` route delegates to the Preview-only Operational Workspace handler. Production `/api/mcp` retains the Business MCP implementation under the Production runtime contract.

## MCP

| Field | Value | Status | Evidence |
|---|---|---|---|
| Application MCP implementation | `api/mcp.js` | VERIFIED IN SOURCE | Repository inspection |
| Director catalog | Broad catalog excluding unsafe legacy tools | VERIFIED IN SOURCE / DEPLOYED PARITY UNKNOWN | `api/mcp.js` |
| Manager catalog | Institution-scoped read-only tools | VERIFIED IN SOURCE / DEPLOYED PARITY UNKNOWN | `api/mcp.js` |
| Operational/Analytical/Manager origins | Not fully established | UNKNOWN | Requires runtime inspection |

## Update rule

Every update requires exact evidence, verification date, evidence source, affected environment, and reviewer/approver. Conflicts remain `UNKNOWN` or `BLOCKED`; values must never be selected by assumption.
