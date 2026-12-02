import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';

const sql=fs.readFileSync(
  'supabase/migrations/20261202090000_track137_operational_preview_concurrency_repair.sql',
  'utf8');

test('TRACK137 rejects stale explicit records during Preview for every entity',()=>{
  assert.match(sql,/if rid is not null then/);
  assert.match(sql,/private\.portal_mcp_get_record_json\(e,rid\)/);
  assert.match(sql,/EXPECTED_ROW_VERSION_REQUIRED/);
  assert.match(sql,/STALE_ROW_VERSION/);
  assert.match(sql,/return p_row \|\| jsonb_build_object\('_matched_record',found\)/);
});

test('TRACK137 preserves child identity and payroll normalization',()=>{
  assert.match(sql,/if e = 'children' then/);
  assert.match(sql,/NATIONAL_ID_SOURCE_CONFLICT/);
  assert.match(sql,/SOURCE_ROW_NATIONAL_ID_CONFLICT/);
  assert.match(sql,/if e = 'payroll_records' then/);
  assert.match(sql,/EMPLOYEE_CODE_NOT_FOUND/);
  assert.match(sql,/employment_link_status','NOT_AVAILABLE'/);
});

test('TRACK137 keeps the private matcher inaccessible to API roles',()=>{
  assert.match(sql,/revoke all on function private\.portal_mcp_match_operational_row_v2\(jsonb\)[\s\S]*from public, anon, authenticated/);
});
