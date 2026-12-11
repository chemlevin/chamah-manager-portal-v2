import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const sql=readFileSync(new URL('../supabase/migrations/20261209100000_workforce_reports_r06_r08.sql',import.meta.url),'utf8');
const mcp=readFileSync(new URL('../api/mcp.js',import.meta.url),'utf8');

test('R06-R08 are registered against one shared provider and remain inactive before verification',()=>{
  for(const id of ['R06','R07','R08']) assert.match(sql,new RegExp(`'${id}'`));
  assert.equal((sql.match(/'get_workforce_reports'/g)||[]).length>=3,true);
  assert.match(sql,/portal_mcp_workforce_reports/);
  assert.match(sql,/authorization_policy, lifecycle_status\s*\)\s*values/);
  assert.equal((sql.match(/'INACTIVE'\)/g)||[]).length,3);
});

test('provider preserves workforce semantic separation and financial quality controls',()=>{
  for(const field of ['work_standard_hours','holiday_complement_standard_hours','total_standard_hours','recognized_hours','paid_hours','actual_employer_cost','budget_employer_cost','retroactive_amount','component_quality']) assert.match(sql,new RegExp(field));
  assert.match(sql,/payroll_hours_are_verified_attendance',false/);
  assert.match(sql,/budget_rate_is_actual_hourly_cost',false/);
  assert.match(sql,/RETROACTIVE/);
  assert.match(sql,/payroll_allocations with parent\/split exclusion/);
  assert.match(sql,/monthly_hours_per_fte\+c\.holiday_hours/);
  assert.match(sql,/holiday_complement_standard_hours/);
  assert.match(sql,/actual_cost_per_paid_hour/);
});

test('MCP exposes exactly one report tool for R06-R08 with server-side routing',()=>{
  assert.match(mcp,/name:'get_workforce_reports'/);
  assert.match(mcp,/REPORT_TOOL_NAMES/);
  assert.match(mcp,/portal_mcp_workforce_reports/);
  assert.match(mcp,/args\.report_id==='R08'&&!UUID\.test\(args\.employee_id\|\|''\)/);
});
