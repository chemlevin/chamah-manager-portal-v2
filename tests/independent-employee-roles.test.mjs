import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';

const sql=readFileSync(new URL('../supabase/migrations/20261129115053_independent_employee_roles_and_unit_assignments.sql',import.meta.url),'utf8');

test('employee roles are historical and independent of daycare assignments',()=>{
  assert.match(sql,/create table if not exists public\.employee_roles/);
  assert.match(sql,/alter table public\.employee_assignments alter column role_id drop not null/);
  assert.match(sql,/unique\(employment_id,role_code,effective_from\)/);
  assert.match(sql,/'employee_roles'/);
});

test('office and maintenance are non-daycare role markers',()=>{
  assert.match(sql,/ADMINISTRATION','MAINTENANCE/);
  assert.match(sql,/new\.daycare_relevant:=false/);
});

test('governed matching and commit preserve optimistic concurrency',()=>{
  assert.match(sql,/portal_mcp_match_operational_row/);
  assert.match(sql,/portal_mcp_apply_operational_row/);
  assert.match(sql,/row_version=expected/);
  assert.match(sql,/source_batch_id/);
  assert.match(sql,/source_row/);
});
