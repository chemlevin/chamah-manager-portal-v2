import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';

const sql=readFileSync(new URL('../supabase/migrations/20261129122156_payroll_canonical_employee_linkage.sql',import.meta.url),'utf8');

test('payroll has a direct canonical employee/month relationship without uniqueness',()=>{
  assert.match(sql,/add column if not exists employee_id uuid references public\.employees/);
  assert.match(sql,/payroll_records_employee_month_idx/);
  assert.doesNotMatch(sql,/unique[^;]*employee_id[^;]*payroll_month/i);
  assert.match(sql,/multiple_records_per_employee_month',true/);
});

test('legacy employment linkage remains compatible but dates and assignments are irrelevant',()=>{
  assert.match(sql,/employee_id is not null or employment_id is not null/);
  assert.match(sql,/coalesce\(p\.employee_id,x\.employee_id\)=p_employee_id/);
  assert.doesNotMatch(sql,/employment_start_date|employment_end_date|employee_assignments/);
  assert.match(sql,/missing_payroll_implies_termination',false/);
});

test('governed correction is narrow, versioned, and create-disabled',()=>{
  assert.match(sql,/requires record_id and expected_row_version/);
  assert.match(sql,/Only payroll employee linkage fields are writable/);
  assert.match(sql,/p\.row_version=expected/);
  assert.match(sql,/update public\.payroll_records p set/);
  for(const forbidden of ['gross_pay','employer_cost','payroll_month','allocation_unit_id','daycare_id','role_id']) {
    const apply=sql.slice(sql.indexOf("if e<>'payroll_records'"),sql.indexOf('-- Preserve every prior profile field'));
    assert.doesNotMatch(apply,new RegExp(`set[^;]*${forbidden}`,'i'));
  }
});

test('employee profile exposes every payroll fact grouped by payroll month',()=>{
  assert.match(sql,/'payroll_records_by_month'/);
  assert.match(sql,/group by p\.payroll_month/);
  assert.match(sql,/jsonb_agg\(to_jsonb\(p\) order by p\.payroll_record_id\)/);
  assert.match(sql,/portal_is_authorized\(auth\.uid\(\),'OPERATIONS\.READ'\)/);
});
