import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';

const sql=readFileSync(new URL('../supabase/migrations/20261129115553_employee_source_personal_details.sql',import.meta.url),'utf8');

test('source-backed personal details are additive and provenance-linked',()=>{
  for(const field of ['address_full','spouse_national_id','spouse_first_name','bank_code','bank_account_number','source_last_batch_id','source_last_row']) assert.match(sql,new RegExp(field));
  assert.match(sql,/references public\.mcp_ingestion_batches/);
  assert.match(sql,/portal_mcp_apply_operational_row_before_independent_employee_roles_v1/);
});

test('employee identifiers are not rewritten by enrichment',()=>{
  const update=sql.slice(sql.indexOf('update public.employees'));
  assert.doesNotMatch(update,/employee_code\s*=/);
  assert.doesNotMatch(update,/(?:^|\n)\s*national_id\s*=/);
});
