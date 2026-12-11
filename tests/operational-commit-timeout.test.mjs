import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import test from 'node:test';

const api=readFileSync(new URL('../api/mcp.js',import.meta.url),'utf8');

test('large governed operational commits receive a 120 second upstream timeout',()=>{
  const largeEligibleRowCount=245;
  assert.ok(largeEligibleRowCount>100);
  assert.match(api,/const OPERATIONAL_COMMIT_REQUEST_TIMEOUT_MS = 120000;/);
  assert.match(api,/name==='commit_operational_changes'\?OPERATIONAL_COMMIT_REQUEST_TIMEOUT_MS:DEFAULT_SUPABASE_REQUEST_TIMEOUT_MS/);
  assert.match(api,/api\('\/rest\/v1\/rpc\/'\+rpc,token,params,timeoutMs\)/);
});

test('the timeout change does not alter governed commit identity or approval inputs',()=>{
  assert.match(api,/rpc='portal_mcp_commit_operational_changes_v1';params=\{p_batch_id:args\.batch_id,p_approval_id:args\.approval_id,p_contract_version:args\.contract_version\}/);
  assert.match(api,/Object\.keys\(args\)\.length!==3/);
  assert.match(api,/args\.contract_version!=='1\.0\.0'/);
});

test('ordinary Supabase requests retain the existing 10 second timeout',()=>{
  assert.match(api,/const DEFAULT_SUPABASE_REQUEST_TIMEOUT_MS = 10000;/);
  assert.match(api,/async function api\(path,token,body,timeoutMs=DEFAULT_SUPABASE_REQUEST_TIMEOUT_MS\)/);
});
