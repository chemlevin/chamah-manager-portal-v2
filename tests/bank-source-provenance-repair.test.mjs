import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';

const migration = fs.readFileSync(
  new URL('../supabase/migrations/20261203033049_bank_source_provenance_repair.sql', import.meta.url),
  'utf8',
);

test('governed source re-registration refreshes complete provenance', () => {
  assert.match(migration, /create or replace function private\.portal_mcp_apply_bank_source_file/);
  assert.match(migration, /on conflict\(source_batch_id,row_fingerprint\) do update set/);
  for (const field of [
    'source_sheet',
    'source_row_number',
    'source_record_id',
    'original_payload',
    'resolution_status',
    'source_system',
    'source_file',
    'reporting_month',
  ]) {
    assert.match(migration, new RegExp(`${field}=excluded\\.${field}`));
  }
});

test('source repair remains bound to deterministic file and row identities', () => {
  assert.match(migration, /private\.portal_bank_source_import_batch_id\(sha\)/);
  assert.match(migration, /private\.portal_bank_source_row_id\(sha,sheet_name,/);
  assert.match(migration, /metadata->>'full_file_sha256'=sha/);
  assert.match(migration, /source_file_fingerprint=excluded\.source_file_fingerprint/);
  assert.match(migration, /source_batch_id=excluded\.source_batch_id/);
  assert.match(migration, /row_fingerprint=excluded\.row_fingerprint/);
});

test('repair function is not directly executable by API roles', () => {
  assert.match(
    migration,
    /revoke all on function private\.portal_mcp_apply_bank_source_file\(jsonb\)[\s\S]*from public,anon,authenticated/,
  );
});
