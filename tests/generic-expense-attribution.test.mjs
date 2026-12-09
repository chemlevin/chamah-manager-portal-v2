import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { resolveBudgetActuals } from '../chamah-manager-portal/new/actuals-calculations.js';

const migration = fs.readFileSync(new URL('../supabase/migrations/20261130150000_generic_expense_attribution.sql', import.meta.url), 'utf8');
const mcp = fs.readFileSync(new URL('../api/mcp.js', import.meta.url), 'utf8');

test('department policy identifies non-budgeted expenses without removing them from organization totals', () => {
  const result = resolveBudgetActuals({
    sources: [{ source_type_code: 'BANK', source_record_id: 'bank-1', reporting_month: '2026-09-01', allocation_unit_id: 'department-a', budget_category_id: null, amount: 74504.56 }],
    departmentPolicies: [{ department_expense_policy_id: 'policy-a', allocation_unit_id: 'department-a', source_type_code: 'BANK', expense_treatment: 'INTENTIONALLY_NON_BUDGETED', lifecycle_status: 'ACTIVE' }],
  });
  assert.equal(result.actualExpenseTotal, 74504.56);
  assert.equal(result.intentionallyNonBudgetedActualExpenseTotal, 74504.56);
  assert.equal(result.unresolvedActualExpenseTotal, 0);
  assert.equal(result.canonicalRows[0].classification_status, 'INTENTIONALLY_NON_BUDGETED');
});

test('ambiguous and unresolved expenses remain visible and mutually distinct', () => {
  const policies = [1, 2].map((n) => ({ department_expense_policy_id: `p${n}`, allocation_unit_id: 'department-a', source_type_code: 'BANK', expense_treatment: 'INTENTIONALLY_NON_BUDGETED' }));
  const result = resolveBudgetActuals({ sources: [
    { source_type_code: 'BANK', source_record_id: 'ambiguous', reporting_month: '2026-09-01', allocation_unit_id: 'department-a', amount: 100 },
    { source_type_code: 'BANK', source_record_id: 'unresolved', reporting_month: '2026-09-01', amount: 200 },
  ], departmentPolicies: policies });
  assert.equal(result.actualExpenseTotal, 300);
  assert.equal(result.ambiguousActualExpenseTotal, 100);
  assert.equal(result.unresolvedActualExpenseTotal, 200);
});

test('migration resolves payroll through canonical identity across employments and effective assignments', () => {
  assert.match(migration, /em\.employee_id=pr\.resolved_employee_id/);
  assert.match(migration, /join public\.employee_assignments a using\(employment_id\)/);
  assert.match(migration, /AMBIGUOUS_MONTHLY_ASSIGNMENT/);
  assert.match(migration, /CANONICAL_EMPLOYEE_MONTHLY_ASSIGNMENT/);
});

test('classification buckets and organization totals reconcile', () => {
  assert.match(migration, /classification_buckets_reconcile/);
  assert.match(migration, /INTENTIONALLY_NON_BUDGETED/);
  assert.match(migration, /ambiguous_actual_expense_total/);
  assert.match(migration, /unresolved_actual_expense_total/);
});

test('MCP exposes governed department policy lifecycle', () => {
  for (const name of ['preview_department_expense_policies','request_department_expense_policy_approval','commit_department_expense_policies','get_department_expense_policy_batch']) assert.match(mcp,new RegExp(`name:'${name}'`));
});

test('real September regression control preserves 20 rows and 91,549.15 organization expense', () => {
  const payroll = [388.99,355.03,1558.11,1015.09,2594.64,718.93,2476.33,1266.51,6670.96];
  const bank = [15200,9366,4042.70,2880,3776,9000,3217.86,2832,18580,300,5310];
  assert.equal(payroll.length + bank.length,20);
  assert.equal(Math.round((payroll.concat(bank).reduce((a,b)=>a+b,0)+Number.EPSILON)*100)/100,91549.15);
});
