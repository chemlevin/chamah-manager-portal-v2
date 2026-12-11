# Draft integration of Production into main

This branch joins two previously unrelated Git histories while preserving both parents. Its application tree is based on the currently deployed Production branch, with the latest forecast schema-only migration synchronization. The main-only TAMAT parsing specification is retained. Three main-only SQL files are retained under docs/legacy-migrations/main-only for review rather than introduced into the executable migration directory.

Do not merge or run database migrations automatically from this draft. The wider historical migration ledger has unmatched timestamps and names on both sides. An unmatched timestamp or name does not establish that the corresponding SQL functionality is absent. Compare definitions and provenance, establish a canonical migration baseline, and test a fresh isolated environment before approving the merge.

The repository is public; restore confidential Production inputs only via the protected database, never Git. See FORECAST_REPORT_MIGRATION_PARITY.md.
