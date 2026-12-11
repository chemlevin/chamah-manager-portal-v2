import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';

const sql=fs.readFileSync(new URL('../supabase/migrations/20261202180422_governed_bank_import_end_to_end.sql',import.meta.url),'utf8');
const mcp=fs.readFileSync(new URL('../api/mcp.js',import.meta.url),'utf8');

test('Preview dry-runs the exact Commit apply path and rolls every mutation back',()=>{
  assert.match(sql,/portal_mcp_assert_exact_commit_constraints/);
  assert.match(sql,/perform private\.portal_mcp_apply_operational_row_v2\(r\)/);
  assert.match(sql,/errcode='ZX001'/);
  assert.match(sql,/when sqlstate 'ZX001' then null/);
  assert.match(sql,/commit_constraints_validated/);
});

test('operational import status catalog is derived from the live check constraint',()=>{
  assert.match(sql,/operational_import_runs_status_check/);
  assert.match(sql,/pg_get_constraintdef\(con\.oid,true\)/);
  assert.match(sql,/allowed_values/);
  assert.match(sql,/VERIFIED/);
  assert.match(sql,/SUPERSEDED/);
});

test('governed source registration preserves file and row lineage and returns batch identity',()=>{
  for(const field of ['source_file_name','source_file_sha256','source_sheet_name','reporting_month','source_fingerprint','original_row','payload']){
    assert.match(sql,new RegExp(field));
    assert.match(mcp,new RegExp(field));
  }
  assert.match(sql,/insert into public\.import_batches/);
  assert.match(sql,/insert into public\.canonical_source_batches/);
  assert.match(sql,/insert into public\.canonical_source_rows/);
  assert.match(sql,/import_batch_id/);
  assert.match(sql,/on conflict\(import_batch_id\)/);
  assert.match(mcp,/preview_bank_source_registration/);
});

test('bank allocation input resolves stable source identity before Commit',()=>{
  assert.match(sql,/bank_transaction_source_fingerprint/);
  assert.match(sql,/bank_transaction_bank_account_id/);
  assert.match(sql,/BANK_TRANSACTION_SOURCE_NOT_FOUND/);
  assert.match(sql,/AMBIGUOUS_BANK_TRANSACTION_SOURCE/);
  assert.match(sql,/budget_category_id/);
  assert.match(sql,/budget_month/);
});

test('bank source registration remains Preview-only at the MCP boundary',()=>{
  const start=mcp.indexOf("{name:'preview_bank_source_registration'");
  const end=mcp.indexOf("{name:'request_operational_approval'",start);
  assert.ok(start>=0&&end>start);
  const tool=mcp.slice(start,end);
  assert.match(tool,/Preview idempotent registration/);
  assert.match(mcp,/request_operational_approval/);
  assert.match(mcp,/commit_operational_changes/);
});
