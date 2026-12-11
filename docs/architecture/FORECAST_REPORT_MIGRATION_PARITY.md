# Forecast report migration parity

Production release: report registry 1.4.0; forecast engine V2.

The dated SQL files in this release contain the schema, report logic, and registry changes. This repository is public. Production-specific bank balances, transaction references, director inputs, and the internal retro assumption must never be committed to this repository. The protected database retains the exact executed migration history. On a new authorized environment, restore private inputs separately after applying the schema; missing inputs must remain unknown, not zero. The original retro migration is a public replay variant using the same private parameter schema as the later configuration migration. The later migration is idempotent for that schema and function. Data-specific assertions were run on Production; their confidential constants are excluded here.

## Migration manifest

| Version | Name | Public source |
|---|---|---|
| 20261211042203 | add_august_reserve_to_canonical_profit_reports | Exact executed SQL |
| 20261211042257 | report_registry_1_1_august_reserve_presentation | Exact executed SQL |
| 20261211090826 | forecast_expanded_staffing_retro_information_only | Schema-only; private data/test values omitted |
| 20261211092046 | forecast_shared_profit_cash_bridge_and_compact_management_summary | Schema-only; private data/test values omitted |
| 20261211092113 | activate_compact_forecast_report_registry_1_3 | Exact executed SQL |
| 20261211092610 | forecast_classified_bank_profit_bridge | Exact executed SQL |
| 20261211092850 | forecast_director_reported_inputs_and_missing_evidence | Schema-only; private data/test values omitted |
| 20261211093142 | forecast_director_designated_outside_scope_transfers | Schema-only; private data/test values omitted |
| 20261211094922 | forecast_budget_only_nonpayroll_and_actual_payroll_average | Schema-only; private data/test values omitted |
| 20261211095032 | forecast_use_budget_for_accounting_and_separate_development | Schema-only; private data/test values omitted |
| 20261211095105 | activate_budget_based_forecast_registry_1_4 | Exact executed SQL |
| 20261211105032 | forecast_private_retro_parameter_configuration | Schema-only; private data/test values omitted |

## Private inputs to restore separately

- `private.financial_forecast_bank_snapshots`: authorized opening and closing bank snapshots and verification status.
- `private.financial_forecast_management_inputs`: management assumptions, payment ranges, declarations.
- `private.financial_forecast_transfer_designations`: authorized cash-scope classifications matched to actual transactions.
- `private.financial_forecast_retro_parameters`: internal estimate parameter, scoped to school year, never recognized revenue.

Do not replay production-specific data migrations into another environment. Do not publish database exports or production data-specific tests. A schema-only replay is not a data backup. Existing Production migrations must not be run a second time.
