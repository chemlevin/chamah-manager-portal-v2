import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { allocateSharedRolePayroll, recognizeAnnualExpense } from '../chamah-manager-portal/new/actuals-calculations.js';

const migration = fs.readFileSync(new URL('../supabase/migrations/20261130151136_generic_monthly_expense_recognition.sql', import.meta.url), 'utf8');
const historicalRepair = fs.readFileSync(new URL('../supabase/migrations/20261130175014_historical_expense_recognition_effective_dates.sql', import.meta.url), 'utf8');
const missingQuantityRepair = fs.readFileSync(new URL('../supabase/migrations/20261130175306_expense_recognition_missing_quantity_fail_closed.sql', import.meta.url), 'utf8');
const roleAmbiguityRepair = fs.readFileSync(new URL('../supabase/migrations/20261130180259_shared_payroll_role_column_ambiguity_fix.sql', import.meta.url), 'utf8');
const nullOpeningDateRepair = fs.readFileSync(new URL('../supabase/migrations/20261130180349_expense_report_null_daycare_open_date_fix.sql', import.meta.url), 'utf8');
const mcp = fs.readFileSync(new URL('../api/mcp.js', import.meta.url), 'utf8');

const rule = { lifecycle_status: 'ACTIVE', role_code: 'ROLE-INSTRUCTOR', eligible_daycare_codes: ['DC-MAHANE','DC-MERKAZI','DC-SNIF','DC-NEOT','DC-GANON'], excluded_daycare_codes: ['DC-ASHKELON'] };
const payroll = [{ payroll_record_id: 'payroll-regression', employee_id: 'employee-regression', payroll_month: '2026-09-01', employer_cost: 5269.98 }];
const roles = [{ employee_id: 'employee-regression', role_code: 'ROLE-INSTRUCTOR', effective_from: '2026-04-01', effective_to: null, is_primary: true }];
const occupancy = [
  ['DC-MAHANE',96],['DC-MERKAZI',77],['DC-SNIF',71],['DC-NEOT',57],['DC-GANON',21],['DC-ASHKELON',102],
].map(([daycare_code,children_count]) => ({ daycare_code, children_count, reporting_month: '2026-09-01' }));

test('shared instructor payroll uses only configured eligible occupancy and reconciles cents', () => {
  const result = allocateSharedRolePayroll({ payrollRows: payroll, roleRows: roles, occupancyRows: occupancy, rule });
  assert.equal(result.status, 'ALLOCATED');
  assert.equal(result.allocations.length, 5);
  assert.equal(result.allocations.find((row) => row.daycare_code === 'DC-MAHANE').amount, 1571.17);
  assert.equal(result.allocations.some((row) => row.daycare_code === 'DC-ASHKELON'), false);
  assert.equal(result.allocations.reduce((sum, row) => Math.round((sum + row.amount) * 100) / 100, 0), 5269.98);
});

test('shared payroll fails closed on ambiguous roles or incomplete occupancy', () => {
  const ambiguous = allocateSharedRolePayroll({ payrollRows: payroll, roleRows: [...roles, { ...roles[0], role_code: 'ROLE-OTHER' }], occupancyRows: occupancy, rule });
  assert.equal(ambiguous.status, 'HOLD');
  assert.equal(ambiguous.allocations.length, 0);
  const missing = allocateSharedRolePayroll({ payrollRows: payroll, roleRows: roles, occupancyRows: occupancy.filter((row) => row.daycare_code !== 'DC-GANON'), rule });
  assert.equal(missing.status, 'HOLD');
  assert.equal(missing.allocations.length, 0);
});

