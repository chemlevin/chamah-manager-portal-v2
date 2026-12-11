import assert from 'node:assert/strict';
import fs from 'node:fs';
import test from 'node:test';

const migration = fs.readFileSync(
  new URL('../supabase/migrations/20261203134142_governed_bank_allocation_movement_type_persistence.sql', import.meta.url),
  'utf8',
);

test('governed bank allocation updates persist every accepted classification field', () => {
  assert.match(migration, /document_url=case when v\?'document_url'/);
  assert.match(migration, /movement_type=case when v\?'movement_type'/);
  assert.match(migration, /where t\.bank_allocation_id=rid and t\.row_version=expected/);
});

test('governed Commit validates the persisted classification read-back', () => {
  assert.match(migration, /movement_type did not persist/);
  assert.match(migration, /document_url did not persist/);
  assert.match(migration, /returning to_jsonb\(t\.\*\) into result/);
});

test('migration changes the write contract without directly rewriting business rows', () => {
  assert.doesNotMatch(migration, /update public\.bank_allocations\s+set\s+movement_type\s*=\s*'EXPENSE'/i);
  assert.doesNotMatch(migration, /delete\s+from\s+public\.bank_allocations/i);
});
