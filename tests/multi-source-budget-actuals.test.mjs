import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { resolveBudgetActuals } from '../chamah-manager-portal/new/actuals-calculations.js';

const migration = fs.readFileSync(new URL('../supabase/migrations/20261130083624_multi_source_budget_actuals.sql', import.meta.url), 'utf8');
const closureMigration = fs.readFileSync(new URL('../supabase/migrations/20261130143000_multi_source_budget_actuals_closure.sql', import.meta.url), 'utf8');
const mcp = fs.readFileSync(new URL('../api/mcp.js', import.meta.url), 'utf8');

test('employee 2171 recurring allocation assigns 100% employer cost to accounting from September', () => {
  const result = resolveBudgetActuals({
    sources: [
      { source_type_code: 'PAYROLL', source_record_id: 'sep-2171', employee_id: 'employee-2171', reporting_month: '2026-09-01', amount: 7605.47 },
      { source_type_code: 'PAYROLL', source_record_id: 'aug-2171', employee_id: 'employee-2171', reporting_month: '2026-08-01', amount: 7000, default_allocation_unit_id: 'legacy-office', default_budget_category_id: 'CAT-PAYROLL-NONSTAFF' },
    ],
    employeeAllocations: [{ employee_budget_allocation_id: 'rule-2171', employee_id: 'employee-2171', allocation_unit_id: 'office', budget_category_id: 'CAT-ACCOUNTING', allocation_percent: 100, effective_from: '2026-09-01', lifecycle_status: 'ACTIVE' }],
  });
  assert.equal(result.actualExpenseTotal, 14605.47);
  assert.deepEqual(result.canonicalRows.map(({ reporting_month, allocation_unit_id, budget_category_id, amount }) => ({ reporting_month, allocation_unit_id, budget_category_id, amount })), [
    { reporting_month: '2026-09', allocation_unit_id: 'office', budget_category_id: 'CAT-ACCOUNTING', amount: 7605.47 },
    { reporting_month: '2026-08', allocation_unit_id: 'legacy-office', budget_category_id: 'CAT-PAYROLL-NONSTAFF', amount: 7000 },
  ]);
  assert.equal(result.issues.length, 0);
});

test('stable source identity prevents double counting across repeated inputs', () => {
  const row = { source_type_code: 'BANK', source_record_id: 'bank-allocation-1', reporting_month: '2026-09-01', allocation_unit_id: 'office', budget_category_id: 'CAT-ACCOUNTING', economic_event_type: 'ACTUAL_EXPENSE', amount: 100 };
  const result = resolveBudgetActuals({ sources: [row, { ...row }] });
  assert.equal(result.actualExpenseTotal, 100);
  assert.equal(result.issues[0].code, 'DUPLICATE_ACTUAL_SOURCE');
});

test('actual expense and payment remain separate', () => {
  const base = { source_type_code: 'FUTURE', reporting_month: '2026-09-01', allocation_unit_id: 'office', budget_category_id: 'cat' };
  const result = resolveBudgetActuals({ sources: [
    { ...base, source_record_id: 'invoice-1', economic_event_type: 'ACTUAL_EXPENSE', amount: 500 },
    { ...base, source_record_id: 'payment-1', economic_event_type: 'PAYMENT', amount: 500 },
  ] });
  assert.equal(result.actualExpenseTotal, 500);
  assert.equal(result.paymentTotal, 500);
});

test('Rule 42 allocations cover every expense source without changing organization totals', () => {
  const sources = ['BANK', 'PAYROLL', 'DIRECTOR_ADJUSTMENT', 'BUSINESS_RULE', 'FUTURE'].map((source, index) => ({ source_type_code: source, source_record_id: `${source}-1`, reporting_month: '2026-09-01', allocation_unit_id: 'office', budget_category_id: `cat-${index}`, economic_event_type: 'ACTUAL_EXPENSE', amount: 100 }));
  const result = resolveBudgetActuals({ sources, reportingRules: [{ budget_expense_reporting_rule_id: 'rule-42', owner_allocation_unit_id: 'office', target_allocation_unit_id: 'daycare-1', allocation_percent: 40, effective_from: '2026-09-01', lifecycle_status: 'ACTIVE' }] });
  assert.equal(result.actualExpenseTotal, 500);
  assert.equal(result.analyticalRows.length, 5);
  assert.equal(result.analyticalRows.reduce((sum, row) => sum + row.amount, 0), 200);
});

test('migration encodes source registry, precedence, preview-only first case and Rule 43 reconciliation', () => {
  assert.match(migration, /create table public\.budget_actual_source_types/i);
  assert.match(migration, /not exists\(select 1 from public\.payroll_allocations/i);
  assert.match(migration, /portal_mcp_preview_employee_budget_allocation/i);
  assert.match(migration, /canonical_rows_created',0/i);
  assert.match(migration, /parameter_1='20'/i);
  assert.match(migration, /legacy_parameter_1','12'/i);
  assert.match(migration, /rule_42_version',4/i);
});

test('closure preserves defaults, exposes unclassified rows, and binds allocation commit to a digest', () => {
  assert.match(closureMigration, /DEFAULT_EXISTING_ATTRIBUTION/);
  assert.match(closureMigration, /UNCLASSIFIED_BUDGET_CATEGORY/);
  assert.match(closureMigration, /BANK_SETTLEMENT_PAYMENT/);
  assert.match(closureMigration, /private\.portal_consume_approval_digest/);
  assert.match(closureMigration, /portal_mcp_commit_employee_budget_allocation/);
  assert.match(closureMigration, /organization_actual_expense_total/);
});

test('Production MCP exposes actuals and the governed employee allocation lifecycle', () => {
  assert.match(mcp, /name:'get_budget_actuals'/);
  assert.match(mcp, /name:'preview_employee_budget_allocation'/);
  assert.match(mcp, /rpc='portal_mcp_budget_actuals'/);
  assert.match(mcp, /rpc='portal_mcp_preview_employee_budget_allocation'/);
  assert.match(mcp, /name:'request_employee_budget_allocation_approval'/);
  assert.match(mcp, /name:'commit_employee_budget_allocation'/);
  assert.match(mcp, /name:'get_employee_budget_allocation_batch'/);
});
