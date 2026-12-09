import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';

const sql=readFileSync(new URL('../supabase/migrations/20261129105543_production_workforce_profile_monthly_readback.sql',import.meta.url),'utf8');

test('canonical profile exposes complete workforce history and monthly allocations',()=>{
  for(const key of ['employee','employments','assignments','pay_terms','certificates','eligibility','leave_periods','monthly_statuses','monthly_allocations']) assert.match(sql,new RegExp(`'${key}'`));
  assert.match(sql,/a\.allocated_hours hours/);
  assert.match(sql,/a\.allocation_amount employer_cost/);
  assert.match(sql,/a\.daycare_id/);
});

test('monthly status contract is employment and leave based, never payroll absence based',()=>{
  for(const status of ['ACTIVE','INACTIVE','MATERNITY_LEAVE','SICKNESS','ABSENCE','UNCLASSIFIED']) assert.match(sql,new RegExp(`'${status}'`));
  assert.match(sql,/'missing_payroll_implies_termination',false/);
  assert.match(sql,/'termination_evidence','employment_end_date'/);
  const statusSection=sql.slice(sql.indexOf('monthly_statuses as'),sql.indexOf('monthly_allocations as'));
  assert.doesNotMatch(statusSection,/payroll_records|payroll_month/);
});

test('profile remains read-only, actor-authorized, and permission-scoped',()=>{
  assert.match(sql,/portal_is_authorized\(auth\.uid\(\),'OPERATIONS\.READ'\)/);
  assert.match(sql,/language sql\s+stable\s+security definer/);
  assert.match(sql,/revoke all on function/);
  assert.match(sql,/grant execute on function/);
  assert.doesNotMatch(sql,/insert into|update public\.|delete from/i);
});