test('monthly prorata uses deterministic cents and reconciles the annual amount', () => {
  const months = Array.from({ length: 12 }, (_, i) => new Date(Date.UTC(2026 + Math.floor((8 + i) / 12), (8 + i) % 12, 1)).toISOString().slice(0, 7));
  const recognized = months.map((month) => recognizeAnnualExpense({ annualAmount: 4000, method: 'MONTHLY_PRORATA', month, schoolYearStart: '2026-09' }).recognizedAmount);
  assert.deepEqual(recognized.slice(0, 5), [333.34,333.34,333.34,333.34,333.33]);
  assert.equal(recognized.reduce((sum, value) => Math.round((sum + value) * 100) / 100, 0), 4000);
  assert.equal(recognizeAnnualExpense({ annualAmount: 4000, method: 'MONTHLY_PRORATA', month: '2026-09' }).status, 'MISSING_RECOGNITION_PERIOD');
});

test('designated and charge-month recognition remain separate from payment timing', () => {
  assert.equal(recognizeAnnualExpense({ annualAmount: 10000, method: 'DESIGNATED_MONTH', designatedMonth: 5, month: '2027-05' }).recognizedAmount, 10000);
  assert.equal(recognizeAnnualExpense({ annualAmount: 10000, method: 'DESIGNATED_MONTH', designatedMonth: 5, month: '2026-09' }).recognizedAmount, 0);
  assert.equal(recognizeAnnualExpense({ annualAmount: 5000, method: 'ACTUAL_OR_APPROVED_CHARGE_MONTH', month: '2026-09' }).status, 'PENDING_RECOGNITION_MONTH');
  assert.equal(recognizeAnnualExpense({ annualAmount: 5000, method: 'ACTUAL_OR_APPROVED_CHARGE_MONTH', approvedChargeMonth: '2026-10-01', month: '2026-10' }).recognizedAmount, 5000);
  assert.equal(recognizeAnnualExpense({ annualAmount: 5000, method: 'ANNUAL_INFORMATION_ONLY', month: '2026-10' }).recognizedAmount, 0);
});

test('migration is generic, governed, analytical-only and preserves existing semantics', () => {
  for (const token of ['MONTHLY_PRORATA','DESIGNATED_MONTH','ACTUAL_OR_APPROVED_CHARGE_MONTH','ANNUAL_INFORMATION_ONLY','PAYROLL_OCCUPANCY_ANALYTICAL_V1','LARGEST_REMAINDER_CENTS','MONTHLY_ENROLLMENT','portal_mcp_monthly_expense_report']) assert.match(migration, new RegExp(token));
  assert.match(migration, /lifecycle_status in \('ACTIVE','APPROVED'\)/);
  assert.match(migration, /organization_total_includes_shared_role_analytical',false/);
  assert.match(migration, /annual_budget_managerial_expense_and_payment_are_distinct',true/);
  assert.match(migration, /payment_timing_changes_recognition',false/);
  assert.doesNotMatch(migration, /Miriam|מרים|4165|2026-09-01.*5269\.98/);
});

test('historical reporting uses effective dates and missing quantities fail closed', () => {
  assert.match(historicalRepair, /c\.effective_from<=/);
  assert.match(historicalRepair, /c\.effective_to is null or c\.effective_to>=m\.reporting_month/);
  assert.match(historicalRepair, /coalesce\(ce\.status,''\) not in \('CANCELLED','REJECTED','DRAFT'\)/);
  assert.match(historicalRepair, /position\(\$\$ce\.status='ACTIVE'\$\$ in revised\)>0/);
  assert.match(missingQuantityRepair, /case when count\(ce\.\*\)=0 then null/);
  assert.match(missingQuantityRepair, /case when c\.quantity is null then null/);
  assert.match(roleAmbiguityRepair, /r\.target_category_code/);
  assert.match(roleAmbiguityRepair, /position\(\$\$select rr\.\*,r\.\*,\$\$ in revised\)>0/);
  assert.match(nullOpeningDateRepair, /d\.opened_on is null or d\.opened_on<=/);
});

test('Production MCP exposes the generic monthly expense report', () => {
  assert.match(mcp, /name:'get_monthly_expense_report'/);
  assert.match(mcp, /portal_mcp_monthly_expense_report/);
  assert.match(mcp, /const SERVER_VERSION = '1\.11\.0'/);
});
