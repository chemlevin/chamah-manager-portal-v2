import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

const migrationUrl = new URL(
  '../supabase/migrations/20261203141805_governed_bank_transaction_context_resolution.sql',
  import.meta.url,
);

test('bank transaction contexts are governed update-only records', async () => {
  const sql = await readFile(migrationUrl, 'utf8');

  assert.match(sql, /'entity','bank_transaction_contexts'/);
  assert.match(sql, /'supports_create',false/);
  assert.match(sql, /'supports_update',true/);
  assert.match(sql, /'approval_required',true/);
  assert.match(sql, /'classification_status'.*'allocation_unit_id'.*'daycare_id'/s);
  assert.match(sql, /'budget_category_id'.*'budget_month'.*'movement_type'/s);
  assert.match(sql, /'allocation_amount'.*'source_classification'.*'affects_budget'/s);
});

test('information-only resolutions cannot create or retain budget impact', async () => {
  const sql = await readFile(migrationUrl, 'utf8');

  assert.match(sql, /add column if not exists affects_budget boolean not null default true/);
  assert.match(sql, /Information-only resolutions cannot retain budget allocation dimensions/);
  assert.match(sql, /Information-only resolution conflicts with an existing bank allocation/);
  assert.doesNotMatch(sql, /insert\s+into\s+public\.bank_allocations/i);
  assert.match(sql, /row_version=c\.row_version\+1/);
  assert.match(sql, /source_classification=c\.source_classification\s*\|\|/);
});
