import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import test from 'node:test';

const migration=readFileSync(new URL('../supabase/migrations/20261127132844_govern_tamat_funding_and_discrepancy_writes.sql',import.meta.url),'utf8');
const compatibility=readFileSync(new URL('../supabase/migrations/20261127133204_govern_tamat_funding_row_version_compatibility.sql',import.meta.url),'utf8');
const api=readFileSync(new URL('../api/mcp.js',import.meta.url),'utf8');

test('TAMAT facts and discrepancies are exposed only through the governed workflow',()=>{
  for(const entity of ['government_funding_records','child_discrepancies']){
    assert.match(migration,new RegExp(`'${entity}'`));
  }
  for(const tool of ['preview_operational_changes','request_operational_approval','commit_operational_changes','get_operational_record']){
    assert.match(api,new RegExp(`name:'${tool}'`));
  }
  assert.match(migration,/approval_required',true/);
  assert.match(migration,/revoke all on public\.government_funding_records, public\.child_discrepancies/);
});

test('TAMAT updates preserve optimistic concurrency and previous-value audit evidence',()=>{
  assert.match(migration,/add column if not exists row_version integer not null default 1/);
  assert.match(compatibility,/alter table public\.government_funding_records/);
  assert.match(compatibility,/add column if not exists row_version integer not null default 1/);
  assert.match(migration,/track120_bump_row_version/);
  assert.match(migration,/expected_row_version',found->'row_version'/);
  assert.match(migration,/'_matched_record',found/);
  assert.match(migration,/FAIL_CLOSED_OR_EXPLICIT_RECORD_ID_WITH_ROW_VERSION/);
  assert.match(migration,/AMBIGUOUS_STABLE_IDENTIFIERS/);
});

test('funding amount cannot diverge from the authoritative preserved source field',()=>{
  assert.match(migration,/original_values,0,numeric_values,ministry_with_refund,value/);
  assert.match(migration,/proposed is distinct from authoritative/);
  assert.match(migration,/amount must equal source_payload original ministry_with_refund value/);
});

test('catalog declares create update and governed daycare and report reassignment',()=>{
  for(const capability of [
    'supports_create','supports_update','supports_daycare_reassignment',
    'supports_report_reassignment','lineage_preserved','audit_required'
  ]) assert.match(migration,new RegExp(`'${capability}'`));
  assert.match(migration,/'government_funding_report_id'/);
  assert.match(migration,/'daycare_id'/);
  assert.match(migration,/'source_payload'/);
});

test('migration contains no TAMAT business-row mutation statements',()=>{
  assert.doesNotMatch(migration,/\b(delete|truncate)\s+(from\s+)?public\.(government_funding_records|child_discrepancies)/i);
  assert.doesNotMatch(migration,/\bupdate\s+public\.(government_funding_records|child_discrepancies)\b/i);
  assert.doesNotMatch(migration,/\binsert\s+into\s+public\.(government_funding_records|child_discrepancies)\b/i);
});
