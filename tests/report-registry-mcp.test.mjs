import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
const handler = (await import('../api/mcp.js')).default;
const operationalHandler = (await import('../api/mcp-operational-workspace-runtime.js')).default;

const source = readFileSync(resolve('api/mcp.js'), 'utf8');

function responseCollector(){const headers={};return {headers,statusCode:200,body:null,setHeader(k,v){headers[k]=v;},status(code){this.statusCode=code;return this;},end(body){this.body=body;}};}
function upstream(value,status=200){const result={ok:status>=200&&status<300,status,json:async()=>value};result.clone=()=>result;return result;}
async function invoke(body,roles){
  const originalFetch=globalThis.fetch; const calls=[];
  globalThis.fetch=async url=>{calls.push(String(url));if(String(url).endsWith('/auth/v1/user'))return upstream({id:'00000000-0000-4000-8000-000000000001',email:'test@example.test'});if(String(url).includes('/rpc/portal_my_access'))return upstream({profile:{is_active:true}});if(String(url).includes('/rpc/portal_my_authorization'))return upstream({active:true,roles});if(String(url).includes('/rpc/portal_mcp_list_reports'))return upstream({registry:'REPORT_REGISTRY',version:'1.0.0',reports:Array.from({length:5},(_,i)=>({report_id:`R0${i+1}`}))});return upstream({});};
  try{const res=responseCollector();await handler({method:'POST',url:'/api/mcp',headers:{authorization:'Bearer test-token'},body},res);return {body:JSON.parse(res.body),calls};}finally{globalThis.fetch=originalFetch;}
}

async function invokeOperational(body,roles){
  const originalFetch=globalThis.fetch; const menu={registry:'REPORT_REGISTRY',version:'1.0.0',reports:Array.from({length:5},(_,i)=>({report_id:`R0${i+1}`}))};
  globalThis.fetch=async url=>{if(String(url).endsWith('/auth/v1/user'))return upstream({id:'00000000-0000-4000-8000-000000000001',email:'test@example.test'});if(String(url).includes('/rpc/portal_my_authorization'))return upstream({active:true,roles});if(String(url).includes('/rpc/portal_mcp_list_reports'))return upstream(menu);return upstream({});};
  try{const res=responseCollector();await operationalHandler({method:'POST',url:'/api/mcp',headers:{authorization:'Bearer test-token'},body},res);return JSON.parse(res.body);}finally{globalThis.fetch=originalFetch;}
}

test('MCP exposes Director-only read-only list_reports with explicit Hebrew and English discovery terms', () => {
  assert.match(source, /name:'list_reports'/);
  assert.match(source, /תפריט דוחות/);
  assert.match(source, /רשימת דוחות/);
  assert.match(source, /Report menu/);
  assert.match(source, /'list_reports'/);
});

test('migration defines one versioned registry, five reports, future authorization dimensions, and read-only RPCs', () => {
  const migration = readFileSync(resolve('supabase/migrations/20261207100000_report_registry_v1.sql'), 'utf8');
  for (const value of ['report_registry_revisions','report_registry_entries','REPORT_REGISTRY','1.0.0','R01','R02','R03','R04','R05','report_level','role_level','daycare_scope','detail_level','portal_mcp_list_reports','portal_mcp_resolve_report']) assert.match(migration, new RegExp(value));
  assert.match(migration, /portal_my_authorization\(\)->'roles'/);
  assert.match(migration, /revoke all on function public\.portal_mcp_list_reports/);
});

test('list_reports is one authenticated Director MCP call with no financial RPC', async () => {
  const {body,calls}=await invoke({jsonrpc:'2.0',id:1,method:'tools/call',params:{name:'list_reports',arguments:{}}}, ['DIRECTOR']);
  assert.equal(body.result.isError, false);
  assert.equal(body.result.structuredContent.registry, 'REPORT_REGISTRY');
  assert.equal(body.result.structuredContent.reports.length, 5);
  assert.equal(calls.filter(url => url.includes('/rpc/')).length, 3);
  assert.equal(calls.some(url => /monthly|tuition|financial|expense|budget/i.test(url)), false);
});

test('manager and direct unauthorized report calls are denied server-side', async () => {
  const listed=await invoke({jsonrpc:'2.0',id:2,method:'tools/list'}, ['MANAGER']);
  assert.equal(listed.body.result.tools.some(tool => tool.name === 'list_reports'), false);
  const called=await invoke({jsonrpc:'2.0',id:3,method:'tools/call',params:{name:'list_reports',arguments:{}}}, ['MANAGER']);
  assert.equal(called.body.error.code, -32602);
  const report=await invoke({jsonrpc:'2.0',id:4,method:'tools/call',params:{name:'get_monthly_budget_report',arguments:{from_month:'2026-01-01',to_month:'2026-01-01'}}}, ['MANAGER']);
  assert.equal(report.body.error.code, -32602);
});

test('Director report execution performs registry route validation before the canonical report RPC', async () => {
  const originalFetch=globalThis.fetch; const calls=[];
  globalThis.fetch=async (url,options={})=>{calls.push({url:String(url),body:options.body||null});if(String(url).endsWith('/auth/v1/user'))return upstream({id:'00000000-0000-4000-8000-000000000001',email:'director@example.test'});if(String(url).includes('/rpc/portal_my_access'))return upstream({profile:{is_active:true}});if(String(url).includes('/rpc/portal_my_authorization'))return upstream({active:true,roles:['DIRECTOR']});if(String(url).includes('portal_mcp_resolve_report'))return upstream({authorized:true});return upstream({ok:true});};
  try{const res=responseCollector();await handler({method:'POST',url:'/api/mcp',headers:{authorization:'Bearer test-token'},body:{jsonrpc:'2.0',id:5,method:'tools/call',params:{name:'get_monthly_financial_report',arguments:{from_month:'2026-01-01',to_month:'2026-01-01',report_type:'profit_loss'}}}},res);const body=JSON.parse(res.body);assert.equal(body.result.isError,false);assert.ok(calls.find(call=>call.url.includes('portal_mcp_resolve_report')));assert.ok(calls.find(call=>call.url.includes('portal_mcp_monthly_financial_report')));}finally{globalThis.fetch=originalFetch;}
});

test('active Preview MCP catalog exposes list_reports and returns the five registry reports', async () => {
  const listed=await invokeOperational({jsonrpc:'2.0',id:6,method:'tools/list'}, ['DIRECTOR']);
  assert.ok(listed.result.tools.some(tool=>tool.name==='list_reports'));
  const called=await invokeOperational({jsonrpc:'2.0',id:7,method:'tools/call',params:{name:'list_reports',arguments:{}}}, ['DIRECTOR']);
  assert.equal(called.result.isError,false);
  assert.deepEqual(called.result.structuredContent.reports.map(report=>report.report_id),['R01','R02','R03','R04','R05']);
  const manager=await invokeOperational({jsonrpc:'2.0',id:8,method:'tools/list'}, ['MANAGER']);
  assert.equal(manager.result.tools.some(tool=>tool.name==='list_reports'),false);
});
