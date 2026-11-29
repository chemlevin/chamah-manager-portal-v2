import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';

const calculationSource = fs.readFileSync(new URL('../chamah-manager-portal/new/budget-calculations.js', import.meta.url), 'utf8');
const runtimeSource = fs.readFileSync(new URL('../supabase/functions/portal-runtime-config/index.ts', import.meta.url), 'utf8');
const migration = fs.readFileSync(new URL('../supabase/migrations/20261129172816_realistic_staffing_final_integration.sql', import.meta.url), 'utf8');
const verificationMigration = fs.readFileSync(new URL('../supabase/migrations/20261129180839_realistic_staffing_verification_fix.sql', import.meta.url), 'utf8');

test('Rule 73 monthly information and Rule 74 annual baseline use stable keys and separate persisted datasets', () => {
  assert.match(calculationSource, /monthlyRealisticStaffing: 'b8a3d3cd-c8d9-4a56-8e15-4ed086843cef'/);
  assert.match(calculationSource, /annualStaffingBaseline: 'ffa80b01-9ea0-45d9-a5f0-43bb3bf58785'/);
  assert.match(runtimeSource, /daycare_monthly_staffing_information/);
  assert.match(runtimeSource, /daycare_annual_staffing_baselines/);
  assert.match(migration, /create table if not exists public\.daycare_monthly_staffing_information/);
  assert.match(migration, /create table if not exists public\.daycare_annual_staffing_baselines/);
});

test('verification correction derives the full missing-hour complement once and binds real governed lineage', () => {
  assert.match(verificationMigration, /scheduled-new\.operating_hours/);
  assert.match(verificationMigration, /ACTIVE_WEEKLY_SCHEDULE_MINUS_CANONICAL_ACTUAL/);
  assert.doesNotMatch(verificationMigration, /sum\([^)]*daycare_calendar_exceptions/i);
  assert.match(verificationMigration, /Exactly one approved governed batch must own staffing correction/);
  assert.match(verificationMigration, /staffing_monthly_digest/);
  assert.match(verificationMigration, /staffing_baseline_digest/);
  assert.match(verificationMigration, /source_monthly_result_id is null/);
});

test('baseline corrections automatically execute enforced Rules 34-37 and replace downstream materialization', () => {
  assert.match(verificationMigration, /delete from public\.staffing_baseline_budget_consumption/);
  assert.match(verificationMigration, /private\.evaluate_safe_numeric_expression/);
  assert.match(verificationMigration, /insert into public\.calculation_rule_results/);
  assert.match(verificationMigration, /SAFE_EXPRESSION_BUDGET_V1/);
  assert.match(verificationMigration, /after insert or update of source_monthly_result_id,payload_digest,approved_staff_fte/);
  assert.match(verificationMigration, /calculation_result_id/);
});

test('nearest-half calculation includes holiday hours and active manager/cook positions while payroll remains untouched', () => {
  assert.match(calculationSource, /requiredStaff \* \(numberValue\(operatingHours\) \+ holidayHours\)/);
  assert.match(calculationSource, /activeManagerPositions \+ activeCookPositions/);
  assert.match(calculationSource, /roundNearestHalf/);
  assert.match(calculationSource, /payrollBudget: caregiverBudget == null \? null : moneyRound\(caregiverBudget \+ fixedBudget\)/);
});

test('Ganon is fixed at 2.5 and office staffing budgets consume only Rule 74 baselines', () => {
  assert.match(migration, /dcode='DC-GANON' and new\.approved_staff_fte<>2\.5/);
  assert.match(calculationSource, /ANNUAL_STAFFING_CATEGORY_CODES/);
  assert.match(calculationSource, /annualBaseline \? budgetStaffFte \* rate \/ 12 : null/);
  assert.match(migration, /staffing_baseline_rule_key/);
  assert.match(migration, /'03e02e17-fb66-40b0-9c15-79e15c330aad'/);
});

test('calendar drafts and mutable rule-number lookup fail closed', () => {
  assert.match(migration, /Canonical calendar inputs are not fully approved/);
  assert.match(migration, /Stable Rule 73\/74 dependency mismatch/);
  assert.doesNotMatch(calculationSource, /rule_number\s*===\s*(73|74)/);
});
