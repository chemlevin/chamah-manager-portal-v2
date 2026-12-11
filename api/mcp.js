'use strict';

const crypto=require('node:crypto');
const zlib=require('node:zlib');
const {assertRuntimeConsistency,configuredOrigin}=require('./runtime-consistency');

// Director-only MCP Streamable HTTP endpoint. Every operation uses the caller's
// Supabase token; no privileged key, generic table access, or cross-user cache.
const RUNTIME=assertRuntimeConsistency();
const SUPABASE_URL = RUNTIME.supabaseUrl;
const API_KEY = process.env.CHAMAH_SUPABASE_PUBLISHABLE_KEY;
const MCP_ORIGIN = configuredOrigin();
const AUTH_SERVER = RUNTIME.issuer;
const PROTOCOL_VERSION = '2025-03-26';
const SERVER_VERSION = '1.15.0';
const CONTRACT_VERSION = '1.0.0';
const MAX_OPERATIONAL_BATCH_PAGE_RESPONSE_BYTES = 300000;
const DEFAULT_SUPABASE_REQUEST_TIMEOUT_MS = 10000;
const OPERATIONAL_COMMIT_REQUEST_TIMEOUT_MS = 120000;
const BASE_TOOLS = [
  {name:'get_profile',description:'Return the authenticated profile and non-sensitive server-resolved role classification represented by this connection',inputSchema:{type:'object',properties:{},additionalProperties:false},outputSchema:{type:'object',properties:{id:{type:'string'},name:{type:'string'},email:{type:'string'},nickname:{type:'string'},role_classification:{type:'string',enum:['DIRECTOR','MANAGER']}},required:['id','role_classification'],additionalProperties:false},_meta:{'openai/profile':true}},
  {name:'list_reports',description:'Read the canonical REPORT_REGISTRY report menu ("תפריט דוחות", "דוחות", "רשימת דוחות", "Report menu"). Returns only existing reports, their stable IDs, aliases, designated tools, fixed parameters, supported modes, mandatory protocol, presentation/interpretation rules, authorization policy, and lifecycle status. No financial queries.',inputSchema:{type:'object',properties:{},additionalProperties:false}},
  {name:'get_bank_report_preparation_policy',description:'Read the active Director-only BANK_REPORT/PREPARATION policy. This tool does not approve or commit changes.',inputSchema:{type:'object',properties:{},additionalProperties:false}},
  {name:'propose_supplier_bank_detail',description:'Propose an idempotent supplier bank-account change',inputSchema:{type:'object',properties:{supplier_id:{type:'string'},bank_detail:{type:'object'},idempotency_key:{type:'string'}},required:['supplier_id','bank_detail','idempotency_key'],additionalProperties:false}},
  {name:'request_supplier_bank_verification_approval',description:'Approve an exact supplier bank verification decision',inputSchema:{type:'object',properties:{supplier_bank_detail_id:{type:'string'},decision:{type:'string',enum:['VERIFIED','REJECTED']},expected_row_version:{type:'integer'},note:{type:'string'},reason:{type:'string'}},required:['supplier_bank_detail_id','decision','expected_row_version','note','reason'],additionalProperties:false}},
  {name:'verify_supplier_bank_detail',description:'Execute an approved supplier bank verification decision',inputSchema:{type:'object',properties:{supplier_bank_detail_id:{type:'string'},decision:{type:'string',enum:['VERIFIED','REJECTED']},expected_row_version:{type:'integer'},approval_id:{type:'string'},note:{type:'string'}},required:['supplier_bank_detail_id','decision','expected_row_version','approval_id','note'],additionalProperties:false}},
  {name:'record_payment_execution',description:'Record immutable execution evidence separately from payment approval',inputSchema:{type:'object',properties:{execution:{type:'object'}},required:['execution'],additionalProperties:false}},
  {name:'search_bank_reconciliation',description:'Search payment execution and bank reconciliation balances',inputSchema:{type:'object',properties:{status:{type:'string'},limit:{type:'integer'},offset:{type:'integer'}},additionalProperties:false}},
  {name:'confirm_bank_reconciliation',description:'Confirm one or many partial bank reconciliation allocations atomically',inputSchema:{type:'object',properties:{matches:{type:'array',minItems:1,maxItems:100,items:{type:'object'}},idempotency_key:{type:'string'},note:{type:'string'}},required:['matches','idempotency_key'],additionalProperties:false}},
  {name:'enqueue_bank_statement_import',description:'Queue a periodic bank statement import for asynchronous processing',inputSchema:{type:'object',properties:{statement:{type:'object'},idempotency_key:{type:'string'}},required:['statement','idempotency_key'],additionalProperties:false}},
  {name:'enqueue_reconciliation_suggestions',description:'Queue suggestion-only automatic matching',inputSchema:{type:'object',properties:{criteria:{type:'object'},idempotency_key:{type:'string'}},required:['criteria','idempotency_key'],additionalProperties:false}},
  {name:'get_financial_job',description:'Read asynchronous financial job status and result',inputSchema:{type:'object',properties:{job_id:{type:'string'}},required:['job_id'],additionalProperties:false}},
  {name:'search_suppliers',description:'Search canonical suppliers',inputSchema:{type:'object',properties:{search:{type:'string'},limit:{type:'integer'},offset:{type:'integer'}},additionalProperties:false}},
  {name:'find_supplier_duplicates',description:'Detect supplier duplicates',inputSchema:{type:'object',properties:{supplier:{type:'object'}},required:['supplier'],additionalProperties:false}},
  {name:'create_supplier',description:'Create a canonical supplier',inputSchema:{type:'object',properties:{supplier:{type:'object'}},required:['supplier'],additionalProperties:false}},
  {name:'update_supplier',description:'Update a supplier with optimistic concurrency',inputSchema:{type:'object',properties:{supplier_id:{type:'string'},expected_row_version:{type:'integer'},patch:{type:'object'}},required:['supplier_id','expected_row_version','patch'],additionalProperties:false}},
  {name:'import_suppliers',description:'Import up to 100 suppliers',inputSchema:{type:'object',properties:{rows:{type:'array',minItems:1,maxItems:100,items:{type:'object'}},source_name:{type:'string'}},required:['rows'],additionalProperties:false}},
  {name:'search_payment_requests',description:'Search canonical payment requests',inputSchema:{type:'object',properties:{search:{type:'string'},status:{type:'string'},limit:{type:'integer'},offset:{type:'integer'}},additionalProperties:false}},
  {name:'create_payment_request',description:'Create an idempotent draft payment request',inputSchema:{type:'object',properties:{request:{type:'object'}},required:['request'],additionalProperties:false}},
  {name:'update_payment_request',description:'Update an editable draft',inputSchema:{type:'object',properties:{payment_request_id:{type:'string'},expected_row_version:{type:'integer'},patch:{type:'object'}},required:['payment_request_id','expected_row_version','patch'],additionalProperties:false}},
  {name:'import_payment_requests',description:'Import up to 100 payment drafts',inputSchema:{type:'object',properties:{rows:{type:'array',minItems:1,maxItems:100,items:{type:'object'}},source_name:{type:'string'}},required:['rows'],additionalProperties:false}},
  {name:'upload_payment_document',description:'Idempotently upload a private invoice or payment attachment',inputSchema:{type:'object',properties:{payment_request_id:{type:'string'},document_type:{type:'string'},filename:{type:'string'},content_type:{type:'string'},base64:{type:'string'},idempotency_key:{type:'string'}},required:['payment_request_id','document_type','filename','content_type','base64','idempotency_key'],additionalProperties:false}},
  {name:'request_payment_transition_approval',description:'Approve an exact sensitive payment transition',inputSchema:{type:'object',properties:{payment_request_id:{type:'string'},target_status:{type:'string'},expected_row_version:{type:'integer'},detail:{type:'object'},reason:{type:'string'}},required:['payment_request_id','target_status','expected_row_version','detail','reason'],additionalProperties:false}},
  {name:'transition_payment_request',description:'Execute a payment lifecycle transition',inputSchema:{type:'object',properties:{payment_request_id:{type:'string'},target_status:{type:'string'},expected_row_version:{type:'integer'},approval_id:{type:['string','null']},detail:{type:'object'}},required:['payment_request_id','target_status','expected_row_version','detail'],additionalProperties:false}},
  {name:'analyze_suppliers_payments',description:'Analyze supplier and payment quality',inputSchema:{type:'object',properties:{},additionalProperties:false}},
  {name:'list_policies',description:'List published organizational policies visible to the authenticated user',inputSchema:{type:'object',properties:{search:{type:'string',maxLength:120}},additionalProperties:false}},
  {name:'read_policy',description:'Read the published version of an authorized policy (never drafts)',inputSchema:{type:'object',properties:{document_id:{type:'string',format:'uuid'}},required:['document_id'],additionalProperties:false}},
  {name:'list_calculation_rules',description:'List governed rule versions with truthful stored, applicable, implemented and enforced status',inputSchema:{type:'object',properties:{rule_type:{type:'string'},lifecycle_status:{type:'string'}},additionalProperties:false}},
  {name:'get_budget_actuals',description:'Resolve canonical multi-source budget actual expenses, payments, and separate Rule 42 analytical allocations without double counting',inputSchema:{type:'object',properties:{from_month:{type:'string',format:'date'},to_month:{type:'string',format:'date'}},required:['from_month','to_month'],additionalProperties:false}},
  {name:'get_monthly_expense_report',description:'Report annual budget, managerial monthly recognized expense, actual bank payment, and analytical payroll allocations as distinct non-double-counted measures',inputSchema:{type:'object',properties:{mode:{type:'string',enum:['summary','detailed','audit'],description:'Summary by default; detailed includes extra operational detail; audit includes complete provenance'},from_month:{type:'string',format:'date'},to_month:{type:'string',format:'date'},allocation_unit_id:{type:['string','null'],format:'uuid'}},required:['from_month','to_month'],additionalProperties:false}},
  {name:'get_monthly_financial_report',description:'Director-only live monthly profit and loss or managerial cashflow versus the existing budget. Summary by default: monthly unit totals, income sources, completeness and reconciliation. Detailed includes every expense category; audit includes full origin and quality detail. Same canonical expense/plan providers; no bank income duplication.',inputSchema:{type:'object',properties:{mode:{type:'string',enum:['summary','detailed','audit'],description:'Default summary; detailed for all expense categories; audit for original economic/payment months and full evidence'},from_month:{type:'string',format:'date'},to_month:{type:'string',format:'date'},allocation_unit_id:{type:['string','null'],format:'uuid'},report_type:{type:'string',enum:['profit_loss','cashflow']}},required:['from_month','to_month','report_type'],additionalProperties:false}},
  {name:'get_monthly_budget_report',description:'Read planned daycare budget by month and unit: classroom occupancy and tariffs, staffing standards, base and holiday payroll, approved annual staffing, planned expenses and period totals; excludes actuals and cashflow',inputSchema:{type:'object',properties:{mode:{type:'string',enum:['summary','detailed','audit'],description:'Summary by default; detailed includes extra operational detail; audit includes complete provenance'},from_month:{type:'string',format:'date'},to_month:{type:'string',format:'date'},allocation_unit_id:{type:['string','null'],format:'uuid'}},required:['from_month','to_month'],additionalProperties:false}},
  {name:'get_financial_forecast_report',description:'Director-only preliminary R09 reserve/cashflow and R10 annual profitability forecast. Returns known components, explicit missing data and assumptions; never treat partial forecasts as confirmed available cash or final profit.',inputSchema:{type:'object',properties:{report_id:{type:'string',enum:['R09','R10']},school_year:{type:'string',pattern:'^(SY-)?[0-9]{4}-[0-9]{4}description:'Run the shared canonical R06/R07/R08 workforce provider for staffing, calendar, hours, payroll, employee and reconciliation reporting. Payroll hours are not verified attendance and budget rates are not actual hourly cost.',inputSchema:{type:'object',properties:{report_id:{type:'string',enum:['R06','R07','R08']},from_month:{type:'string',format:'date'},to_month:{type:'string',format:'date'},daycare_ids:{type:'array',maxItems:100,items:{type:'string',format:'uuid'}},employee_id:{type:['string','null'],format:'uuid'},mode:{type:'string',enum:['summary','detailed','audit']}},required:['report_id','from_month','to_month'],additionalProperties:false}},
  {name:'preview_employee_budget_allocation',description:'Stage and preview an effective-dated recurring employee employer-cost allocation with provenance and an immutable digest; creates no canonical allocation',inputSchema:{type:'object',properties:{employee_id:{type:'string',format:'uuid'},allocation_unit_id:{type:'string',format:'uuid'},budget_category_id:{type:'string',format:'uuid'},allocation_percent:{type:'number',exclusiveMinimum:0,maximum:100},effective_from:{type:'string',format:'date'},effective_to:{type:['string','null'],format:'date'},source_provenance:{type:'object'},idempotency_key:{type:'string',minLength:8,maxLength:200}},required:['employee_id','allocation_unit_id','budget_category_id','allocation_percent','effective_from','source_provenance','idempotency_key'],additionalProperties:false}},
  {name:'request_employee_budget_allocation_approval',description:'Create Director approval bound to the exact unchanged employee-allocation Preview digest',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['batch_id','reason'],additionalProperties:false}},
  {name:'commit_employee_budget_allocation',description:'Atomically commit an approved employee allocation with optimistic concurrency and audit evidence',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},approval_id:{type:'string',format:'uuid'},expected_row_version:{type:'integer',minimum:1}},required:['batch_id','approval_id','expected_row_version'],additionalProperties:false}},
  {name:'get_employee_budget_allocation_batch',description:'Read back the exact employee-allocation Preview, approval, committed allocation, digest, provenance, and audit-bound identifiers',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'}},required:['batch_id'],additionalProperties:false}},
  {name:'preview_department_expense_policies',description:'Stage configurable effective-dated department expense-attribution policies and reconcile affected canonical expenses without changing them',inputSchema:{type:'object',properties:{policies:{type:'array',minItems:1,maxItems:100,items:{type:'object',properties:{allocation_unit_id:{type:'string',format:'uuid'},source_type_code:{type:['string','null']},expense_treatment:{type:'string',enum:['INTENTIONALLY_NON_BUDGETED']},effective_from:{type:['string','null'],format:'date'},effective_to:{type:['string','null'],format:'date'},notes:{type:['string','null']}},required:['allocation_unit_id','expense_treatment'],additionalProperties:false}},source_provenance:{type:'object'},idempotency_key:{type:'string',minLength:8,maxLength:200}},required:['policies','source_provenance','idempotency_key'],additionalProperties:false}},
  {name:'request_department_expense_policy_approval',description:'Create Director approval bound to the exact unchanged department-policy Preview digest',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['batch_id','reason'],additionalProperties:false}},
  {name:'commit_department_expense_policies',description:'Atomically commit approved department expense-attribution policies with optimistic concurrency and audit evidence',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},approval_id:{type:'string',format:'uuid'},expected_row_version:{type:'integer',minimum:1}},required:['batch_id','approval_id','expected_row_version'],additionalProperties:false}},
  {name:'get_department_expense_policy_batch',description:'Read back the exact department-policy Preview, approval, committed policies, digest, provenance, and audit-bound identifiers',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'}},required:['batch_id'],additionalProperties:false}},
  {name:'read_calculation_rule',description:'Read the complete immutable version chain for one stable rule key, including relationships, structured diffs and Preview/Approval/Commit references',inputSchema:{type:'object',properties:{rule_key:{type:'string',format:'uuid'},version:{type:'integer',minimum:1}},required:['rule_key'],additionalProperties:false}},
  {name:'preview_calculation_rule',description:'Validate and preview a new immutable rule or an amendment with reason, summary and server-computed structured diff; no rule is committed',inputSchema:{type:'object',properties:{payload:{type:'object'},idempotency_key:{type:'string',minLength:8,maxLength:160}},required:['payload','idempotency_key'],additionalProperties:false}},
  {name:'request_calculation_rule_approval',description:'Create Director approval bound to the exact unchanged rule Preview digest and expected version',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['batch_id','reason'],additionalProperties:false}},
  {name:'commit_calculation_rule',description:'Atomically commit an approved immutable rule version under the same rule_key and rule number, preserving the prior version and unchanged applicability',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},approval_id:{type:'string',format:'uuid'},expected_batch_version:{type:'integer',minimum:1}},required:['batch_id','approval_id','expected_batch_version'],additionalProperties:false}},
  {name:'get_calculation_rule_batch',description:'Read the exact rule Preview, approval, commit, applicability and read-back evidence',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'}},required:['batch_id'],additionalProperties:false}},
  {name:'preview_rule_applicability',description:'Preview a separately versioned applicability scope, including a zero-condition network-wide scope',inputSchema:{type:'object',properties:{payload:{type:'object'},idempotency_key:{type:'string',minLength:8,maxLength:160}},required:['payload','idempotency_key'],additionalProperties:false}},
  {name:'request_rule_applicability_approval',description:'Approve the exact applicability Preview digest and expected versions',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['batch_id','reason'],additionalProperties:false}},
  {name:'commit_rule_applicability',description:'Atomically activate the separately approved applicability version',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},approval_id:{type:'string',format:'uuid'},expected_batch_version:{type:'integer',minimum:1}},required:['batch_id','approval_id','expected_batch_version'],additionalProperties:false}},
  {name:'preview_rule_override',description:'Preview a one-result Director adjustment preserving original output and exact runtime scope',inputSchema:{type:'object',properties:{payload:{type:'object'},idempotency_key:{type:'string',minLength:8,maxLength:160}},required:['payload','idempotency_key'],additionalProperties:false}},
  {name:'request_rule_override_approval',description:'Approve an exact justified override digest',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['batch_id','reason'],additionalProperties:false}},
  {name:'commit_rule_override',description:'Commit an approved override for exactly one unchanged calculation result',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},approval_id:{type:'string',format:'uuid'},expected_batch_version:{type:'integer',minimum:1}},required:['batch_id','approval_id','expected_batch_version'],additionalProperties:false}},
  {name:'read_calculation_result',description:'Read original, adjusted and final output with exact rule, applicability, input and evidence references',inputSchema:{type:'object',properties:{calculation_result_id:{type:'string',format:'uuid'}},required:['calculation_result_id'],additionalProperties:false}},
  {name:'resolve_calculation_rule',description:'Resolve one approved rule for an effective date and canonical runtime context; fail closed on missing, ambiguous or unsupported rules',inputSchema:{type:'object',properties:{rule_type:{type:'string'},effective_date:{type:'string',format:'date'},runtime_context:{type:'object'}},required:['rule_type','effective_date','runtime_context'],additionalProperties:false}},
  {name:'execute_calculation_rule',description:'Resolve and execute an implemented governed staffing or budget handler and retain traceable input/result evidence',inputSchema:{type:'object',properties:{rule_type:{type:'string'},effective_date:{type:'string',format:'date'},runtime_context:{type:'object'},inputs:{type:'object'},input_source_evidence:{type:'object'},result_mode:{type:'string',enum:['CURRENT_RECALCULATION','HISTORICAL_LOCKED']}},required:['rule_type','effective_date','runtime_context','inputs','input_source_evidence'],additionalProperties:false}},
  {name:'list_daycares',description:'List daycares visible to the authenticated user',inputSchema:{type:'object',properties:{},additionalProperties:false}},
  {name:'staff_by_daycare',description:'List employees assigned to an authorized daycare',inputSchema:{type:'object',properties:{daycare_id:{type:'string',format:'uuid'}},required:['daycare_id'],additionalProperties:false}},
  {name:'search_daycares',description:'Search canonical daycare records with versions for conflict-safe updates',inputSchema:{type:'object',properties:{search:{type:'string',maxLength:120},limit:{type:'integer',minimum:1,maximum:100},offset:{type:'integer',minimum:0}},additionalProperties:false}},
  {name:'preview_daycare_import',description:'Validate 1-100 daycare rows, detect duplicates and conflicts, and stage without writing daycare records',inputSchema:{type:'object',properties:{rows:{type:'array',minItems:1,maxItems:100,items:{type:'object'}},source_name:{type:'string',maxLength:120},idempotency_key:{type:'string',minLength:8,maxLength:160}},required:['rows','idempotency_key'],additionalProperties:false}},
  {name:'request_daycare_import_approval',description:'Record Director approval for the exact staged daycare batch',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['batch_id','reason'],additionalProperties:false}},
  {name:'commit_daycare_import',description:'Commit an unchanged daycare batch using its exact unconsumed Director approval',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},approval_id:{type:'string',format:'uuid'}},required:['batch_id','approval_id'],additionalProperties:false}},
  {name:'data_capabilities',description:'Report operational domains, record counts, relationships, supported actions and known gaps',inputSchema:{type:'object',properties:{},additionalProperties:false}},
  {name:'search_operational_data',description:'Search an existing operational domain with bounded pagination',inputSchema:{type:'object',properties:{domain:{type:'string',enum:['employees','banking','payments','payroll']},search:{type:'string',maxLength:120},limit:{type:'integer',minimum:1,maximum:100},offset:{type:'integer',minimum:0,maximum:10000}},required:['domain'],additionalProperties:false}},
  {name:'analyze_operational_data',description:'Return verified aggregate quality and operational metrics for an existing domain',inputSchema:{type:'object',properties:{domain:{type:'string',enum:['employees','banking','payments','payroll']}},required:['domain'],additionalProperties:false}},
  {name:'find_employee_duplicates',description:'Detect employee matches by code, national ID, email or normalized phone before writing',inputSchema:{type:'object',properties:{employee:{type:'object',properties:{employee_code:{type:'string',maxLength:50},national_id:{type:'string',maxLength:30},email:{type:'string',maxLength:254},phone:{type:'string',maxLength:30}},additionalProperties:false}},required:['employee'],additionalProperties:false}},
  {name:'create_employee',description:'Create one validated employee and verify the persisted result',inputSchema:{type:'object',properties:{employee:{type:'object',properties:{employee_code:{type:'string',minLength:1,maxLength:50},national_id:{type:'string',maxLength:30},first_name:{type:'string',minLength:1,maxLength:100},last_name:{type:'string',minLength:1,maxLength:100},phone:{type:'string',maxLength:30},email:{type:'string',maxLength:254},birth_date:{type:'string',format:'date'},notes:{type:'string',maxLength:2000}},required:['employee_code','first_name','last_name'],additionalProperties:false}},required:['employee'],additionalProperties:false}},
  {name:'update_employee',description:'Update allowlisted employee fields with optimistic concurrency and persisted-result verification',inputSchema:{type:'object',properties:{employee_id:{type:'string',format:'uuid'},expected_row_version:{type:'integer',minimum:1},patch:{type:'object',properties:{first_name:{type:'string',minLength:1,maxLength:100},last_name:{type:'string',minLength:1,maxLength:100},phone:{type:['string','null'],maxLength:30},email:{type:['string','null'],maxLength:254},birth_date:{type:['string','null'],format:'date'},notes:{type:['string','null'],maxLength:2000},lifecycle_status:{type:'string',enum:['ACTIVE','INACTIVE','ARCHIVED']}},minProperties:1,additionalProperties:false}},required:['employee_id','expected_row_version','patch'],additionalProperties:false}},
  {name:'import_employees',description:'Validate and import up to 100 employees synchronously; larger imports require a durable job',inputSchema:{type:'object',properties:{source_name:{type:'string',maxLength:120},rows:{type:'array',minItems:1,maxItems:100,items:{type:'object',properties:{employee_code:{type:'string',minLength:1,maxLength:50},national_id:{type:'string',maxLength:30},first_name:{type:'string',minLength:1,maxLength:100},last_name:{type:'string',minLength:1,maxLength:100},phone:{type:'string',maxLength:30},email:{type:'string',maxLength:254},birth_date:{type:'string',format:'date'},notes:{type:'string',maxLength:2000}},required:['employee_code','first_name','last_name'],additionalProperties:false}}},required:['rows'],additionalProperties:false}},
  {name:'operational_catalog',description:'Return the canonical mixed-domain import contract, stable keys and writable fields',inputSchema:{type:'object',properties:{},additionalProperties:false}},
  {name:'employee_profile',description:'Read one complete canonical employee profile and all workforce relationships',inputSchema:{type:'object',properties:{employee_id:{type:'string',format:'uuid'}},required:['employee_id'],additionalProperties:false}},
  {name:'preview_operational_changes',description:'Preview versioned operational corrections or source-backed imports with provenance and stable-key matching. Source-backed imports require provenance at runtime; correction metadata is required only for correction-shaped rows.',inputSchema:{type:'object',properties:{contract_version:{type:'string',const:'1.0.0'},rows:{type:'array',minItems:1,maxItems:1000,items:{type:'object'}},source_name:{type:'string',maxLength:120},source_provenance:{type:'object',minProperties:1,properties:{reason:{type:'string',minLength:3,maxLength:500},correction_reason:{type:'string',minLength:3,maxLength:500},affected_records:{type:'array'},historical_impact:{type:'string',maxLength:2000},enhanced_confirmation:{type:'boolean'},source_file:{type:'string',maxLength:500},source_file_name:{type:'string',maxLength:500},source_system:{type:'string',maxLength:120},source_description:{type:'string',maxLength:2000}},additionalProperties:true},idempotency_key:{type:'string',minLength:8,maxLength:160}},required:['contract_version','rows','source_provenance','idempotency_key'],additionalProperties:false}},
  {name:'preview_bank_source_registration',description:'Preview idempotent registration of 1-20 bank files and their immutable original rows. Commit returns the exact import_batch_id required by bank_transactions.',inputSchema:{type:'object',properties:{contract_version:{type:'string',const:'1.0.0'},files:{type:'array',minItems:1,maxItems:20,items:{type:'object',properties:{source_file_name:{type:'string',minLength:1,maxLength:500},source_file_sha256:{type:'string',pattern:'^[0-9a-f]{64}$'},source_sheet_name:{type:'string',minLength:1,maxLength:200},reporting_month:{type:'string',format:'date'},source_fingerprint:{type:'string',minLength:8,maxLength:500},rows:{type:'array',minItems:1,maxItems:2000,items:{type:'object',properties:{original_row:{type:'integer',minimum:1},source_record_id:{type:'string',maxLength:500},source_fingerprint:{type:'string',minLength:8,maxLength:500},payload:{type:'object'}},required:['original_row','source_fingerprint','payload'],additionalProperties:false}}},required:['source_file_name','source_file_sha256','source_sheet_name','reporting_month','source_fingerprint','rows'],additionalProperties:false}},idempotency_key:{type:'string',minLength:8,maxLength:160}},required:['contract_version','files','idempotency_key'],additionalProperties:false}},
  {name:'request_operational_approval',description:'Record explicit Director approval for the exact unchanged mixed-domain preview and contract version',inputSchema:{type:'object',properties:{contract_version:{type:'string',const:'1.0.0'},batch_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['contract_version','batch_id','reason'],additionalProperties:false}},
  {name:'commit_operational_changes',description:'Atomically commit an approved mixed-domain change set bound to the exact contract version',inputSchema:{type:'object',properties:{contract_version:{type:'string',const:'1.0.0'},batch_id:{type:'string',format:'uuid'},approval_id:{type:'string',format:'uuid'}},required:['contract_version','batch_id','approval_id'],additionalProperties:false}},
  {name:'get_operational_batch',description:'Read preview, approval, commit and verification evidence for one change set',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'}},required:['batch_id'],additionalProperties:false}},
  {name:'get_operational_batch_status',description:'Read only the bounded recovery status summary for one operational batch; check this before retrying Commit',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'}},required:['batch_id'],additionalProperties:false}},
  {name:'get_operational_batch_page',description:'Read one bounded deterministic page of operational batch evidence using an opaque resumable cursor',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},detail_type:{type:'string',enum:['staged_rows','committed_records','record_audit','authorization_audit','source_lineage','discrepancies']},limit:{type:'integer',minimum:1,maximum:100},cursor:{type:['string','null'],maxLength:500}},required:['batch_id','detail_type'],additionalProperties:false}},
  {name:'portal_mcp_list_operational_exceptions',description:'List real Production operational exceptions with bounded filters',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},entity_domain:{type:'string'},reporting_month:{type:'string',format:'date'},related_daycare_id:{type:'string',format:'uuid'},related_child_id:{type:'string',format:'uuid'},related_employee_id:{type:'string',format:'uuid'},status:{type:'string'},exception_type:{type:'string'},limit:{type:'integer',minimum:1,maximum:500},offset:{type:'integer',minimum:0}},additionalProperties:false}},
  {name:'portal_mcp_operational_exception_summary',description:'Read the shared database-native exception summary with canonical domain/subtype, school-year, month, daycare, severity and status filters',inputSchema:{type:'object',properties:{canonical_domain:{type:'string'},exception_subtype:{type:'string'},school_year_id:{type:'string',format:'uuid'},reporting_month:{type:'string',format:'date'},related_daycare_id:{type:'string',format:'uuid'},status:{type:'string'}},additionalProperties:false}},
  {name:'portal_mcp_get_operational_exception',description:'Read one Production operational exception and its append-only history',inputSchema:{type:'object',properties:{exception_id:{type:'string',format:'uuid'}},required:['exception_id'],additionalProperties:false}},
  {name:'portal_mcp_register_batch_exceptions',description:'Register unresolved exceptions for an existing operational batch idempotently',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'}},required:['batch_id'],additionalProperties:false}},
  {name:'portal_mcp_resolve_operational_exception',description:'Resolve an exception with explicit decision, evidence, and audit history',inputSchema:{type:'object',properties:{exception_id:{type:'string',format:'uuid'},manual_decision:{type:'string'},resolution_note:{type:'string'},resolution_batch_id:{type:['string','null'],format:'uuid'},evidence_payload:{type:'object'}},required:['exception_id','manual_decision','resolution_note'],additionalProperties:false}},
  {name:'list_operational_batches',description:'List existing operational batches and approval/conflict state without changing data',inputSchema:{type:'object',properties:{entity:{type:'string',minLength:1,maxLength:80},month:{type:'string',format:'date'},status:{type:'string',enum:['READY','CONFLICTS','COMMITTED']},source:{type:'string',maxLength:120},limit:{type:'integer',minimum:1,maximum:100},offset:{type:'integer',minimum:0,maximum:10000}},additionalProperties:false}},
  {name:'register_source_evidence_bundle',description:'Register a compressed generic source-evidence bundle without MCP payload-size failures',inputSchema:{type:'object',properties:{task_id:{type:'string',minLength:8,maxLength:200},operation_id:{type:'string',format:'uuid'},idempotency_key:{type:'string',minLength:8,maxLength:160},encoding:{type:'string',const:'gzip+base64'},bundle_base64:{type:'string',minLength:16,maxLength:5000000}},required:['task_id','operation_id','idempotency_key','encoding','bundle_base64'],additionalProperties:false}},
  {name:'resolve_source_lineage',description:'Resolve source rows across registered batches for an operational batch with fail-closed statuses',inputSchema:{type:'object',properties:{task_id:{type:'string',minLength:8,maxLength:200},operation_id:{type:'string',format:'uuid'},idempotency_key:{type:'string',minLength:8,maxLength:160},target_batch_id:{type:'string',format:'uuid'},source_system:{type:'string',maxLength:120},source_file:{type:'string',maxLength:500}},required:['task_id','operation_id','idempotency_key','target_batch_id'],additionalProperties:false}},
  {name:'register_source_evidence',description:'Register generic source batches and original source rows with deterministic provenance and idempotency',inputSchema:{type:'object',properties:{task_id:{type:'string',minLength:8,maxLength:200},operation_id:{type:'string',format:'uuid'},idempotency_key:{type:'string',minLength:8,maxLength:160},source_batches:{type:'array',minItems:1,maxItems:20,items:{type:'object'}},source_rows:{type:'array',minItems:1,maxItems:2000,items:{type:'object'}}},required:['task_id','operation_id','idempotency_key','source_batches','source_rows'],additionalProperties:false}},
  {name:'production_inventory_scan',description:'Director-authorized read-only Production inventory scan; lineage/review metadata only',inputSchema:{type:'object',properties:{project_id:{type:'string',const:'vyyfuaqmbxvfqgbfqooc'}},required:['project_id'],additionalProperties:false}},
  {name:'preview_lineage_reconciliation',description:'Director-only Preview for metadata-only reconciliation of explicit committed legacy batches; creates no business records',inputSchema:{type:'object',properties:{task_id:{type:'string'},batch_ids:{type:'array',minItems:2,maxItems:2,items:{type:'string',format:'uuid'}},idempotency_key:{type:'string',minLength:8,maxLength:160}},required:['task_id','batch_ids','idempotency_key'],additionalProperties:false}},
  {name:'request_lineage_reconciliation_approval',description:'Request Director approval for an exact lineage-reconciliation Preview',inputSchema:{type:'object',properties:{operation_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['operation_id','reason'],additionalProperties:false}},
  {name:'commit_lineage_reconciliation',description:'Commit an approved metadata-only lineage reconciliation; never changes business facts',inputSchema:{type:'object',properties:{operation_id:{type:'string',format:'uuid'},approval_id:{type:'string',format:'uuid'}},required:['operation_id','approval_id'],additionalProperties:false}},
  {name:'search_operational_records',description:'Search any allowlisted canonical operational entity with bounded pagination',inputSchema:{type:'object',properties:{entity:{type:'string',minLength:1,maxLength:80},search:{type:'string',maxLength:120},limit:{type:'integer',minimum:1,maximum:100},offset:{type:'integer',minimum:0,maximum:10000}},required:['entity'],additionalProperties:false}},
  {name:'get_operational_record',description:'Read one canonical operational record by entity and UUID',inputSchema:{type:'object',properties:{entity:{type:'string',minLength:1,maxLength:80},record_id:{type:'string',format:'uuid'}},required:['entity','record_id'],additionalProperties:false}},
  {name:'operational_report',description:'Return canonical record counts and explicitly unsupported operational domains',inputSchema:{type:'object',properties:{},additionalProperties:false}},
  {name:'get_tuition_collection_status',description:'Director-only live tuition collections status by child, classroom or daycare and month range. Summary returns expected tuition, verified parent charges, matched tuition payments, TAMAT/welfare receipt-month amounts, shortfall and surplus separately, and missing-data quality. Gaps lists only calculable nonzero child positions; missing lists incomplete children; classes groups by class; detail requires child_id and includes monthly sources and retro entitlement detail. Never label unexplained differences as parent debt.',inputSchema:{type:'object',properties:{from_month:{type:'string',format:'date'},to_month:{type:'string',format:'date'},daycare_id:{type:['string','null'],format:'uuid'},child_id:{type:['string','null'],format:'uuid'},classroom_id:{type:['string','null'],format:'uuid'},mode:{type:'string',enum:['summary','gaps','missing','classes','detail']},limit:{type:'integer',minimum:1,maximum:100},offset:{type:'integer',minimum:0}},required:['from_month','to_month'],additionalProperties:false}},
  {name:'child_reconciliation',description:'Read-only bounded child/daycare/month reconciliation with unresolved discrepancies',inputSchema:{type:'object',properties:{month:{type:'string',format:'date'},daycare_id:{type:'string',format:'uuid'},child_id:{type:'string',format:'uuid'}},required:['month'],additionalProperties:false}},
  {name:'archive_operational_record',description:'Director-only approved soft archive with exact entity, record, reason, and row version',inputSchema:{type:'object',properties:{entity:{type:'string'},record_id:{type:'string',format:'uuid'},expected_row_version:{type:'integer',minimum:1},reason:{type:'string',minLength:3,maxLength:500},approval_id:{type:'string',format:'uuid'}},required:['entity','record_id','expected_row_version','reason','approval_id'],additionalProperties:false}},
  {name:'create_policy',description:'Create an organizational policy draft',inputSchema:{type:'object',properties:{title:{type:'string',minLength:1,maxLength:200},category:{type:'string',maxLength:120},body:{type:'string',maxLength:100000}},required:['title'],additionalProperties:false}},
  {name:'update_policy',description:'Update a policy draft with optimistic concurrency',inputSchema:{type:'object',properties:{document_id:{type:'string',format:'uuid'},title:{type:'string',minLength:1,maxLength:200},category:{type:'string',maxLength:120},body:{type:'string',maxLength:100000},expected_updated_at:{type:'string',format:'date-time'}},required:['document_id','title','category','body','expected_updated_at'],additionalProperties:false}},
  {name:'request_policy_archive_approval',description:'Create a short-lived approval bound to one policy archive request',inputSchema:{type:'object',properties:{document_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['document_id','reason'],additionalProperties:false}},
  {name:'archive_policy',description:'Soft-delete a policy with an exact unconsumed approval',inputSchema:{type:'object',properties:{document_id:{type:'string',format:'uuid'},approval_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['document_id','approval_id','reason'],additionalProperties:false}},
  {name:'request_bulk_policy_archive_approval',description:'Create a short-lived approval for an exact bulk archive set',inputSchema:{type:'object',properties:{document_ids:{type:'array',minItems:1,maxItems:50,uniqueItems:true,items:{type:'string',format:'uuid'}},reason:{type:'string',minLength:3,maxLength:500}},required:['document_ids','reason'],additionalProperties:false}},
  {name:'bulk_archive_policies',description:'Atomically soft-delete an approved set of policies',inputSchema:{type:'object',properties:{document_ids:{type:'array',minItems:1,maxItems:50,uniqueItems:true,items:{type:'string',format:'uuid'}},approval_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['document_ids','approval_id','reason'],additionalProperties:false}},
  {name:'upload_policy_file',description:'Upload a validated attachment (PDF, PNG, JPEG or text; up to 3 MiB)',inputSchema:{type:'object',properties:{document_id:{type:'string',format:'uuid'},filename:{type:'string',minLength:1,maxLength:120},content_type:{type:'string',enum:['application/pdf','image/png','image/jpeg','text/plain']},base64:{type:'string',minLength:1,maxLength:4194304}},required:['document_id','filename','content_type','base64'],additionalProperties:false}},
  {name:'download_policy_file',description:'Download a private policy attachment returned by upload_policy_file',inputSchema:{type:'object',properties:{object_path:{type:'string',minLength:1,maxLength:500}},required:['object_path'],additionalProperties:false}}
];
const MCP_OBJECT_OUTPUT_SCHEMA={type:'object',additionalProperties:true};
for(const tool of BASE_TOOLS){
 if(!tool.outputSchema)tool.outputSchema=MCP_OBJECT_OUTPUT_SCHEMA;
}
const READ_ONLY_TOOLS = new Set([
  'list_reports',
  'get_monthly_budget_report','get_monthly_expense_report','get_monthly_financial_report','get_workforce_reports','get_financial_forecast_report','get_tuition_collection_status',
  'get_profile',
  'search_bank_reconciliation','get_financial_job','search_suppliers','find_supplier_duplicates','get_monthly_expense_report',
  'search_payment_requests','analyze_suppliers_payments','list_policies','read_policy','list_daycares',
  'staff_by_daycare','search_daycares','data_capabilities','search_operational_data','analyze_operational_data',
  'find_employee_duplicates','download_policy_file','operational_catalog','employee_profile','get_operational_batch','get_operational_batch_status','get_operational_batch_page',
  'search_operational_records','get_operational_record','operational_report','list_operational_batches','child_reconciliation',
  'portal_mcp_list_operational_exceptions','portal_mcp_operational_exception_summary','portal_mcp_get_operational_exception'
]);
const REPORT_TOOLS_WITH_EXCEPTION_CONTEXT = new Set([
  'get_budget_actuals','get_monthly_expense_report','get_monthly_financial_report','get_monthly_budget_report',
  'get_tuition_collection_status','child_reconciliation','operational_report'
]);
const REPORT_TOOL_NAMES = new Set([
  'get_tuition_collection_status','get_monthly_budget_report',
  'get_monthly_financial_report','get_monthly_expense_report','get_workforce_reports','get_financial_forecast_report'
]);
const INSTITUTION_READ_TOOLS = new Set(['get_profile','list_daycares','staff_by_daycare','list_policies','read_policy']);
// Manager access is a closed, server-enforced catalog. Do not broaden this set
// without an explicit authorization review and a corresponding test.
const MANAGER_READ_ONLY_TOOLS = new Set(INSTITUTION_READ_TOOLS);
const UNSAFE_LEGACY_WRITE_TOOLS = new Set([
 'create_employee','update_employee','import_employees','create_supplier','update_supplier','import_suppliers',
 'create_payment_request','update_payment_request','import_payment_requests','record_payment_execution',
 'confirm_bank_reconciliation','enqueue_bank_statement_import'
]);
const DESTRUCTIVE_TOOLS = new Set(['archive_policy','bulk_archive_policies']);
DESTRUCTIVE_TOOLS.add('archive_operational_record');
const TOOLS = BASE_TOOLS.map(tool=>({
 ...tool,
 classification:READ_ONLY_TOOLS.has(tool.name)?'READ_ONLY':'MUTATION',
 authorization:READ_ONLY_TOOLS.has(tool.name)?'AUTHENTICATED_SCOPED_READ':'DIRECTOR_EXPLICIT_PERMISSION',
 securitySchemes:[{type:'oauth2',scopes:[]}],
 annotations:{
  readOnlyHint:READ_ONLY_TOOLS.has(tool.name),
  destructiveHint:DESTRUCTIVE_TOOLS.has(tool.name),
  openWorldHint:false
 },
 _meta:{...(tool._meta||{}),securitySchemes:[{type:'oauth2',scopes:[]}]}
}));
const UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
function requestOrigin(){return MCP_ORIGIN;}
function safeHeader(req,name){const value=String(req.headers[name]||'').trim();return value&&value.length<=200?value:'Unknown';}
function requestOriginMetadata(req,operation,toolName,endpoint){const requestId=UUID.test(safeHeader(req,'x-request-id'))?safeHeader(req,'x-request-id'):crypto.randomUUID();return {client_application:safeHeader(req,'x-client-application'),connector_id:safeHeader(req,'x-connector-id'),session_id:safeHeader(req,'x-session-id'),request_id:requestId,correlation_id:requestId,mcp_endpoint:endpoint||'Unknown',deployment_commit:String(process.env.VERCEL_GIT_COMMIT_SHA||'Unknown').slice(0,120),operation,tool_name:toolName};}
async function recordRequestOrigin(req,token,operation,toolName,endpoint){return api('/rest/v1/rpc/portal_mcp_record_request_origin',token,{p_origin:requestOriginMetadata(req,operation,toolName,endpoint)});}
function send(res,status,body){res.status(status).setHeader('Content-Type','application/json; charset=utf-8');res.setHeader('Cache-Control','no-store');res.setHeader('X-Content-Type-Options','nosniff');return res.end(JSON.stringify(body));}
function error(id,code,message){return {jsonrpc:'2.0',id,error:{code,message}};}
function toStructuredContent(value){
 if(value!==null&&typeof value==='object'&&!Array.isArray(value))return value;
 if(Array.isArray(value))return {items:value,total:value.length};
 return {value};
}
function redactUpstreamDiagnostic(value){
 const text=String(value||'').replace(/[0-9a-f]{8}-[0-9a-f-]{27,}/gi,'[uuid]').replace(/[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/gi,'[email]').replace(/\b[A-Za-z0-9._~-]{12,}\b/g,'[redacted]').slice(0,300);
 return text||'Upstream request rejected';
}
function mcpDiagnostic(req,method,toolName,rpc,role,e){
 const diagnosticId=crypto.randomUUID();
 const entry={event:'mcp_diagnostic',diagnostic_id:diagnosticId,environment:RUNTIME.environment,deployment_id:RUNTIME.deploymentId||'Unknown',tool_name:toolName||'Unknown',jsonrpc_method:method||'Unknown',role_classification:role||'Unknown',rpc_name:rpc||'Unknown',error_class:e?.constructor?.name||'Error',supabase_error_code:e?.upstreamCode||'UNKNOWN',sanitized_message:redactUpstreamDiagnostic(e?.upstreamMessage||e?.message)};
 console.error(JSON.stringify(entry));
 return diagnosticId;
}
function diagnosticErrorResponse(id,diagnosticId){return {jsonrpc:'2.0',id,error:{code:-32603,message:'Internal error',data:{diagnostic_id:diagnosticId}}};}
async function api(path,token,body,timeoutMs=DEFAULT_SUPABASE_REQUEST_TIMEOUT_MS){
 const r=await fetch(SUPABASE_URL+path,{method:body===undefined?'GET':'POST',headers:{apikey:API_KEY,Authorization:'Bearer '+token,...(body===undefined?{}:{'Content-Type':'application/json'})},...(body===undefined?{}:{body:JSON.stringify(body)}),signal:AbortSignal.timeout(timeoutMs)});
 const data=await r.json().catch(()=>null);
 if(!r.ok)throw Object.assign(new Error('Upstream request rejected'),{status:r.status,upstreamCode:redactUpstreamDiagnostic(data?.code),upstreamMessage:redactUpstreamDiagnostic(data?.message)});
 return data;
}
async function resolveReportRoute(name,args,token){
 const route=await api('/rest/v1/rpc/portal_mcp_resolve_report',token,{p_selector:name,p_arguments:args});
 return route?.authorized===true;
}
async function upload(path,token,contentType,bytes){
 const r=await fetch(SUPABASE_URL+'/storage/v1/object/'+path,{method:'POST',headers:{apikey:API_KEY,Authorization:'Bearer '+token,'Content-Type':contentType,'x-upsert':'false'},body:bytes,signal:AbortSignal.timeout(15000)});
 const data=await r.json().catch(()=>null);
 if(!r.ok)throw Object.assign(new Error('Upload rejected'),{status:r.status,detail:data});
 return data;
}
async function removeStorageObject(bucket,path,token){
 const r=await fetch(SUPABASE_URL+'/storage/v1/object/'+bucket,{method:'DELETE',headers:{apikey:API_KEY,Authorization:'Bearer '+token,'Content-Type':'application/json'},body:JSON.stringify({prefixes:[path]}),signal:AbortSignal.timeout(15000)});
 const data=await r.json().catch(()=>null);
 if(!r.ok)throw Object.assign(new Error('Storage cleanup rejected'),{status:r.status});
 return data;
}
async function compensatePaymentAttachment(operationId,token){
 const cleanup=await api('/rest/v1/rpc/portal_mcp_begin_payment_attachment_cleanup',token,{p_operation_id:operationId});
 if(cleanup.status==='FINALIZED')return cleanup;
 if(cleanup.status==='CLEANUP_PENDING'){
  await removeStorageObject('payment-request-attachments',cleanup.object_path,token);
  await api('/rest/v1/rpc/portal_mcp_complete_payment_attachment_cleanup',token,{p_operation_id:operationId});
 }
 return cleanup;
}
async function download(path,token){
 const r=await fetch(SUPABASE_URL+'/storage/v1/object/authenticated/policy-attachments/'+path,{headers:{apikey:API_KEY,Authorization:'Bearer '+token},signal:AbortSignal.timeout(15000)});
 if(!r.ok)throw Object.assign(new Error('Download rejected'),{status:r.status});
 const bytes=Buffer.from(await r.arrayBuffer());
 if(bytes.length>3*1024*1024)throw Object.assign(new Error('Download exceeds MCP limit'),{status:413});
 return {base64:bytes.toString('base64'),content_type:r.headers.get('content-type')||'application/octet-stream',size:bytes.length};
}
module.exports=async function handler(req,res){
 const previewBody=typeof req.body==='string'?(()=>{try{return JSON.parse(req.body)}catch{return null}})():req.body;
 const previewReportRequest=previewBody?.method==='tools/list'||(previewBody?.method==='tools/call'&&(['list_reports',...REPORT_TOOL_NAMES].includes(previewBody.params?.name)));
 if(RUNTIME.environment==='preview'&&!previewReportRequest) return require('./mcp-operational-workspace')(req,res);
 const origin=requestOrigin();
 const resource=`${origin}/api/mcp`;
 const resourceMetadata=`${origin}/.well-known/oauth-protected-resource`;
 res.setHeader('Allow','POST, OPTIONS');
 if(req.url?.includes('.well-known/oauth-protected-resource'))return send(res,200,{resource,authorization_servers:[AUTH_SERVER],bearer_methods_supported:['header']});
 const challenge=`Bearer resource_metadata="${resourceMetadata}", error="invalid_token", error_description="Active portal sign-in is required"`;
 res.setHeader('WWW-Authenticate',challenge);
 if(req.method==='OPTIONS')return send(res,204,{});
 if(req.method!=='POST')return send(res,405,{error:'method_not_allowed'});
 const auth=req.headers.authorization||'';
 if(!/^Bearer [A-Za-z0-9._~-]+$/.test(auth))return send(res,401,{error:'authentication_required'});
 const token=auth.slice(7);
 let user;
 try{
  user=await api('/auth/v1/user',token);
  if(!user?.id)return send(res,401,{error:'authentication_required'});
 }catch{return send(res,401,{error:'invalid_or_expired_token'});}
 try{
  const access=await api('/rest/v1/rpc/portal_my_access',token,{});
  if(!access?.profile?.is_active)return send(res,403,{error:'portal_access_denied'});
 }catch(e){const diagnosticId=mcpDiagnostic(req,'authorization',null,'portal_my_access','AUTHENTICATED',e);return send(res,e.status===401?401:403,{error:e.status===401?'invalid_or_expired_token':'portal_access_denied',diagnostic_id:diagnosticId});}
 let authorization,isDirector=false;
 try{
  authorization=await api('/rest/v1/rpc/portal_my_authorization',token,{});
  if(!authorization?.active)return send(res,403,{error:'portal_access_denied'});
  isDirector=authorization.roles?.includes('DIRECTOR')===true;
 }catch(e){const diagnosticId=mcpDiagnostic(req,'authorization',null,'portal_my_authorization','AUTHENTICATED',e);return send(res,e.status===401?401:403,{error:e.status===401?'invalid_or_expired_token':'portal_access_denied',diagnostic_id:diagnosticId});}
 // Role resolution is server-side and occurs before tools/list or dispatch.
 // Managers never receive a mutation-capable tool, even if they call its name
 // directly; the closed catalog check below rejects it before any RPC access.
 const availableTools=isDirector?TOOLS.filter(t=>!UNSAFE_LEGACY_WRITE_TOOLS.has(t.name)):TOOLS.filter(t=>MANAGER_READ_ONLY_TOOLS.has(t.name));
 let m=req.body;
 if(typeof m==='string'){try{m=JSON.parse(m)}catch{return send(res,400,error(null,-32700,'Parse error'));}}
 if(!m||Array.isArray(m)||typeof m!=='object'||m.jsonrpc!=='2.0'||typeof m.method!=='string')return send(res,400,error(m?.id??null,-32600,'Invalid request'));
 const requestSize=JSON.stringify(m).length;
 if(requestSize>(['upload_policy_file','upload_payment_document','enqueue_bank_statement_import','preview_operational_changes','preview_bank_source_registration','register_source_evidence_bundle'].includes(m?.params?.name)?4300000:12000))return send(res,413,error(m.id??null,-32600,'Request too large'));
 if(m.id===undefined)return res.status(202).end();
 const id=m.id;
 // Streamable HTTP has no reliable notification channel to connected clients.
 // Breaking callable-schema changes require an explicit manifest/version bump.
 if(m.method==='initialize')return send(res,200,{jsonrpc:'2.0',id,result:{protocolVersion:PROTOCOL_VERSION,capabilities:{tools:{listChanged:true}},serverInfo:{name:isDirector?'chamah-portal-director':'chamah-portal-institution-readonly',version:SERVER_VERSION,contractVersion:CONTRACT_VERSION}}});
 if(m.method==='ping')return send(res,200,{jsonrpc:'2.0',id,result:{}});
 if(m.method==='tools/list')return send(res,200,{jsonrpc:'2.0',id,result:{tools:availableTools}});
 if(m.method!=='tools/call')return send(res,200,error(id,-32601,'Method not found'));
 // Some MCP gateways normalize tool inputs under `input` or `args` instead
 // of the JSON-RPC `arguments` member. Accept those equivalent envelopes at
 // the adapter boundary, while retaining the exact per-tool validation below.
 const name=m.params?.name,args=m.params?.arguments??m.params?.input??m.params?.args??{};
 if(!availableTools.some(t=>t.name===name)||!args||typeof args!=='object'||Array.isArray(args))return send(res,200,error(id,-32602,'Invalid or unauthorized tool'));
 if(name==='get_profile'){
  if(Object.keys(args).length)return send(res,200,error(id,-32602,'Unexpected arguments'));
  const profile={id:user.id,name:String(user.user_metadata?.full_name||user.email||'Director'),email:String(user.email||''),nickname:String(user.user_metadata?.full_name||user.email||'Director'),role_classification:isDirector?'DIRECTOR':'MANAGER'};
  return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:JSON.stringify(profile)}],structuredContent:profile,isError:false}});
 }
 if(name==='list_reports'){
  if(Object.keys(args).length)return send(res,200,error(id,-32602,'Unexpected arguments'));
  try{
   const menu=await api('/rest/v1/rpc/portal_mcp_list_reports',token,{});
   if(!menu?.registry||!Array.isArray(menu.reports))return send(res,200,error(id,-32003,'Report registry unavailable'));
   return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:JSON.stringify(menu)}],structuredContent:menu,isError:false}});
  }catch(e){
   const diagnosticId=mcpDiagnostic(req,'tools/call',name,'portal_mcp_list_reports','DIRECTOR',e);
   return send(res,200,diagnosticErrorResponse(id,diagnosticId));
  }
 }
 if(REPORT_TOOL_NAMES.has(name)){
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  try{
   if(!await resolveReportRoute(name,args,token))return send(res,200,error(id,-32003,'Report route denied by registry'));
  }catch(e){
   const diagnosticId=mcpDiagnostic(req,'tools/call',name,'portal_mcp_resolve_report','DIRECTOR',e);
   return send(res,200,diagnosticErrorResponse(id,diagnosticId));
  }
 }
 let rpc,params;
 switch(name){
 case 'propose_supplier_bank_detail':
  if(Object.keys(args).length!==3||!UUID.test(args.supplier_id||'')||!args.bank_detail||typeof args.bank_detail!=='object'||Array.isArray(args.bank_detail)||typeof args.idempotency_key!=='string'||!args.idempotency_key.trim()||args.idempotency_key.length>160)return send(res,200,error(id,-32602,'Invalid supplier bank proposal'));
  rpc='portal_mcp_propose_supplier_bank_detail';params={p_supplier_id:args.supplier_id,p_bank_detail:args.bank_detail,p_idempotency_key:args.idempotency_key};break;
 case 'request_supplier_bank_verification_approval': {
  if(Object.keys(args).length!==5||!UUID.test(args.supplier_bank_detail_id||'')||!['VERIFIED','REJECTED'].includes(args.decision)||!Number.isInteger(args.expected_row_version)||args.expected_row_version<1||typeof args.note!=='string'||!args.note.trim()||args.note.length>500||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,'Invalid supplier bank verification approval'));
  const payload={supplier_bank_detail_id:args.supplier_bank_detail_id,decision:args.decision,expected_row_version:args.expected_row_version,note:args.note.trim()};
  rpc='portal_request_approval';params={p_action_code:'SUPPLIER_BANK.VERIFY',p_resource_type:'SUPPLIER_BANK_DETAIL',p_resource_id:args.supplier_bank_detail_id,p_payload:payload,p_reason:args.reason};break;
 }
 case 'verify_supplier_bank_detail':
  if(Object.keys(args).length!==5||!UUID.test(args.supplier_bank_detail_id||'')||!['VERIFIED','REJECTED'].includes(args.decision)||!Number.isInteger(args.expected_row_version)||args.expected_row_version<1||!UUID.test(args.approval_id||'')||typeof args.note!=='string'||!args.note.trim()||args.note.length>500)return send(res,200,error(id,-32602,'Invalid supplier bank verification'));
  rpc='portal_mcp_verify_supplier_bank_detail';params={p_supplier_bank_detail_id:args.supplier_bank_detail_id,p_decision:args.decision,p_expected_row_version:args.expected_row_version,p_approval_id:args.approval_id,p_note:args.note.trim()};break;
 case 'record_payment_execution':
  if(Object.keys(args).length!==1||!args.execution||typeof args.execution!=='object'||Array.isArray(args.execution)||!Array.isArray(args.execution.allocations)||args.execution.allocations.length<1||args.execution.allocations.length>100)return send(res,200,error(id,-32602,'Invalid payment execution'));
  rpc='portal_mcp_record_payment_execution';params={p_execution:args.execution};break;
 case 'search_bank_reconciliation':
  if(Object.keys(args).some(k=>!['status','limit','offset'].includes(k))||(args.limit!==undefined&&(!Number.isInteger(args.limit)||args.limit<1||args.limit>100))||(args.offset!==undefined&&(!Number.isInteger(args.offset)||args.offset<0)))return send(res,200,error(id,-32602,'Invalid reconciliation search'));
  rpc='portal_mcp_search_reconciliation';params={p_status:args.status||null,p_limit:args.limit||25,p_offset:args.offset||0};break;
 case 'confirm_bank_reconciliation':
  if(Object.keys(args).some(k=>!['matches','idempotency_key','note'].includes(k))||!Array.isArray(args.matches)||args.matches.length<1||args.matches.length>100||typeof args.idempotency_key!=='string'||!args.idempotency_key.trim()||args.idempotency_key.length>160||args.matches.some(v=>!v||typeof v!=='object'||!UUID.test(v.payment_request_id||'')||!UUID.test(v.bank_transaction_id||'')||(v.payment_execution_id!==undefined&&v.payment_execution_id!==null&&!UUID.test(v.payment_execution_id))||typeof v.amount!=='number'||v.amount<=0))return send(res,200,error(id,-32602,'Invalid reconciliation confirmation'));
  rpc='portal_mcp_confirm_bank_reconciliation';params={p_matches:args.matches,p_idempotency_key:args.idempotency_key,p_note:args.note||null};break;
 case 'enqueue_bank_statement_import':
  if(Object.keys(args).length!==2||!args.statement||typeof args.statement!=='object'||Array.isArray(args.statement)||!UUID.test(args.statement.bank_account_id||'')||!Array.isArray(args.statement.rows)||args.statement.rows.length<1||args.statement.rows.length>5000||typeof args.idempotency_key!=='string'||!args.idempotency_key.trim()||args.idempotency_key.length>160)return send(res,200,error(id,-32602,'Invalid bank statement import'));
  rpc='portal_mcp_enqueue_financial_job';params={p_job_type:'STATEMENT_IMPORT',p_payload:args.statement,p_idempotency_key:args.idempotency_key};break;
 case 'enqueue_reconciliation_suggestions':
  if(Object.keys(args).length!==2||!args.criteria||typeof args.criteria!=='object'||Array.isArray(args.criteria)||typeof args.idempotency_key!=='string'||!args.idempotency_key.trim()||args.idempotency_key.length>160)return send(res,200,error(id,-32602,'Invalid reconciliation suggestion job'));
  rpc='portal_mcp_enqueue_financial_job';params={p_job_type:'MATCH_SUGGESTIONS',p_payload:args.criteria,p_idempotency_key:args.idempotency_key};break;
 case 'get_financial_job': if(Object.keys(args).length!==1||!UUID.test(args.job_id||''))return send(res,200,error(id,-32602,'Invalid financial job'));rpc='portal_mcp_get_financial_job';params={p_job_id:args.job_id};break;
 case 'search_suppliers': rpc='portal_mcp_search_suppliers';params={p_search:args.search||null,p_limit:args.limit||25,p_offset:args.offset||0};break;
 case 'find_supplier_duplicates': if(!args.supplier||typeof args.supplier!=='object')return send(res,200,error(id,-32602,'Invalid supplier'));rpc='portal_mcp_find_supplier_duplicates';params={p_supplier:args.supplier};break;
 case 'create_supplier': if(!args.supplier||typeof args.supplier!=='object')return send(res,200,error(id,-32602,'Invalid supplier'));rpc='portal_mcp_create_supplier';params={p_supplier:args.supplier};break;
 case 'update_supplier': if(!UUID.test(args.supplier_id||'')||!Number.isInteger(args.expected_row_version)||typeof args.patch!=='object')return send(res,200,error(id,-32602,'Invalid supplier update'));rpc='portal_mcp_update_supplier';params={p_supplier_id:args.supplier_id,p_patch:args.patch,p_expected_row_version:args.expected_row_version};break;
 case 'import_suppliers': if(!Array.isArray(args.rows)||args.rows.length<1||args.rows.length>100)return send(res,200,error(id,-32602,'Supplier import requires 1-100 rows'));rpc='portal_mcp_import_suppliers';params={p_rows:args.rows,p_source_name:args.source_name||'MCP'};break;
 case 'search_payment_requests': rpc='portal_mcp_search_payment_requests';params={p_search:args.search||null,p_status:args.status||null,p_limit:args.limit||25,p_offset:args.offset||0};break;
 case 'create_payment_request': if(!args.request||typeof args.request!=='object')return send(res,200,error(id,-32602,'Invalid payment request'));rpc='portal_mcp_create_payment_request';params={p_request:args.request};break;
 case 'update_payment_request': if(!UUID.test(args.payment_request_id||'')||!Number.isInteger(args.expected_row_version)||typeof args.patch!=='object')return send(res,200,error(id,-32602,'Invalid payment update'));rpc='portal_mcp_update_payment_request';params={p_payment_request_id:args.payment_request_id,p_patch:args.patch,p_expected_row_version:args.expected_row_version};break;
 case 'import_payment_requests': if(!Array.isArray(args.rows)||args.rows.length<1||args.rows.length>100)return send(res,200,error(id,-32602,'Payment import requires 1-100 rows'));rpc='portal_mcp_import_payment_requests';params={p_rows:args.rows,p_source_name:args.source_name||'MCP'};break;
 case 'upload_payment_document': {
  if(Object.keys(args).length!==6||!UUID.test(args.payment_request_id||'')||!['INVOICE','RECEIPT','BANK_CONFIRMATION','OTHER'].includes(args.document_type)||!['application/pdf','image/png','image/jpeg'].includes(args.content_type)||typeof args.base64!=='string'||typeof args.idempotency_key!=='string'||!args.idempotency_key.trim()||args.idempotency_key.length>160)return send(res,200,error(id,-32602,'Invalid payment document'));
  const bytes=Buffer.from(args.base64,'base64'); if(!bytes.length||bytes.length>3*1024*1024)return send(res,200,error(id,-32602,'File exceeds 3 MiB'));
  const digest=crypto.createHash('sha256').update(bytes).digest('hex'); let prepared;
  try{
   prepared=await api('/rest/v1/rpc/portal_mcp_prepare_payment_attachment',token,{p_payment_request_id:args.payment_request_id,p_document_type:args.document_type,p_filename:args.filename,p_content_type:args.content_type,p_size:bytes.length,p_sha256:digest,p_idempotency_key:args.idempotency_key});
   if(prepared.status==='FINALIZED'){const result={status:'IDEMPOTENT_REPLAY',payment_request_document_id:prepared.payment_request_document_id,object_path:prepared.object_path,verified:true};return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:JSON.stringify(result)}],structuredContent:result,isError:false}});}
   if(prepared.status==='CLEANUP_PENDING'){await compensatePaymentAttachment(prepared.operation_id,token);return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:'Previous failed upload was cleaned; retry safely'}],isError:true}});}
   try{await upload('payment-request-attachments/'+prepared.object_path,token,args.content_type,bytes);}catch(e){if(e.status!==400)throw e;}
   const result=await api('/rest/v1/rpc/portal_mcp_finalize_payment_attachment',token,{p_operation_id:prepared.operation_id});
   return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:JSON.stringify(result)}],structuredContent:result,isError:false}});
  }catch(e){
   if(prepared?.operation_id){try{const cleanup=await compensatePaymentAttachment(prepared.operation_id,token);if(cleanup.status==='FINALIZED'){const result={status:'IDEMPOTENT_REPLAY',payment_request_document_id:cleanup.payment_request_document_id,object_path:cleanup.object_path,verified:true};return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:JSON.stringify(result)}],structuredContent:result,isError:false}});}}catch{}}
   return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:'Upload failed safely; retry with the same idempotency key'}],isError:true}});
  }
 }
 case 'request_payment_transition_approval': {
  const action={APPROVED:'PAYMENT_REQUEST.APPROVE',PAID:'PAYMENT_REQUEST.PAY',VERIFIED:'PAYMENT_REQUEST.VERIFY',CANCELLED:'PAYMENT_REQUEST.CANCEL'}[args.target_status];
  if(!action||!UUID.test(args.payment_request_id||'')||!Number.isInteger(args.expected_row_version)||typeof args.detail!=='object'||typeof args.reason!=='string'||args.reason.trim().length<3)return send(res,200,error(id,-32602,'Invalid payment approval'));
  rpc='portal_request_approval';params={p_action_code:action,p_resource_type:'PAYMENT_REQUEST',p_resource_id:args.payment_request_id,p_payload:{payment_request_id:args.payment_request_id,target_status:args.target_status,expected_row_version:args.expected_row_version,detail:args.detail},p_reason:args.reason};break;
 }
 case 'transition_payment_request': if(!UUID.test(args.payment_request_id||'')||!Number.isInteger(args.expected_row_version)||!['PENDING','APPROVED','PAID','VERIFIED','CANCELLED'].includes(args.target_status)||typeof args.detail!=='object'||(args.target_status!=='PENDING'&&!UUID.test(args.approval_id||'')))return send(res,200,error(id,-32602,'Invalid payment transition'));rpc='portal_mcp_transition_payment_request';params={p_payment_request_id:args.payment_request_id,p_target_status:args.target_status,p_expected_row_version:args.expected_row_version,p_approval_id:args.approval_id||null,p_detail:args.detail};break;
 case 'analyze_suppliers_payments': if(Object.keys(args).length)return send(res,200,error(id,-32602,'Unexpected arguments'));rpc='portal_mcp_analyze_suppliers_payments';params={};break;
 case 'list_policies':
  if(Object.keys(args).some(k=>k!=='search')||(args.search!==undefined&&(typeof args.search!=='string'||args.search.length>120)))return send(res,200,error(id,-32602,'Invalid search'));
  rpc='portal_mcp_list_policies';params={p_search:args.search||null};break;
 case 'read_policy':
  if(Object.keys(args).length!==1||!UUID.test(args.document_id||''))return send(res,200,error(id,-32602,'Invalid document ID'));
  rpc='portal_mcp_read_policy';params={p_document_id:args.document_id};break;
 case 'list_calculation_rules':
  if(Object.keys(args).some(k=>!['rule_type','lifecycle_status'].includes(k))||(args.rule_type!==undefined&&(typeof args.rule_type!=='string'||args.rule_type.length>80))||(args.lifecycle_status!==undefined&&!['DRAFT','APPROVED','ACTIVE','REPLACED','RETIRED'].includes(args.lifecycle_status)))return send(res,200,error(id,-32602,'Invalid rule filters'));
  rpc='portal_mcp_list_calculation_rules';params={p_rule_type:args.rule_type||null,p_lifecycle_status:args.lifecycle_status||null};break;
 case 'get_budget_actuals':
  if(Object.keys(args).length!==2||typeof args.from_month!=='string'||typeof args.to_month!=='string'||Number.isNaN(Date.parse(args.from_month))||Number.isNaN(Date.parse(args.to_month)))return send(res,200,error(id,-32602,'Invalid budget actual month range'));
  rpc='portal_mcp_budget_actuals';params={p_from_month:args.from_month,p_to_month:args.to_month};break;
 case 'get_monthly_expense_report':
  if((args.mode!==undefined&&!['summary','detailed','audit'].includes(args.mode))||Object.keys(args).some(k=>!['from_month','to_month','allocation_unit_id','mode'].includes(k))||typeof args.from_month!=='string'||typeof args.to_month!=='string'||Number.isNaN(Date.parse(args.from_month))||Number.isNaN(Date.parse(args.to_month))||args.to_month<args.from_month||(args.allocation_unit_id!==undefined&&args.allocation_unit_id!==null&&!UUID.test(args.allocation_unit_id)))return send(res,200,error(id,-32602,'Invalid monthly expense report request'));
  rpc='portal_mcp_monthly_expense_report';params={p_from_month:args.from_month,p_to_month:args.to_month,p_allocation_unit_id:args.allocation_unit_id||null,p_mode:args.mode||'summary'};break;
 case 'get_monthly_financial_report':
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if((args.mode!==undefined&&!['summary','detailed','audit'].includes(args.mode))||Object.keys(args).some(k=>!['from_month','to_month','allocation_unit_id','report_type','mode'].includes(k))||typeof args.from_month!=='string'||typeof args.to_month!=='string'||!/^\d{4}-(0[1-9]|1[0-2])-01$/.test(args.from_month)||!/^\d{4}-(0[1-9]|1[0-2])-01$/.test(args.to_month)||args.to_month<args.from_month||(args.allocation_unit_id!==undefined&&args.allocation_unit_id!==null&&!UUID.test(args.allocation_unit_id))||!['profit_loss','cashflow'].includes(args.report_type))return send(res,200,error(id,-32602,'Invalid monthly financial report request'));
  rpc='portal_mcp_monthly_financial_report';params={p_from_month:args.from_month,p_to_month:args.to_month,p_allocation_unit_id:args.allocation_unit_id||null,p_report_type:args.report_type,p_mode:args.mode||'summary'};break;
 case 'get_monthly_budget_report':
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if((args.mode!==undefined&&!['summary','detailed','audit'].includes(args.mode))||Object.keys(args).some(k=>!['from_month','to_month','allocation_unit_id','mode'].includes(k))||typeof args.from_month!=='string'||typeof args.to_month!=='string'||!/^\d{4}-(0[1-9]|1[0-2])-01$/.test(args.from_month)||!/^\d{4}-(0[1-9]|1[0-2])-01$/.test(args.to_month)||args.to_month<args.from_month||(args.allocation_unit_id!==undefined&&args.allocation_unit_id!==null&&!UUID.test(args.allocation_unit_id)))return send(res,200,error(id,-32602,'Invalid monthly budget report request'));
  rpc='portal_mcp_monthly_budget_report';params={p_from_month:args.from_month,p_to_month:args.to_month,p_allocation_unit_id:args.allocation_unit_id||null,p_mode:args.mode||'summary'};break;
 case 'get_financial_forecast_report':
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if(Object.keys(args).some(k=>!['report_id','school_year','as_of_month','allocation_unit_id','balance_basis','scenario','mode'].includes(k))||!['R09','R10'].includes(args.report_id)||typeof args.school_year!=='string'||!/^(SY-)?[0-9]{4}-[0-9]{4}$/.test(args.school_year)||typeof args.as_of_month!=='string'||!/^\d{4}-(0[1-9]|1[0-2])-01$/.test(args.as_of_month)||(args.allocation_unit_id!==undefined&&args.allocation_unit_id!==null&&!UUID.test(args.allocation_unit_id))||(args.balance_basis!==undefined&&!['ZERO','ACTUAL'].includes(args.balance_basis))||(args.scenario!==undefined&&!['BASE','CONSERVATIVE','OPTIMISTIC'].includes(args.scenario))||(args.mode!==undefined&&!['summary','detailed','audit'].includes(args.mode)))return send(res,200,error(id,-32602,'Invalid financial forecast report request'));
  rpc='portal_mcp_financial_forecast_report';params={p_report_id:args.report_id,p_school_year:args.school_year,p_as_of_month:args.as_of_month,p_allocation_unit_id:args.allocation_unit_id||null,p_balance_basis:args.balance_basis||'ZERO',p_scenario:args.scenario||'BASE',p_mode:args.mode||'summary'};break;
 case 'get_workforce_reports':
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if(Object.keys(args).some(k=>!['report_id','from_month','to_month','daycare_ids','employee_id','mode'].includes(k))||!['R06','R07','R08'].includes(args.report_id)||typeof args.from_month!=='string'||typeof args.to_month!=='string'||!/^\d{4}-(0[1-9]|1[0-2])-01$/.test(args.from_month)||!/^\d{4}-(0[1-9]|1[0-2])-01$/.test(args.to_month)||args.to_month<args.from_month||(args.mode!==undefined&&!['summary','detailed','audit'].includes(args.mode))||(args.daycare_ids!==undefined&&(!Array.isArray(args.daycare_ids)||args.daycare_ids.length>100||args.daycare_ids.some(v=>!UUID.test(v))))||(args.employee_id!==undefined&&args.employee_id!==null&&!UUID.test(args.employee_id))||(args.report_id==='R08'&&!UUID.test(args.employee_id||'')))return send(res,200,error(id,-32602,'Invalid workforce report request'));
  rpc='portal_mcp_workforce_reports';params={p_report_id:args.report_id,p_from_month:args.from_month,p_to_month:args.to_month,p_daycare_ids:args.daycare_ids||null,p_employee_id:args.employee_id||null,p_mode:args.mode||'summary'};break;
 case 'preview_employee_budget_allocation':
  if(Object.keys(args).some(k=>!['employee_id','allocation_unit_id','budget_category_id','allocation_percent','effective_from','effective_to','source_provenance','idempotency_key'].includes(k))||!UUID.test(args.employee_id||'')||!UUID.test(args.allocation_unit_id||'')||!UUID.test(args.budget_category_id||'')||typeof args.allocation_percent!=='number'||args.allocation_percent<=0||args.allocation_percent>100||typeof args.effective_from!=='string'||Number.isNaN(Date.parse(args.effective_from))||(args.effective_to!==undefined&&args.effective_to!==null&&(typeof args.effective_to!=='string'||Number.isNaN(Date.parse(args.effective_to))))||!args.source_provenance||typeof args.source_provenance!=='object'||Array.isArray(args.source_provenance)||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8||args.idempotency_key.length>200)return send(res,200,error(id,-32602,'Invalid employee budget allocation Preview'));
  rpc='portal_mcp_preview_employee_budget_allocation';params={p_employee_id:args.employee_id,p_allocation_unit_id:args.allocation_unit_id,p_budget_category_id:args.budget_category_id,p_percent:args.allocation_percent,p_effective_from:args.effective_from,p_effective_to:args.effective_to||null,p_source_provenance:args.source_provenance,p_idempotency_key:args.idempotency_key.trim()};break;
 case 'request_employee_budget_allocation_approval':
  if(Object.keys(args).length!==2||!UUID.test(args.batch_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,'Invalid employee allocation approval request'));
  rpc='portal_mcp_request_employee_budget_allocation_approval';params={p_batch_id:args.batch_id,p_reason:args.reason.trim()};break;
 case 'commit_employee_budget_allocation':
  if(Object.keys(args).length!==3||!UUID.test(args.batch_id||'')||!UUID.test(args.approval_id||'')||!Number.isInteger(args.expected_row_version)||args.expected_row_version<1)return send(res,200,error(id,-32602,'Invalid employee allocation commit request'));
  rpc='portal_mcp_commit_employee_budget_allocation';params={p_batch_id:args.batch_id,p_approval_id:args.approval_id,p_expected_row_version:args.expected_row_version};break;
 case 'get_employee_budget_allocation_batch':
  if(Object.keys(args).length!==1||!UUID.test(args.batch_id||''))return send(res,200,error(id,-32602,'Invalid employee allocation batch ID'));
  rpc='portal_mcp_get_employee_budget_allocation_batch';params={p_batch_id:args.batch_id};break;
 case 'preview_department_expense_policies':
  if(Object.keys(args).length!==3||!Array.isArray(args.policies)||args.policies.length<1||args.policies.length>100||args.policies.some(p=>!p||typeof p!=='object'||Array.isArray(p)||Object.keys(p).some(k=>!['allocation_unit_id','source_type_code','expense_treatment','effective_from','effective_to','notes'].includes(k))||!UUID.test(p.allocation_unit_id||'')||p.expense_treatment!=='INTENTIONALLY_NON_BUDGETED')||!args.source_provenance||typeof args.source_provenance!=='object'||Array.isArray(args.source_provenance)||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8||args.idempotency_key.length>200)return send(res,200,error(id,-32602,'Invalid department expense policy Preview'));
  rpc='portal_mcp_preview_department_expense_policies';params={p_policies:args.policies,p_source_provenance:args.source_provenance,p_idempotency_key:args.idempotency_key.trim()};break;
 case 'request_department_expense_policy_approval':
  if(Object.keys(args).length!==2||!UUID.test(args.batch_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,'Invalid department expense policy approval request'));
  rpc='portal_mcp_request_department_expense_policy_approval';params={p_batch_id:args.batch_id,p_reason:args.reason.trim()};break;
 case 'commit_department_expense_policies':
  if(Object.keys(args).length!==3||!UUID.test(args.batch_id||'')||!UUID.test(args.approval_id||'')||!Number.isInteger(args.expected_row_version)||args.expected_row_version<1)return send(res,200,error(id,-32602,'Invalid department expense policy commit request'));
  rpc='portal_mcp_commit_department_expense_policies';params={p_batch_id:args.batch_id,p_approval_id:args.approval_id,p_expected_row_version:args.expected_row_version};break;
 case 'get_department_expense_policy_batch':
  if(Object.keys(args).length!==1||!UUID.test(args.batch_id||''))return send(res,200,error(id,-32602,'Invalid department expense policy batch ID'));
  rpc='portal_mcp_get_department_expense_policy_batch';params={p_batch_id:args.batch_id};break;
 case 'read_calculation_rule':
  if(Object.keys(args).some(k=>!['rule_key','version'].includes(k))||!UUID.test(args.rule_key||'')||(args.version!==undefined&&(!Number.isInteger(args.version)||args.version<1)))return send(res,200,error(id,-32602,'Invalid rule identity'));
  rpc='portal_mcp_read_calculation_rule';params={p_rule_key:args.rule_key,p_version:args.version||null};break;
 case 'preview_calculation_rule':
  if(Object.keys(args).length!==2||!args.payload||typeof args.payload!=='object'||Array.isArray(args.payload)||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8||args.idempotency_key.length>160)return send(res,200,error(id,-32602,'Rule Preview requires one payload and an idempotency key'));
  rpc='portal_mcp_preview_calculation_rule';params={p_payload:args.payload,p_idempotency_key:args.idempotency_key.trim()};break;
 case 'request_calculation_rule_approval':
  if(Object.keys(args).length!==2||!UUID.test(args.batch_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,'Invalid rule approval request'));
  rpc='portal_mcp_request_calculation_rule_approval';params={p_batch_id:args.batch_id,p_reason:args.reason.trim()};break;
 case 'commit_calculation_rule':
  if(Object.keys(args).length!==3||!UUID.test(args.batch_id||'')||!UUID.test(args.approval_id||'')||!Number.isInteger(args.expected_batch_version)||args.expected_batch_version<1)return send(res,200,error(id,-32602,'Invalid rule commit'));
  rpc='portal_mcp_commit_rule_instruction';params={p_batch_id:args.batch_id,p_approval_id:args.approval_id,p_expected_batch_version:args.expected_batch_version};break;
 case 'get_calculation_rule_batch':
  if(Object.keys(args).length!==1||!UUID.test(args.batch_id||''))return send(res,200,error(id,-32602,'Invalid rule batch'));
  rpc='portal_mcp_get_calculation_rule_batch';params={p_batch_id:args.batch_id};break;
 case 'preview_rule_applicability':
  if(Object.keys(args).length!==2||!args.payload||typeof args.payload!=='object'||Array.isArray(args.payload)||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8)return send(res,200,error(id,-32602,'Invalid applicability Preview'));
  rpc='portal_mcp_preview_rule_applicability';params={p_payload:args.payload,p_idempotency_key:args.idempotency_key.trim()};break;
 case 'request_rule_applicability_approval':
  if(Object.keys(args).length!==2||!UUID.test(args.batch_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3)return send(res,200,error(id,-32602,'Invalid applicability approval'));
  rpc='portal_mcp_request_rule_applicability_approval';params={p_batch_id:args.batch_id,p_reason:args.reason.trim()};break;
 case 'commit_rule_applicability':
  if(Object.keys(args).length!==3||!UUID.test(args.batch_id||'')||!UUID.test(args.approval_id||'')||!Number.isInteger(args.expected_batch_version))return send(res,200,error(id,-32602,'Invalid applicability commit'));
  rpc='portal_mcp_commit_rule_applicability';params={p_batch_id:args.batch_id,p_approval_id:args.approval_id,p_expected_batch_version:args.expected_batch_version};break;
 case 'preview_rule_override':
  if(Object.keys(args).length!==2||!args.payload||typeof args.payload!=='object'||Array.isArray(args.payload)||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8)return send(res,200,error(id,-32602,'Invalid override Preview'));
  rpc='portal_mcp_preview_rule_override';params={p_payload:args.payload,p_idempotency_key:args.idempotency_key.trim()};break;
 case 'request_rule_override_approval':
  if(Object.keys(args).length!==2||!UUID.test(args.batch_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3)return send(res,200,error(id,-32602,'Invalid override approval'));
  rpc='portal_mcp_request_rule_override_approval';params={p_batch_id:args.batch_id,p_reason:args.reason.trim()};break;
 case 'commit_rule_override':
  if(Object.keys(args).length!==3||!UUID.test(args.batch_id||'')||!UUID.test(args.approval_id||'')||!Number.isInteger(args.expected_batch_version))return send(res,200,error(id,-32602,'Invalid override commit'));
  rpc='portal_mcp_commit_rule_override';params={p_batch_id:args.batch_id,p_approval_id:args.approval_id,p_expected_batch_version:args.expected_batch_version};break;
 case 'read_calculation_result':
  if(Object.keys(args).length!==1||!UUID.test(args.calculation_result_id||''))return send(res,200,error(id,-32602,'Invalid calculation result'));
  rpc='portal_mcp_read_calculation_result';params={p_result_id:args.calculation_result_id};break;
 case 'resolve_calculation_rule':
  if(Object.keys(args).length!==3||typeof args.rule_type!=='string'||args.rule_type.length>80||typeof args.effective_date!=='string'||Number.isNaN(Date.parse(args.effective_date))||!args.runtime_context||typeof args.runtime_context!=='object'||Array.isArray(args.runtime_context))return send(res,200,error(id,-32602,'Invalid rule resolution request'));
  rpc='portal_mcp_resolve_calculation_rule';params={p_rule_type:args.rule_type,p_effective_date:args.effective_date,p_runtime_context:args.runtime_context};break;
 case 'execute_calculation_rule':
  if(Object.keys(args).some(k=>!['rule_type','effective_date','runtime_context','inputs','input_source_evidence','result_mode'].includes(k))||typeof args.rule_type!=='string'||typeof args.effective_date!=='string'||Number.isNaN(Date.parse(args.effective_date))||!args.runtime_context||typeof args.runtime_context!=='object'||Array.isArray(args.runtime_context)||!args.inputs||typeof args.inputs!=='object'||Array.isArray(args.inputs)||!args.input_source_evidence||typeof args.input_source_evidence!=='object'||Array.isArray(args.input_source_evidence)||(args.result_mode!==undefined&&!['CURRENT_RECALCULATION','HISTORICAL_LOCKED'].includes(args.result_mode)))return send(res,200,error(id,-32602,'Invalid governed calculation request'));
  rpc='portal_mcp_execute_calculation_rule';params={p_rule_type:args.rule_type,p_effective_date:args.effective_date,p_runtime_context:args.runtime_context,p_inputs:args.inputs,p_input_source_evidence:args.input_source_evidence,p_result_mode:args.result_mode||'CURRENT_RECALCULATION'};break;
 case 'list_daycares':
  if(Object.keys(args).length)return send(res,200,error(id,-32602,'Unexpected arguments'));
  rpc='portal_mcp_list_daycares';params={};break;
 case 'staff_by_daycare':
  if(Object.keys(args).length!==1||!UUID.test(args.daycare_id||''))return send(res,200,error(id,-32602,'Invalid daycare ID'));
  rpc='portal_mcp_staff_by_daycare';params={requested_daycare_id:args.daycare_id};break;
 case 'search_daycares':
  if(Object.keys(args).some(k=>!['search','limit','offset'].includes(k))||(args.search!==undefined&&(typeof args.search!=='string'||args.search.length>120))||(args.limit!==undefined&&(!Number.isInteger(args.limit)||args.limit<1||args.limit>100))||(args.offset!==undefined&&(!Number.isInteger(args.offset)||args.offset<0)))return send(res,200,error(id,-32602,'Invalid daycare search'));
  rpc='portal_mcp_search_daycares';params={p_search:args.search||null,p_limit:args.limit||25,p_offset:args.offset||0};break;
 case 'preview_daycare_import':
  if(Object.keys(args).some(k=>!['rows','source_name','idempotency_key'].includes(k))||!Array.isArray(args.rows)||args.rows.length<1||args.rows.length>100||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8||args.idempotency_key.length>160)return send(res,200,error(id,-32602,'Daycare preview requires 1-100 rows and an idempotency key'));
  rpc='portal_mcp_preview_daycare_import';params={p_rows:args.rows,p_source_name:args.source_name||'ChatGPT',p_idempotency_key:args.idempotency_key.trim()};break;
 case 'request_daycare_import_approval':
  if(Object.keys(args).length!==2||!UUID.test(args.batch_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,'Invalid daycare approval request'));
  rpc='portal_mcp_request_daycare_import_approval';params={p_batch_id:args.batch_id,p_reason:args.reason.trim()};break;
 case 'commit_daycare_import':
  if(Object.keys(args).length!==2||!UUID.test(args.batch_id||'')||!UUID.test(args.approval_id||''))return send(res,200,error(id,-32602,'Invalid daycare commit'));
  rpc='portal_mcp_commit_daycare_import';params={p_batch_id:args.batch_id,p_approval_id:args.approval_id};break;
 case 'data_capabilities':
  if(Object.keys(args).length)return send(res,200,error(id,-32602,'Unexpected arguments'));
  rpc='portal_mcp_data_capabilities';params={};break;
 case 'search_operational_data':
  if(!['employees','banking','payments','payroll'].includes(args.domain)||Object.keys(args).some(k=>!['domain','search','limit','offset'].includes(k))||(args.search!==undefined&&(typeof args.search!=='string'||args.search.length>120))||(args.limit!==undefined&&(!Number.isInteger(args.limit)||args.limit<1||args.limit>100))||(args.offset!==undefined&&(!Number.isInteger(args.offset)||args.offset<0||args.offset>10000)))return send(res,200,error(id,-32602,'Invalid operational search'));
  if(args.domain==='payroll'){rpc='portal_mcp_search_records';params={p_entity:'payroll_records',p_search:args.search||null,p_limit:args.limit||25,p_offset:args.offset||0};}
  else {rpc='portal_mcp_search_operational_data';params={p_domain:args.domain,p_search:args.search||null,p_limit:args.limit||25,p_offset:args.offset||0};}break;
 case 'analyze_operational_data':
  if(Object.keys(args).length!==1||!['employees','banking','payments','payroll'].includes(args.domain))return send(res,200,error(id,-32602,'Invalid analysis domain'));
  rpc='portal_mcp_analyze_operational_data';params={p_domain:args.domain};break;
 case 'find_employee_duplicates':
  if(Object.keys(args).length!==1||!args.employee||typeof args.employee!=='object'||Array.isArray(args.employee)||Object.keys(args.employee).some(k=>!['employee_code','national_id','email','phone'].includes(k)))return send(res,200,error(id,-32602,'Invalid employee duplicate request'));
  rpc='portal_mcp_find_employee_duplicates';params={p_employee:args.employee};break;
 case 'create_employee':
  if(Object.keys(args).length!==1||!args.employee||typeof args.employee!=='object'||Array.isArray(args.employee))return send(res,200,error(id,-32602,'Invalid employee'));
  rpc='portal_mcp_create_employee';params={p_employee:args.employee};break;
 case 'update_employee':
  if(Object.keys(args).length!==3||!UUID.test(args.employee_id||'')||!Number.isInteger(args.expected_row_version)||args.expected_row_version<1||!args.patch||typeof args.patch!=='object'||Array.isArray(args.patch)||!Object.keys(args.patch).length)return send(res,200,error(id,-32602,'Invalid employee update'));
  rpc='portal_mcp_update_employee';params={p_employee_id:args.employee_id,p_patch:args.patch,p_expected_row_version:args.expected_row_version};break;
 case 'import_employees':
  if(Object.keys(args).some(k=>!['rows','source_name'].includes(k))||!Array.isArray(args.rows)||args.rows.length<1||args.rows.length>100||(args.source_name!==undefined&&(typeof args.source_name!=='string'||args.source_name.length>120)))return send(res,200,error(id,-32602,'Employee import requires 1-100 rows'));
  rpc='portal_mcp_import_employees';params={p_rows:args.rows,p_source_name:args.source_name||'MCP'};break;
 case 'operational_catalog':
  if(Object.keys(args).length)return send(res,200,error(id,-32602,'Unexpected arguments'));
  rpc='portal_mcp_operational_contract_catalog';params={};break;
 case 'employee_profile':
  if(Object.keys(args).length!==1||!UUID.test(args.employee_id||''))return send(res,200,error(id,-32602,'Invalid employee ID'));
  rpc='portal_mcp_employee_profile';params={p_employee_id:args.employee_id};break;
 case 'preview_operational_changes':
  if(args.contract_version!=='1.0.0'||Object.keys(args).some(k=>!['contract_version','rows','source_name','source_provenance','idempotency_key'].includes(k))||!Array.isArray(args.rows)||args.rows.length<1||args.rows.length>1000||!args.source_provenance||typeof args.source_provenance!=='object'||Array.isArray(args.source_provenance)||Object.keys(args.source_provenance).length<1||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8||args.idempotency_key.length>160)return send(res,200,error(id,-32602,args.contract_version?'Operational preview requires contract_version 1.0.0, 1-1000 rows, source provenance, and an idempotency key':'VERSION_MISMATCH'));
  const correctionRows=args.rows.some(r=>{
   if(!r||typeof r!=='object')return false;
   const operation=typeof r.operation==='string'?r.operation.toUpperCase():typeof r.op==='string'?r.op.toUpperCase():'';
   if(['CREATE','INSERT','IMPORT'].includes(operation))return false;
   return ['UPDATE','PATCH','DELETE','CORRECTION'].includes(operation)||(r.record_id&&r.values&&typeof r.values==='object');
  });
  if(correctionRows){
   const reason=typeof args.source_provenance.reason==='string'?args.source_provenance.reason:args.source_provenance.correction_reason;
   if(typeof reason!=='string'||reason.trim().length<3||!Array.isArray(args.source_provenance.affected_records)||typeof args.source_provenance.historical_impact!=='string'||!args.source_provenance.historical_impact.trim())return send(res,200,error(id,-32602,'Correction reason, affected records, and historical impact are required'));
  }
  if(args.rows.some(r=>r?.entity==='employees'&&r?.record_id&&r?.values&&['employee_code','national_id','first_name','last_name'].some(k=>Object.prototype.hasOwnProperty.call(r.values,k)))&&args.source_provenance.enhanced_confirmation!==true)return send(res,200,error(id,-32602,'Enhanced confirmation is required for identity-sensitive employee corrections'));
  rpc='portal_mcp_preview_operational_changes';params={p_contract_version:args.contract_version,p_rows:args.rows,p_source_name:args.source_name||'ChatGPT',p_source_provenance:args.source_provenance,p_idempotency_key:args.idempotency_key.trim()};break;
 case 'preview_bank_source_registration': {
  const allowed=new Set(['contract_version','files','idempotency_key']);
  const validFile=f=>f&&typeof f==='object'&&!Array.isArray(f)&&Object.keys(f).every(k=>['source_file_name','source_file_sha256','source_sheet_name','reporting_month','source_fingerprint','rows'].includes(k))&&typeof f.source_file_name==='string'&&f.source_file_name.length>0&&f.source_file_name.length<=500&&/^[0-9a-f]{64}$/.test(f.source_file_sha256||'')&&typeof f.source_sheet_name==='string'&&f.source_sheet_name.length>0&&f.source_sheet_name.length<=200&&/^\d{4}-\d{2}-01$/.test(f.reporting_month||'')&&typeof f.source_fingerprint==='string'&&f.source_fingerprint.length>=8&&Array.isArray(f.rows)&&f.rows.length>=1&&f.rows.length<=2000&&f.rows.every(row=>row&&typeof row==='object'&&!Array.isArray(row)&&Object.keys(row).every(k=>['original_row','source_record_id','source_fingerprint','payload'].includes(k))&&Number.isInteger(row.original_row)&&row.original_row>=1&&typeof row.source_fingerprint==='string'&&row.source_fingerprint.length>=8&&row.payload&&typeof row.payload==='object'&&!Array.isArray(row.payload));
  if(args.contract_version!=='1.0.0'||Object.keys(args).some(k=>!allowed.has(k))||!Array.isArray(args.files)||args.files.length<1||args.files.length>20||!args.files.every(validFile)||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8||args.idempotency_key.length>160)return send(res,200,error(id,-32602,args.contract_version?'Invalid governed bank source registration':'VERSION_MISMATCH'));
  const rows=args.files.map(file=>({entity:'bank_source_files',values:file}));
  const sourceProvenance={source_system:'BANK_FILE',reporting_months:[...new Set(args.files.map(file=>file.reporting_month))],files:args.files.map(file=>({source_file_name:file.source_file_name,source_file_sha256:file.source_file_sha256,source_fingerprint:file.source_fingerprint,row_count:file.rows.length}))};
  rpc='portal_mcp_preview_operational_changes';params={p_contract_version:args.contract_version,p_rows:rows,p_source_name:'Governed bank source registration',p_source_provenance:sourceProvenance,p_idempotency_key:args.idempotency_key.trim()};break;
 }
 case 'request_operational_approval':
  if(Object.keys(args).length!==3||args.contract_version!=='1.0.0'||!UUID.test(args.batch_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,args.contract_version?'Invalid operational approval request':'VERSION_MISMATCH'));
  rpc='portal_mcp_request_operational_approval';params={p_contract_version:args.contract_version,p_batch_id:args.batch_id,p_reason:args.reason.trim()};break;
 case 'commit_operational_changes':
  if(Object.keys(args).length!==3||args.contract_version!=='1.0.0'||!UUID.test(args.batch_id||'')||!UUID.test(args.approval_id||''))return send(res,200,error(id,-32602,args.contract_version?'Invalid operational commit':'VERSION_MISMATCH'));
  rpc='portal_mcp_commit_operational_changes_v1';params={p_batch_id:args.batch_id,p_approval_id:args.approval_id,p_contract_version:args.contract_version};break;
 case 'get_operational_batch':
  if(Object.keys(args).length!==1||!UUID.test(args.batch_id||''))return send(res,200,error(id,-32602,'Invalid operational batch'));
  rpc='portal_mcp_get_operational_batch';params={p_batch_id:args.batch_id};break;
 case 'get_operational_batch_status':
  if(Object.keys(args).length!==1||!UUID.test(args.batch_id||''))return send(res,200,error(id,-32602,'Invalid operational batch status request'));
  rpc='portal_mcp_get_operational_batch_status';params={p_batch_id:args.batch_id};break;
 case 'get_operational_batch_page':
  if(Object.keys(args).some(k=>!['batch_id','detail_type','limit','cursor'].includes(k))||!UUID.test(args.batch_id||'')||!['staged_rows','committed_records','record_audit','authorization_audit','source_lineage','discrepancies'].includes(args.detail_type)||(args.limit!==undefined&&(!Number.isInteger(args.limit)||args.limit<1||args.limit>100))||(args.cursor!==undefined&&args.cursor!==null&&(typeof args.cursor!=='string'||args.cursor.length>500)))return send(res,200,error(id,-32602,'Invalid operational batch page request'));
  rpc='portal_mcp_get_operational_batch_page';params={p_batch_id:args.batch_id,p_detail_type:args.detail_type,p_limit:args.limit||25,p_cursor:args.cursor||null};break;
 case 'portal_mcp_list_operational_exceptions':
  if(Object.keys(args).some(k=>!['batch_id','entity_domain','reporting_month','related_daycare_id','related_child_id','related_employee_id','status','exception_type','limit','offset'].includes(k))||(['batch_id','related_daycare_id','related_child_id','related_employee_id'].some(k=>args[k]!==undefined&&!UUID.test(args[k])))||(args.reporting_month!==undefined&&(typeof args.reporting_month!=='string'||Number.isNaN(Date.parse(args.reporting_month))))||(args.limit!==undefined&&(!Number.isInteger(args.limit)||args.limit<1||args.limit>500))||(args.offset!==undefined&&(!Number.isInteger(args.offset)||args.offset<0)))return send(res,200,error(id,-32602,'Invalid exception filters'));
  rpc='portal_mcp_list_operational_exceptions';params={p_batch_id:args.batch_id||null,p_entity_domain:args.entity_domain||null,p_reporting_month:args.reporting_month||null,p_related_daycare_id:args.related_daycare_id||null,p_related_child_id:args.related_child_id||null,p_related_employee_id:args.related_employee_id||null,p_status:args.status||null,p_exception_type:args.exception_type||null,p_limit:args.limit||100,p_offset:args.offset||0};break;
 case 'portal_mcp_operational_exception_summary':
  if(Object.keys(args).some(k=>!['canonical_domain','exception_subtype','school_year_id','reporting_month','related_daycare_id','status'].includes(k))||(['school_year_id','related_daycare_id'].some(k=>args[k]!==undefined&&!UUID.test(args[k])))||(args.reporting_month!==undefined&&(typeof args.reporting_month!=='string'||Number.isNaN(Date.parse(args.reporting_month)))))return send(res,200,error(id,-32602,'Invalid exception summary filters'));
  rpc='portal_mcp_operational_exception_summary';params={p_canonical_domain:args.canonical_domain||null,p_exception_subtype:args.exception_subtype||null,p_school_year_id:args.school_year_id||null,p_reporting_month:args.reporting_month||null,p_related_daycare_id:args.related_daycare_id||null,p_status:args.status||null};break;
 case 'portal_mcp_get_operational_exception':
  if(Object.keys(args).length!==1||!UUID.test(args.exception_id||''))return send(res,200,error(id,-32602,'Invalid exception ID'));
  rpc='portal_mcp_get_operational_exception';params={p_exception_id:args.exception_id};break;
 case 'portal_mcp_register_batch_exceptions':
  if(Object.keys(args).length!==1||!UUID.test(args.batch_id||''))return send(res,200,error(id,-32602,'Invalid exception batch ID'));
  rpc='portal_mcp_register_batch_exceptions';params={p_batch_id:args.batch_id};break;
 case 'portal_mcp_resolve_operational_exception':
  if(Object.keys(args).some(k=>!['exception_id','manual_decision','resolution_note','resolution_batch_id','evidence_payload'].includes(k))||!UUID.test(args.exception_id||'')||typeof args.manual_decision!=='string'||!args.manual_decision.trim()||typeof args.resolution_note!=='string'||!args.resolution_note.trim()||(args.resolution_batch_id!==undefined&&args.resolution_batch_id!==null&&!UUID.test(args.resolution_batch_id))||(args.evidence_payload!==undefined&&(typeof args.evidence_payload!=='object'||Array.isArray(args.evidence_payload))))return send(res,200,error(id,-32602,'Invalid exception resolution'));
  rpc='portal_mcp_resolve_operational_exception';params={p_exception_id:args.exception_id,p_manual_decision:args.manual_decision.trim(),p_resolution_note:args.resolution_note.trim(),p_resolution_batch_id:args.resolution_batch_id||null,p_evidence_payload:args.evidence_payload||{}};break;
 case 'list_operational_batches':
  if(Object.keys(args).some(k=>!['entity','month','status','source','limit','offset'].includes(k))||(args.entity!==undefined&&(typeof args.entity!=='string'||!/^[a-z_]{1,80}$/i.test(args.entity)))||(args.month!==undefined&&(typeof args.month!=='string'||Number.isNaN(Date.parse(args.month))))||(args.status!==undefined&&!['READY','CONFLICTS','COMMITTED'].includes(args.status))||(args.source!==undefined&&(typeof args.source!=='string'||args.source.length>120))||(args.limit!==undefined&&(!Number.isInteger(args.limit)||args.limit<1||args.limit>100))||(args.offset!==undefined&&(!Number.isInteger(args.offset)||args.offset<0||args.offset>10000)))return send(res,200,error(id,-32602,'Invalid operational batch filters'));
  rpc='portal_mcp_list_operational_batches';params={p_entity:args.entity||null,p_month:args.month||null,p_status:args.status||null,p_source:args.source||null,p_limit:args.limit||25,p_offset:args.offset||0};break;
 case 'register_source_evidence_bundle': {
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if(Object.keys(args).some(k=>!['task_id','operation_id','idempotency_key','encoding','bundle_base64'].includes(k))||typeof args.task_id!=='string'||args.task_id.trim().length<8||args.task_id.length>200||!UUID.test(args.operation_id||'')||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8||args.idempotency_key.length>160||args.encoding!=='gzip+base64'||typeof args.bundle_base64!=='string'||args.bundle_base64.length<16||args.bundle_base64.length>5000000)return send(res,200,error(id,-32602,'Invalid compressed source-evidence bundle'));
  let bundle;
  try {
   const raw=zlib.gunzipSync(Buffer.from(args.bundle_base64,'base64'));
   if(raw.length>20000000) return send(res,200,error(id,-32602,'Decompressed source-evidence bundle exceeds 20MB'));
   bundle=JSON.parse(raw.toString('utf8'));
  } catch(e) { return send(res,200,error(id,-32602,'Invalid gzip+base64 source-evidence bundle')); }
  if(!bundle||!Array.isArray(bundle.source_batches)||!Array.isArray(bundle.source_rows)||bundle.source_batches.length<1||bundle.source_rows.length<1||bundle.source_rows.length>20000)return send(res,200,error(id,-32602,'Bundle must contain source_batches and source_rows'));
  rpc='portal_mcp_register_source_evidence';params={p_task_id:args.task_id.trim(),p_operation_id:args.operation_id,p_idempotency_key:args.idempotency_key.trim(),p_source_batches:bundle.source_batches,p_source_rows:bundle.source_rows};break;
 }
 case 'resolve_source_lineage':
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if(Object.keys(args).some(k=>!['task_id','operation_id','idempotency_key','target_batch_id','source_system','source_file'].includes(k))||typeof args.task_id!=='string'||args.task_id.trim().length<8||args.task_id.length>200||!UUID.test(args.operation_id||'')||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8||args.idempotency_key.length>160||!UUID.test(args.target_batch_id||'')||(args.source_system!==undefined&&(typeof args.source_system!=='string'||args.source_system.length>120))||(args.source_file!==undefined&&(typeof args.source_file!=='string'||args.source_file.length>500)))return send(res,200,error(id,-32602,'Invalid source lineage resolution request'));
  rpc='portal_mcp_resolve_source_lineage';params={p_task_id:args.task_id.trim(),p_operation_id:args.operation_id,p_idempotency_key:args.idempotency_key.trim(),p_target_batch_id:args.target_batch_id,p_source_system:args.source_system||null,p_source_file:args.source_file||null};break;
 case 'register_source_evidence':
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if(Object.keys(args).some(k=>!['task_id','operation_id','idempotency_key','source_batches','source_rows'].includes(k))||typeof args.task_id!=='string'||args.task_id.trim().length<8||args.task_id.length>200||!UUID.test(args.operation_id||'')||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8||args.idempotency_key.length>160||!Array.isArray(args.source_batches)||args.source_batches.length<1||args.source_batches.length>20||!Array.isArray(args.source_rows)||args.source_rows.length<1||args.source_rows.length>2000)return send(res,200,error(id,-32602,'Source evidence registration requires task, operation, idempotency key, source batches, and source rows'));
  if(args.source_batches.some(b=>!b||typeof b!=='object'||!b.source_batch_id||!b.source_file||!b.source_domain||!b.source_file_fingerprint)||args.source_rows.some(r=>!r||typeof r!=='object'||!r.source_batch_id||!Number.isInteger(r.source_row_number)||r.source_row_number<1||!r.row_fingerprint||r.original_payload===undefined))return send(res,200,error(id,-32602,'Every source batch and source row requires preserved identity, fingerprint, and payload'));
  rpc='portal_mcp_register_source_evidence';params={p_task_id:args.task_id.trim(),p_operation_id:args.operation_id,p_idempotency_key:args.idempotency_key.trim(),p_source_batches:args.source_batches,p_source_rows:args.source_rows};break;
 case 'get_bank_report_preparation_policy':
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if(Object.keys(args).length)return send(res,200,error(id,-32602,'Unexpected arguments'));
  rpc='portal_bank_report_preparation_policy';params={};break;
 case 'production_inventory_scan':
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if(Object.keys(args).length!==1||args.project_id!=='vyyfuaqmbxvfqgbfqooc')return send(res,200,error(id,-32602,'Invalid Production project'));
  rpc='portal_director_production_inventory_scan';params={p_project_id:'vyyfuaqmbxvfqgbfqooc'};break;
 case 'preview_lineage_reconciliation':
  if(!isDirector||Object.keys(args).length!==3||typeof args.task_id!=='string'||!Array.isArray(args.batch_ids)||args.batch_ids.length!==2||!args.batch_ids.every(x=>UUID.test(x))||typeof args.idempotency_key!=='string'||args.idempotency_key.length<8)return send(res,200,error(id,-32602,'Invalid lineage reconciliation Preview'));
  rpc='portal_mcp_preview_lineage_reconciliation';params={p_task_id:args.task_id,p_batch_ids:args.batch_ids,p_idempotency_key:args.idempotency_key};break;
 case 'request_lineage_reconciliation_approval':
  if(!isDirector||Object.keys(args).length!==2||!UUID.test(args.operation_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3)return send(res,200,error(id,-32602,'Invalid lineage reconciliation approval'));
  rpc='portal_mcp_request_lineage_reconciliation_approval';params={p_operation_id:args.operation_id,p_reason:args.reason.trim()};break;
 case 'commit_lineage_reconciliation':
  if(!isDirector||Object.keys(args).length!==2||!UUID.test(args.operation_id||'')||!UUID.test(args.approval_id||''))return send(res,200,error(id,-32602,'Invalid lineage reconciliation commit'));
  rpc='portal_mcp_commit_lineage_reconciliation';params={p_operation_id:args.operation_id,p_approval_id:args.approval_id};break;
 case 'search_operational_records':
  if(Object.keys(args).some(k=>!['entity','search','limit','offset'].includes(k))||typeof args.entity!=='string'||!/^[a-z_]{1,80}$/.test(args.entity)||(args.search!==undefined&&(typeof args.search!=='string'||args.search.length>120))||(args.limit!==undefined&&(!Number.isInteger(args.limit)||args.limit<1||args.limit>100))||(args.offset!==undefined&&(!Number.isInteger(args.offset)||args.offset<0||args.offset>10000)))return send(res,200,error(id,-32602,'Invalid operational record search'));
  rpc='portal_mcp_search_records';params={p_entity:args.entity,p_search:args.search||null,p_limit:args.limit||25,p_offset:args.offset||0};break;
 case 'get_operational_record':
  if(Object.keys(args).length!==2||typeof args.entity!=='string'||!/^[a-z_]{1,80}$/.test(args.entity)||!UUID.test(args.record_id||''))return send(res,200,error(id,-32602,'Invalid operational record request'));
  rpc='portal_mcp_get_record';params={p_entity:args.entity,p_record_id:args.record_id};break;
 case 'operational_report':
  if(Object.keys(args).length)return send(res,200,error(id,-32602,'Unexpected arguments'));
  rpc='portal_mcp_operational_report';params={};break;
 case 'get_tuition_collection_status':
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if(Object.keys(args).some(k=>!['from_month','to_month','daycare_id','child_id','classroom_id','mode','limit','offset'].includes(k))||typeof args.from_month!=='string'||typeof args.to_month!=='string'||!/^\d{4}-(0[1-9]|1[0-2])-01$/.test(args.from_month)||!/^\d{4}-(0[1-9]|1[0-2])-01$/.test(args.to_month)||args.to_month<args.from_month||['daycare_id','child_id','classroom_id'].some(k=>args[k]!=null&&(typeof args[k]!=='string'||!UUID.test(args[k])))||(args.mode!==undefined&&!['summary','gaps','missing','classes','detail'].includes(args.mode))||(args.mode==='detail'&&!args.child_id)||(args.limit!==undefined&&(!Number.isInteger(args.limit)||args.limit<1||args.limit>100))||(args.offset!==undefined&&(!Number.isInteger(args.offset)||args.offset<0)))return send(res,200,error(id,-32602,'Invalid tuition collection status request'));
  rpc='portal_mcp_tuition_collection_status';params={p_from_month:args.from_month,p_to_month:args.to_month,p_daycare_id:args.daycare_id||null,p_child_id:args.child_id||null,p_classroom_id:args.classroom_id||null,p_mode:args.mode||'summary',p_limit:args.limit??50,p_offset:args.offset??0};break;
 case 'child_reconciliation':
  if(Object.keys(args).some(k=>!['month','daycare_id','child_id'].includes(k))||typeof args.month!=='string'||Number.isNaN(Date.parse(args.month))||(args.daycare_id!==undefined&&!UUID.test(args.daycare_id))||(args.child_id!==undefined&&!UUID.test(args.child_id)))return send(res,200,error(id,-32602,'Invalid child reconciliation request'));
  rpc='portal_mcp_child_reconciliation';params={p_month:args.month,p_daycare_id:args.daycare_id||null,p_child_id:args.child_id||null};break;
 case 'archive_operational_record':
  if(Object.keys(args).length!==5||typeof args.entity!=='string'||!/^[a-z_]{1,80}$/.test(args.entity)||!UUID.test(args.record_id||'')||!Number.isInteger(args.expected_row_version)||args.expected_row_version<1||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500||!UUID.test(args.approval_id||''))return send(res,200,error(id,-32602,'Invalid operational archive request'));
  rpc='portal_mcp_archive_operational_record';params={p_entity:args.entity,p_record_id:args.record_id,p_expected_row_version:args.expected_row_version,p_reason:args.reason.trim(),p_approval_id:args.approval_id};break;
 case 'create_policy':
  if(Object.keys(args).some(k=>!['title','category','body'].includes(k))||typeof args.title!=='string'||!args.title.trim()||args.title.length>200||(args.category!==undefined&&(typeof args.category!=='string'||args.category.length>120))||(args.body!==undefined&&(typeof args.body!=='string'||args.body.length>100000)))return send(res,200,error(id,-32602,'Invalid policy'));
  rpc='portal_mcp_create_policy';params={p_title:args.title,p_category:args.category||'כללי',p_body:args.body||''};break;
 case 'update_policy':
  if(Object.keys(args).length!==5||!UUID.test(args.document_id||'')||typeof args.title!=='string'||!args.title.trim()||args.title.length>200||typeof args.category!=='string'||args.category.length>120||typeof args.body!=='string'||args.body.length>100000||typeof args.expected_updated_at!=='string'||Number.isNaN(Date.parse(args.expected_updated_at)))return send(res,200,error(id,-32602,'Invalid policy update'));
  rpc='portal_mcp_update_policy';params={p_document_id:args.document_id,p_title:args.title,p_category:args.category,p_body:args.body,p_expected_updated_at:args.expected_updated_at};break;
 case 'request_policy_archive_approval':
  if(Object.keys(args).length!==2||!UUID.test(args.document_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,'Invalid approval request'));
  rpc='portal_request_approval';params={p_action_code:'POLICY.DELETE',p_resource_type:'POLICY',p_resource_id:args.document_id,p_payload:{document_id:args.document_id,reason:args.reason.trim()},p_reason:args.reason};break;
 case 'archive_policy':
  if(Object.keys(args).length!==3||!UUID.test(args.document_id||'')||!UUID.test(args.approval_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,'Invalid archive request'));
  rpc='portal_mcp_archive_policy';params={p_document_id:args.document_id,p_approval_id:args.approval_id,p_reason:args.reason};break;
 case 'request_bulk_policy_archive_approval':
  if(Object.keys(args).length!==2||!Array.isArray(args.document_ids)||args.document_ids.length<1||args.document_ids.length>50||new Set(args.document_ids).size!==args.document_ids.length||args.document_ids.some(v=>!UUID.test(v))||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,'Invalid bulk approval request'));
  rpc='portal_request_approval';params={p_action_code:'POLICY.BULK',p_resource_type:'POLICY',p_resource_id:null,p_payload:{document_ids:args.document_ids,reason:args.reason.trim()},p_reason:args.reason};break;
 case 'bulk_archive_policies':
  if(Object.keys(args).length!==3||!Array.isArray(args.document_ids)||args.document_ids.length<1||args.document_ids.length>50||new Set(args.document_ids).size!==args.document_ids.length||args.document_ids.some(v=>!UUID.test(v))||!UUID.test(args.approval_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,'Invalid bulk request'));
  rpc='portal_mcp_bulk_archive_policies';params={p_document_ids:args.document_ids,p_approval_id:args.approval_id,p_reason:args.reason};break;
 case 'upload_policy_file': {
  if(Object.keys(args).length!==4||!UUID.test(args.document_id||'')||typeof args.filename!=='string'||!args.filename.trim()||args.filename.length>120||!['application/pdf','image/png','image/jpeg','text/plain'].includes(args.content_type)||typeof args.base64!=='string'||args.base64.length>4194304||!/^[A-Za-z0-9+/]+={0,2}$/.test(args.base64))return send(res,200,error(id,-32602,'Invalid file'));
  const bytes=Buffer.from(args.base64,'base64');
  if(!bytes.length||bytes.length>3*1024*1024)return send(res,200,error(id,-32602,'File exceeds 3 MiB'));
  const safeName=args.filename.trim().replace(/[^A-Za-z0-9._-]+/g,'_').slice(0,120)||'attachment';
  const objectPath=`policy-attachments/${user.id}/${args.document_id}/${crypto.randomUUID()}-${safeName}`;
  try{
   await upload(objectPath,token,args.content_type,bytes);
   const result=await api('/rest/v1/rpc/portal_mcp_record_file',token,{p_document_id:args.document_id,p_object_path:objectPath.replace('policy-attachments/',''),p_size:bytes.length,p_content_type:args.content_type});
   return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:JSON.stringify(result)}],structuredContent:result,isError:false}});
  }catch(e){return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:e.status===403?'Permission denied':'Upload failed'}],isError:true}});}
 }
 case 'download_policy_file': {
  if(Object.keys(args).length!==1||typeof args.object_path!=='string'||args.object_path.length>500||args.object_path.startsWith('/')||args.object_path.includes('..')||!new RegExp('^'+user.id+'/[0-9a-f-]{36}/[0-9a-f-]{36}-[A-Za-z0-9._-]+$','i').test(args.object_path))return send(res,200,error(id,-32602,'Invalid object path'));
  try{
   const result=await download(args.object_path,token);
   return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:JSON.stringify(result)}],structuredContent:result,isError:false}});
  }catch(e){return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:e.status===403?'Permission denied':'Download failed'}],isError:true}});}
 }
 }
 const originOperation={preview_operational_changes:'PREVIEW',preview_bank_source_registration:'PREVIEW',preview_daycare_import:'PREVIEW',request_operational_approval:'APPROVAL',request_daycare_import_approval:'APPROVAL',request_supplier_bank_verification_approval:'APPROVAL',request_payment_transition_approval:'APPROVAL',request_policy_archive_approval:'APPROVAL',request_bulk_policy_archive_approval:'APPROVAL',commit_operational_changes:'COMMIT',commit_daycare_import:'COMMIT',verify_supplier_bank_detail:'COMMIT',transition_payment_request:'COMMIT',register_source_evidence:'PREVIEW',register_source_evidence_bundle:'PREVIEW',archive_operational_record:'ARCHIVE',archive_policy:'DELETE',bulk_archive_policies:'DELETE'}[name];
 if(originOperation)try{await recordRequestOrigin(req,token,originOperation,name,resource);}catch(e){return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:'Request-origin audit unavailable'}],isError:true}});}
 try{
  const timeoutMs=name==='commit_operational_changes'?OPERATIONAL_COMMIT_REQUEST_TIMEOUT_MS:DEFAULT_SUPABASE_REQUEST_TIMEOUT_MS;
  const result=await api('/rest/v1/rpc/'+rpc,token,params,timeoutMs);
  let structuredContent=toStructuredContent(result);
  if(REPORT_TOOLS_WITH_EXCEPTION_CONTEXT.has(name)){
   const exceptionSummary=await api('/rest/v1/rpc/portal_mcp_operational_exception_summary',token,{
    p_canonical_domain:null,p_exception_subtype:null,p_school_year_id:null,
    p_reporting_month:args.from_month===args.to_month?args.from_month:(args.month||null),
    p_related_daycare_id:args.daycare_id||null,p_status:null
   },timeoutMs);
   if(structuredContent&&typeof structuredContent==='object'&&!Array.isArray(structuredContent))structuredContent={...structuredContent,exception_summary:exceptionSummary};
  }
  if(name==='get_operational_batch_page'&&Buffer.byteLength(JSON.stringify(structuredContent),'utf8')>MAX_OPERATIONAL_BATCH_PAGE_RESPONSE_BYTES)return send(res,200,error(id,-32001,'Operational batch page exceeds response-size limit; reduce limit and retry with the same cursor'));
  return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:JSON.stringify(structuredContent)}],structuredContent,isError:false}});
 }catch(e){
  const diagnosticId=mcpDiagnostic(req,m.method,name,rpc,isDirector?'DIRECTOR':'MANAGER',e);
  const safeMessage=redactUpstreamDiagnostic(e.upstreamMessage||'Upstream request rejected');
  const detail=e.status===401?'Session expired or invalid':e.status===403?'Permission denied':(e.upstreamCode||'UPSTREAM_ERROR')+': '+safeMessage;
  const stagePrefix='COMMIT_STAGE_DIAGNOSTIC:';
  const stageText=String(e.upstreamMessage||'');
  let stageDiagnostic;
  const stageStart=stageText.indexOf(stagePrefix);
  if(stageStart>=0){try{stageDiagnostic=JSON.parse(stageText.slice(stageStart+stagePrefix.length).split('\n')[0]);}catch{stageDiagnostic=undefined;}}
  const structured={error_code:e.upstreamCode||'UPSTREAM_ERROR',message:safeMessage,rpc,diagnostic_id:diagnosticId};
  if(stageDiagnostic&&typeof stageDiagnostic==='object')structured.stage_diagnostic=stageDiagnostic;
  return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:detail}],structuredContent:structured,isError:true}});
 }
};
},as_of_month:{type:'string',format:'date'},allocation_unit_id:{type:['string','null'],format:'uuid'},balance_basis:{type:'string',enum:['ZERO','ACTUAL']},scenario:{type:'string',enum:['BASE','CONSERVATIVE','OPTIMISTIC']},mode:{type:'string',enum:['summary','detailed','audit']}},required:['report_id','school_year','as_of_month'],additionalProperties:false}},
  {name:'get_workforce_reports',description:'Run the shared canonical R06/R07/R08 workforce provider for staffing, calendar, hours, payroll, employee and reconciliation reporting. Payroll hours are not verified attendance and budget rates are not actual hourly cost.',inputSchema:{type:'object',properties:{report_id:{type:'string',enum:['R06','R07','R08']},from_month:{type:'string',format:'date'},to_month:{type:'string',format:'date'},daycare_ids:{type:'array',maxItems:100,items:{type:'string',format:'uuid'}},employee_id:{type:['string','null'],format:'uuid'},mode:{type:'string',enum:['summary','detailed','audit']}},required:['report_id','from_month','to_month'],additionalProperties:false}},
  {name:'preview_employee_budget_allocation',description:'Stage and preview an effective-dated recurring employee employer-cost allocation with provenance and an immutable digest; creates no canonical allocation',inputSchema:{type:'object',properties:{employee_id:{type:'string',format:'uuid'},allocation_unit_id:{type:'string',format:'uuid'},budget_category_id:{type:'string',format:'uuid'},allocation_percent:{type:'number',exclusiveMinimum:0,maximum:100},effective_from:{type:'string',format:'date'},effective_to:{type:['string','null'],format:'date'},source_provenance:{type:'object'},idempotency_key:{type:'string',minLength:8,maxLength:200}},required:['employee_id','allocation_unit_id','budget_category_id','allocation_percent','effective_from','source_provenance','idempotency_key'],additionalProperties:false}},
  {name:'request_employee_budget_allocation_approval',description:'Create Director approval bound to the exact unchanged employee-allocation Preview digest',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['batch_id','reason'],additionalProperties:false}},
  {name:'commit_employee_budget_allocation',description:'Atomically commit an approved employee allocation with optimistic concurrency and audit evidence',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},approval_id:{type:'string',format:'uuid'},expected_row_version:{type:'integer',minimum:1}},required:['batch_id','approval_id','expected_row_version'],additionalProperties:false}},
  {name:'get_employee_budget_allocation_batch',description:'Read back the exact employee-allocation Preview, approval, committed allocation, digest, provenance, and audit-bound identifiers',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'}},required:['batch_id'],additionalProperties:false}},
  {name:'preview_department_expense_policies',description:'Stage configurable effective-dated department expense-attribution policies and reconcile affected canonical expenses without changing them',inputSchema:{type:'object',properties:{policies:{type:'array',minItems:1,maxItems:100,items:{type:'object',properties:{allocation_unit_id:{type:'string',format:'uuid'},source_type_code:{type:['string','null']},expense_treatment:{type:'string',enum:['INTENTIONALLY_NON_BUDGETED']},effective_from:{type:['string','null'],format:'date'},effective_to:{type:['string','null'],format:'date'},notes:{type:['string','null']}},required:['allocation_unit_id','expense_treatment'],additionalProperties:false}},source_provenance:{type:'object'},idempotency_key:{type:'string',minLength:8,maxLength:200}},required:['policies','source_provenance','idempotency_key'],additionalProperties:false}},
  {name:'request_department_expense_policy_approval',description:'Create Director approval bound to the exact unchanged department-policy Preview digest',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['batch_id','reason'],additionalProperties:false}},
  {name:'commit_department_expense_policies',description:'Atomically commit approved department expense-attribution policies with optimistic concurrency and audit evidence',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},approval_id:{type:'string',format:'uuid'},expected_row_version:{type:'integer',minimum:1}},required:['batch_id','approval_id','expected_row_version'],additionalProperties:false}},
  {name:'get_department_expense_policy_batch',description:'Read back the exact department-policy Preview, approval, committed policies, digest, provenance, and audit-bound identifiers',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'}},required:['batch_id'],additionalProperties:false}},
  {name:'read_calculation_rule',description:'Read the complete immutable version chain for one stable rule key, including relationships, structured diffs and Preview/Approval/Commit references',inputSchema:{type:'object',properties:{rule_key:{type:'string',format:'uuid'},version:{type:'integer',minimum:1}},required:['rule_key'],additionalProperties:false}},
  {name:'preview_calculation_rule',description:'Validate and preview a new immutable rule or an amendment with reason, summary and server-computed structured diff; no rule is committed',inputSchema:{type:'object',properties:{payload:{type:'object'},idempotency_key:{type:'string',minLength:8,maxLength:160}},required:['payload','idempotency_key'],additionalProperties:false}},
  {name:'request_calculation_rule_approval',description:'Create Director approval bound to the exact unchanged rule Preview digest and expected version',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['batch_id','reason'],additionalProperties:false}},
  {name:'commit_calculation_rule',description:'Atomically commit an approved immutable rule version under the same rule_key and rule number, preserving the prior version and unchanged applicability',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},approval_id:{type:'string',format:'uuid'},expected_batch_version:{type:'integer',minimum:1}},required:['batch_id','approval_id','expected_batch_version'],additionalProperties:false}},
  {name:'get_calculation_rule_batch',description:'Read the exact rule Preview, approval, commit, applicability and read-back evidence',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'}},required:['batch_id'],additionalProperties:false}},
  {name:'preview_rule_applicability',description:'Preview a separately versioned applicability scope, including a zero-condition network-wide scope',inputSchema:{type:'object',properties:{payload:{type:'object'},idempotency_key:{type:'string',minLength:8,maxLength:160}},required:['payload','idempotency_key'],additionalProperties:false}},
  {name:'request_rule_applicability_approval',description:'Approve the exact applicability Preview digest and expected versions',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['batch_id','reason'],additionalProperties:false}},
  {name:'commit_rule_applicability',description:'Atomically activate the separately approved applicability version',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},approval_id:{type:'string',format:'uuid'},expected_batch_version:{type:'integer',minimum:1}},required:['batch_id','approval_id','expected_batch_version'],additionalProperties:false}},
  {name:'preview_rule_override',description:'Preview a one-result Director adjustment preserving original output and exact runtime scope',inputSchema:{type:'object',properties:{payload:{type:'object'},idempotency_key:{type:'string',minLength:8,maxLength:160}},required:['payload','idempotency_key'],additionalProperties:false}},
  {name:'request_rule_override_approval',description:'Approve an exact justified override digest',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['batch_id','reason'],additionalProperties:false}},
  {name:'commit_rule_override',description:'Commit an approved override for exactly one unchanged calculation result',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},approval_id:{type:'string',format:'uuid'},expected_batch_version:{type:'integer',minimum:1}},required:['batch_id','approval_id','expected_batch_version'],additionalProperties:false}},
  {name:'read_calculation_result',description:'Read original, adjusted and final output with exact rule, applicability, input and evidence references',inputSchema:{type:'object',properties:{calculation_result_id:{type:'string',format:'uuid'}},required:['calculation_result_id'],additionalProperties:false}},
  {name:'resolve_calculation_rule',description:'Resolve one approved rule for an effective date and canonical runtime context; fail closed on missing, ambiguous or unsupported rules',inputSchema:{type:'object',properties:{rule_type:{type:'string'},effective_date:{type:'string',format:'date'},runtime_context:{type:'object'}},required:['rule_type','effective_date','runtime_context'],additionalProperties:false}},
  {name:'execute_calculation_rule',description:'Resolve and execute an implemented governed staffing or budget handler and retain traceable input/result evidence',inputSchema:{type:'object',properties:{rule_type:{type:'string'},effective_date:{type:'string',format:'date'},runtime_context:{type:'object'},inputs:{type:'object'},input_source_evidence:{type:'object'},result_mode:{type:'string',enum:['CURRENT_RECALCULATION','HISTORICAL_LOCKED']}},required:['rule_type','effective_date','runtime_context','inputs','input_source_evidence'],additionalProperties:false}},
  {name:'list_daycares',description:'List daycares visible to the authenticated user',inputSchema:{type:'object',properties:{},additionalProperties:false}},
  {name:'staff_by_daycare',description:'List employees assigned to an authorized daycare',inputSchema:{type:'object',properties:{daycare_id:{type:'string',format:'uuid'}},required:['daycare_id'],additionalProperties:false}},
  {name:'search_daycares',description:'Search canonical daycare records with versions for conflict-safe updates',inputSchema:{type:'object',properties:{search:{type:'string',maxLength:120},limit:{type:'integer',minimum:1,maximum:100},offset:{type:'integer',minimum:0}},additionalProperties:false}},
  {name:'preview_daycare_import',description:'Validate 1-100 daycare rows, detect duplicates and conflicts, and stage without writing daycare records',inputSchema:{type:'object',properties:{rows:{type:'array',minItems:1,maxItems:100,items:{type:'object'}},source_name:{type:'string',maxLength:120},idempotency_key:{type:'string',minLength:8,maxLength:160}},required:['rows','idempotency_key'],additionalProperties:false}},
  {name:'request_daycare_import_approval',description:'Record Director approval for the exact staged daycare batch',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['batch_id','reason'],additionalProperties:false}},
  {name:'commit_daycare_import',description:'Commit an unchanged daycare batch using its exact unconsumed Director approval',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},approval_id:{type:'string',format:'uuid'}},required:['batch_id','approval_id'],additionalProperties:false}},
  {name:'data_capabilities',description:'Report operational domains, record counts, relationships, supported actions and known gaps',inputSchema:{type:'object',properties:{},additionalProperties:false}},
  {name:'search_operational_data',description:'Search an existing operational domain with bounded pagination',inputSchema:{type:'object',properties:{domain:{type:'string',enum:['employees','banking','payments','payroll']},search:{type:'string',maxLength:120},limit:{type:'integer',minimum:1,maximum:100},offset:{type:'integer',minimum:0,maximum:10000}},required:['domain'],additionalProperties:false}},
  {name:'analyze_operational_data',description:'Return verified aggregate quality and operational metrics for an existing domain',inputSchema:{type:'object',properties:{domain:{type:'string',enum:['employees','banking','payments','payroll']}},required:['domain'],additionalProperties:false}},
  {name:'find_employee_duplicates',description:'Detect employee matches by code, national ID, email or normalized phone before writing',inputSchema:{type:'object',properties:{employee:{type:'object',properties:{employee_code:{type:'string',maxLength:50},national_id:{type:'string',maxLength:30},email:{type:'string',maxLength:254},phone:{type:'string',maxLength:30}},additionalProperties:false}},required:['employee'],additionalProperties:false}},
  {name:'create_employee',description:'Create one validated employee and verify the persisted result',inputSchema:{type:'object',properties:{employee:{type:'object',properties:{employee_code:{type:'string',minLength:1,maxLength:50},national_id:{type:'string',maxLength:30},first_name:{type:'string',minLength:1,maxLength:100},last_name:{type:'string',minLength:1,maxLength:100},phone:{type:'string',maxLength:30},email:{type:'string',maxLength:254},birth_date:{type:'string',format:'date'},notes:{type:'string',maxLength:2000}},required:['employee_code','first_name','last_name'],additionalProperties:false}},required:['employee'],additionalProperties:false}},
  {name:'update_employee',description:'Update allowlisted employee fields with optimistic concurrency and persisted-result verification',inputSchema:{type:'object',properties:{employee_id:{type:'string',format:'uuid'},expected_row_version:{type:'integer',minimum:1},patch:{type:'object',properties:{first_name:{type:'string',minLength:1,maxLength:100},last_name:{type:'string',minLength:1,maxLength:100},phone:{type:['string','null'],maxLength:30},email:{type:['string','null'],maxLength:254},birth_date:{type:['string','null'],format:'date'},notes:{type:['string','null'],maxLength:2000},lifecycle_status:{type:'string',enum:['ACTIVE','INACTIVE','ARCHIVED']}},minProperties:1,additionalProperties:false}},required:['employee_id','expected_row_version','patch'],additionalProperties:false}},
  {name:'import_employees',description:'Validate and import up to 100 employees synchronously; larger imports require a durable job',inputSchema:{type:'object',properties:{source_name:{type:'string',maxLength:120},rows:{type:'array',minItems:1,maxItems:100,items:{type:'object',properties:{employee_code:{type:'string',minLength:1,maxLength:50},national_id:{type:'string',maxLength:30},first_name:{type:'string',minLength:1,maxLength:100},last_name:{type:'string',minLength:1,maxLength:100},phone:{type:'string',maxLength:30},email:{type:'string',maxLength:254},birth_date:{type:'string',format:'date'},notes:{type:'string',maxLength:2000}},required:['employee_code','first_name','last_name'],additionalProperties:false}}},required:['rows'],additionalProperties:false}},
  {name:'operational_catalog',description:'Return the canonical mixed-domain import contract, stable keys and writable fields',inputSchema:{type:'object',properties:{},additionalProperties:false}},
  {name:'employee_profile',description:'Read one complete canonical employee profile and all workforce relationships',inputSchema:{type:'object',properties:{employee_id:{type:'string',format:'uuid'}},required:['employee_id'],additionalProperties:false}},
  {name:'preview_operational_changes',description:'Preview versioned operational corrections or source-backed imports with provenance and stable-key matching. Source-backed imports require provenance at runtime; correction metadata is required only for correction-shaped rows.',inputSchema:{type:'object',properties:{contract_version:{type:'string',const:'1.0.0'},rows:{type:'array',minItems:1,maxItems:1000,items:{type:'object'}},source_name:{type:'string',maxLength:120},source_provenance:{type:'object',minProperties:1,properties:{reason:{type:'string',minLength:3,maxLength:500},correction_reason:{type:'string',minLength:3,maxLength:500},affected_records:{type:'array'},historical_impact:{type:'string',maxLength:2000},enhanced_confirmation:{type:'boolean'},source_file:{type:'string',maxLength:500},source_file_name:{type:'string',maxLength:500},source_system:{type:'string',maxLength:120},source_description:{type:'string',maxLength:2000}},additionalProperties:true},idempotency_key:{type:'string',minLength:8,maxLength:160}},required:['contract_version','rows','source_provenance','idempotency_key'],additionalProperties:false}},
  {name:'preview_bank_source_registration',description:'Preview idempotent registration of 1-20 bank files and their immutable original rows. Commit returns the exact import_batch_id required by bank_transactions.',inputSchema:{type:'object',properties:{contract_version:{type:'string',const:'1.0.0'},files:{type:'array',minItems:1,maxItems:20,items:{type:'object',properties:{source_file_name:{type:'string',minLength:1,maxLength:500},source_file_sha256:{type:'string',pattern:'^[0-9a-f]{64}$'},source_sheet_name:{type:'string',minLength:1,maxLength:200},reporting_month:{type:'string',format:'date'},source_fingerprint:{type:'string',minLength:8,maxLength:500},rows:{type:'array',minItems:1,maxItems:2000,items:{type:'object',properties:{original_row:{type:'integer',minimum:1},source_record_id:{type:'string',maxLength:500},source_fingerprint:{type:'string',minLength:8,maxLength:500},payload:{type:'object'}},required:['original_row','source_fingerprint','payload'],additionalProperties:false}}},required:['source_file_name','source_file_sha256','source_sheet_name','reporting_month','source_fingerprint','rows'],additionalProperties:false}},idempotency_key:{type:'string',minLength:8,maxLength:160}},required:['contract_version','files','idempotency_key'],additionalProperties:false}},
  {name:'request_operational_approval',description:'Record explicit Director approval for the exact unchanged mixed-domain preview and contract version',inputSchema:{type:'object',properties:{contract_version:{type:'string',const:'1.0.0'},batch_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['contract_version','batch_id','reason'],additionalProperties:false}},
  {name:'commit_operational_changes',description:'Atomically commit an approved mixed-domain change set bound to the exact contract version',inputSchema:{type:'object',properties:{contract_version:{type:'string',const:'1.0.0'},batch_id:{type:'string',format:'uuid'},approval_id:{type:'string',format:'uuid'}},required:['contract_version','batch_id','approval_id'],additionalProperties:false}},
  {name:'get_operational_batch',description:'Read preview, approval, commit and verification evidence for one change set',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'}},required:['batch_id'],additionalProperties:false}},
  {name:'get_operational_batch_status',description:'Read only the bounded recovery status summary for one operational batch; check this before retrying Commit',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'}},required:['batch_id'],additionalProperties:false}},
  {name:'get_operational_batch_page',description:'Read one bounded deterministic page of operational batch evidence using an opaque resumable cursor',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},detail_type:{type:'string',enum:['staged_rows','committed_records','record_audit','authorization_audit','source_lineage','discrepancies']},limit:{type:'integer',minimum:1,maximum:100},cursor:{type:['string','null'],maxLength:500}},required:['batch_id','detail_type'],additionalProperties:false}},
  {name:'portal_mcp_list_operational_exceptions',description:'List real Production operational exceptions with bounded filters',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'},entity_domain:{type:'string'},reporting_month:{type:'string',format:'date'},related_daycare_id:{type:'string',format:'uuid'},related_child_id:{type:'string',format:'uuid'},related_employee_id:{type:'string',format:'uuid'},status:{type:'string'},exception_type:{type:'string'},limit:{type:'integer',minimum:1,maximum:500},offset:{type:'integer',minimum:0}},additionalProperties:false}},
  {name:'portal_mcp_operational_exception_summary',description:'Read the shared database-native exception summary with canonical domain/subtype, school-year, month, daycare, severity and status filters',inputSchema:{type:'object',properties:{canonical_domain:{type:'string'},exception_subtype:{type:'string'},school_year_id:{type:'string',format:'uuid'},reporting_month:{type:'string',format:'date'},related_daycare_id:{type:'string',format:'uuid'},status:{type:'string'}},additionalProperties:false}},
  {name:'portal_mcp_get_operational_exception',description:'Read one Production operational exception and its append-only history',inputSchema:{type:'object',properties:{exception_id:{type:'string',format:'uuid'}},required:['exception_id'],additionalProperties:false}},
  {name:'portal_mcp_register_batch_exceptions',description:'Register unresolved exceptions for an existing operational batch idempotently',inputSchema:{type:'object',properties:{batch_id:{type:'string',format:'uuid'}},required:['batch_id'],additionalProperties:false}},
  {name:'portal_mcp_resolve_operational_exception',description:'Resolve an exception with explicit decision, evidence, and audit history',inputSchema:{type:'object',properties:{exception_id:{type:'string',format:'uuid'},manual_decision:{type:'string'},resolution_note:{type:'string'},resolution_batch_id:{type:['string','null'],format:'uuid'},evidence_payload:{type:'object'}},required:['exception_id','manual_decision','resolution_note'],additionalProperties:false}},
  {name:'list_operational_batches',description:'List existing operational batches and approval/conflict state without changing data',inputSchema:{type:'object',properties:{entity:{type:'string',minLength:1,maxLength:80},month:{type:'string',format:'date'},status:{type:'string',enum:['READY','CONFLICTS','COMMITTED']},source:{type:'string',maxLength:120},limit:{type:'integer',minimum:1,maximum:100},offset:{type:'integer',minimum:0,maximum:10000}},additionalProperties:false}},
  {name:'register_source_evidence_bundle',description:'Register a compressed generic source-evidence bundle without MCP payload-size failures',inputSchema:{type:'object',properties:{task_id:{type:'string',minLength:8,maxLength:200},operation_id:{type:'string',format:'uuid'},idempotency_key:{type:'string',minLength:8,maxLength:160},encoding:{type:'string',const:'gzip+base64'},bundle_base64:{type:'string',minLength:16,maxLength:5000000}},required:['task_id','operation_id','idempotency_key','encoding','bundle_base64'],additionalProperties:false}},
  {name:'resolve_source_lineage',description:'Resolve source rows across registered batches for an operational batch with fail-closed statuses',inputSchema:{type:'object',properties:{task_id:{type:'string',minLength:8,maxLength:200},operation_id:{type:'string',format:'uuid'},idempotency_key:{type:'string',minLength:8,maxLength:160},target_batch_id:{type:'string',format:'uuid'},source_system:{type:'string',maxLength:120},source_file:{type:'string',maxLength:500}},required:['task_id','operation_id','idempotency_key','target_batch_id'],additionalProperties:false}},
  {name:'register_source_evidence',description:'Register generic source batches and original source rows with deterministic provenance and idempotency',inputSchema:{type:'object',properties:{task_id:{type:'string',minLength:8,maxLength:200},operation_id:{type:'string',format:'uuid'},idempotency_key:{type:'string',minLength:8,maxLength:160},source_batches:{type:'array',minItems:1,maxItems:20,items:{type:'object'}},source_rows:{type:'array',minItems:1,maxItems:2000,items:{type:'object'}}},required:['task_id','operation_id','idempotency_key','source_batches','source_rows'],additionalProperties:false}},
  {name:'production_inventory_scan',description:'Director-authorized read-only Production inventory scan; lineage/review metadata only',inputSchema:{type:'object',properties:{project_id:{type:'string',const:'vyyfuaqmbxvfqgbfqooc'}},required:['project_id'],additionalProperties:false}},
  {name:'preview_lineage_reconciliation',description:'Director-only Preview for metadata-only reconciliation of explicit committed legacy batches; creates no business records',inputSchema:{type:'object',properties:{task_id:{type:'string'},batch_ids:{type:'array',minItems:2,maxItems:2,items:{type:'string',format:'uuid'}},idempotency_key:{type:'string',minLength:8,maxLength:160}},required:['task_id','batch_ids','idempotency_key'],additionalProperties:false}},
  {name:'request_lineage_reconciliation_approval',description:'Request Director approval for an exact lineage-reconciliation Preview',inputSchema:{type:'object',properties:{operation_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['operation_id','reason'],additionalProperties:false}},
  {name:'commit_lineage_reconciliation',description:'Commit an approved metadata-only lineage reconciliation; never changes business facts',inputSchema:{type:'object',properties:{operation_id:{type:'string',format:'uuid'},approval_id:{type:'string',format:'uuid'}},required:['operation_id','approval_id'],additionalProperties:false}},
  {name:'search_operational_records',description:'Search any allowlisted canonical operational entity with bounded pagination',inputSchema:{type:'object',properties:{entity:{type:'string',minLength:1,maxLength:80},search:{type:'string',maxLength:120},limit:{type:'integer',minimum:1,maximum:100},offset:{type:'integer',minimum:0,maximum:10000}},required:['entity'],additionalProperties:false}},
  {name:'get_operational_record',description:'Read one canonical operational record by entity and UUID',inputSchema:{type:'object',properties:{entity:{type:'string',minLength:1,maxLength:80},record_id:{type:'string',format:'uuid'}},required:['entity','record_id'],additionalProperties:false}},
  {name:'operational_report',description:'Return canonical record counts and explicitly unsupported operational domains',inputSchema:{type:'object',properties:{},additionalProperties:false}},
  {name:'get_tuition_collection_status',description:'Director-only live tuition collections status by child, classroom or daycare and month range. Summary returns expected tuition, verified parent charges, matched tuition payments, TAMAT/welfare receipt-month amounts, shortfall and surplus separately, and missing-data quality. Gaps lists only calculable nonzero child positions; missing lists incomplete children; classes groups by class; detail requires child_id and includes monthly sources and retro entitlement detail. Never label unexplained differences as parent debt.',inputSchema:{type:'object',properties:{from_month:{type:'string',format:'date'},to_month:{type:'string',format:'date'},daycare_id:{type:['string','null'],format:'uuid'},child_id:{type:['string','null'],format:'uuid'},classroom_id:{type:['string','null'],format:'uuid'},mode:{type:'string',enum:['summary','gaps','missing','classes','detail']},limit:{type:'integer',minimum:1,maximum:100},offset:{type:'integer',minimum:0}},required:['from_month','to_month'],additionalProperties:false}},
  {name:'child_reconciliation',description:'Read-only bounded child/daycare/month reconciliation with unresolved discrepancies',inputSchema:{type:'object',properties:{month:{type:'string',format:'date'},daycare_id:{type:'string',format:'uuid'},child_id:{type:'string',format:'uuid'}},required:['month'],additionalProperties:false}},
  {name:'archive_operational_record',description:'Director-only approved soft archive with exact entity, record, reason, and row version',inputSchema:{type:'object',properties:{entity:{type:'string'},record_id:{type:'string',format:'uuid'},expected_row_version:{type:'integer',minimum:1},reason:{type:'string',minLength:3,maxLength:500},approval_id:{type:'string',format:'uuid'}},required:['entity','record_id','expected_row_version','reason','approval_id'],additionalProperties:false}},
  {name:'create_policy',description:'Create an organizational policy draft',inputSchema:{type:'object',properties:{title:{type:'string',minLength:1,maxLength:200},category:{type:'string',maxLength:120},body:{type:'string',maxLength:100000}},required:['title'],additionalProperties:false}},
  {name:'update_policy',description:'Update a policy draft with optimistic concurrency',inputSchema:{type:'object',properties:{document_id:{type:'string',format:'uuid'},title:{type:'string',minLength:1,maxLength:200},category:{type:'string',maxLength:120},body:{type:'string',maxLength:100000},expected_updated_at:{type:'string',format:'date-time'}},required:['document_id','title','category','body','expected_updated_at'],additionalProperties:false}},
  {name:'request_policy_archive_approval',description:'Create a short-lived approval bound to one policy archive request',inputSchema:{type:'object',properties:{document_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['document_id','reason'],additionalProperties:false}},
  {name:'archive_policy',description:'Soft-delete a policy with an exact unconsumed approval',inputSchema:{type:'object',properties:{document_id:{type:'string',format:'uuid'},approval_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['document_id','approval_id','reason'],additionalProperties:false}},
  {name:'request_bulk_policy_archive_approval',description:'Create a short-lived approval for an exact bulk archive set',inputSchema:{type:'object',properties:{document_ids:{type:'array',minItems:1,maxItems:50,uniqueItems:true,items:{type:'string',format:'uuid'}},reason:{type:'string',minLength:3,maxLength:500}},required:['document_ids','reason'],additionalProperties:false}},
  {name:'bulk_archive_policies',description:'Atomically soft-delete an approved set of policies',inputSchema:{type:'object',properties:{document_ids:{type:'array',minItems:1,maxItems:50,uniqueItems:true,items:{type:'string',format:'uuid'}},approval_id:{type:'string',format:'uuid'},reason:{type:'string',minLength:3,maxLength:500}},required:['document_ids','approval_id','reason'],additionalProperties:false}},
  {name:'upload_policy_file',description:'Upload a validated attachment (PDF, PNG, JPEG or text; up to 3 MiB)',inputSchema:{type:'object',properties:{document_id:{type:'string',format:'uuid'},filename:{type:'string',minLength:1,maxLength:120},content_type:{type:'string',enum:['application/pdf','image/png','image/jpeg','text/plain']},base64:{type:'string',minLength:1,maxLength:4194304}},required:['document_id','filename','content_type','base64'],additionalProperties:false}},
  {name:'download_policy_file',description:'Download a private policy attachment returned by upload_policy_file',inputSchema:{type:'object',properties:{object_path:{type:'string',minLength:1,maxLength:500}},required:['object_path'],additionalProperties:false}}
];
const MCP_OBJECT_OUTPUT_SCHEMA={type:'object',additionalProperties:true};
for(const tool of BASE_TOOLS){
 if(!tool.outputSchema)tool.outputSchema=MCP_OBJECT_OUTPUT_SCHEMA;
}
const READ_ONLY_TOOLS = new Set([
  'list_reports',
  'get_monthly_budget_report','get_monthly_expense_report','get_monthly_financial_report','get_workforce_reports','get_tuition_collection_status',
  'get_profile',
  'search_bank_reconciliation','get_financial_job','search_suppliers','find_supplier_duplicates','get_monthly_expense_report',
  'search_payment_requests','analyze_suppliers_payments','list_policies','read_policy','list_daycares',
  'staff_by_daycare','search_daycares','data_capabilities','search_operational_data','analyze_operational_data',
  'find_employee_duplicates','download_policy_file','operational_catalog','employee_profile','get_operational_batch','get_operational_batch_status','get_operational_batch_page',
  'search_operational_records','get_operational_record','operational_report','list_operational_batches','child_reconciliation',
  'portal_mcp_list_operational_exceptions','portal_mcp_operational_exception_summary','portal_mcp_get_operational_exception'
]);
const REPORT_TOOLS_WITH_EXCEPTION_CONTEXT = new Set([
  'get_budget_actuals','get_monthly_expense_report','get_monthly_financial_report','get_monthly_budget_report',
  'get_tuition_collection_status','child_reconciliation','operational_report'
]);
const REPORT_TOOL_NAMES = new Set([
  'get_tuition_collection_status','get_monthly_budget_report',
  'get_monthly_financial_report','get_monthly_expense_report','get_workforce_reports'
]);
const INSTITUTION_READ_TOOLS = new Set(['get_profile','list_daycares','staff_by_daycare','list_policies','read_policy']);
// Manager access is a closed, server-enforced catalog. Do not broaden this set
// without an explicit authorization review and a corresponding test.
const MANAGER_READ_ONLY_TOOLS = new Set(INSTITUTION_READ_TOOLS);
const UNSAFE_LEGACY_WRITE_TOOLS = new Set([
 'create_employee','update_employee','import_employees','create_supplier','update_supplier','import_suppliers',
 'create_payment_request','update_payment_request','import_payment_requests','record_payment_execution',
 'confirm_bank_reconciliation','enqueue_bank_statement_import'
]);
const DESTRUCTIVE_TOOLS = new Set(['archive_policy','bulk_archive_policies']);
DESTRUCTIVE_TOOLS.add('archive_operational_record');
const TOOLS = BASE_TOOLS.map(tool=>({
 ...tool,
 classification:READ_ONLY_TOOLS.has(tool.name)?'READ_ONLY':'MUTATION',
 authorization:READ_ONLY_TOOLS.has(tool.name)?'AUTHENTICATED_SCOPED_READ':'DIRECTOR_EXPLICIT_PERMISSION',
 securitySchemes:[{type:'oauth2',scopes:[]}],
 annotations:{
  readOnlyHint:READ_ONLY_TOOLS.has(tool.name),
  destructiveHint:DESTRUCTIVE_TOOLS.has(tool.name),
  openWorldHint:false
 },
 _meta:{...(tool._meta||{}),securitySchemes:[{type:'oauth2',scopes:[]}]}
}));
const UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
function requestOrigin(){return MCP_ORIGIN;}
function safeHeader(req,name){const value=String(req.headers[name]||'').trim();return value&&value.length<=200?value:'Unknown';}
function requestOriginMetadata(req,operation,toolName,endpoint){const requestId=UUID.test(safeHeader(req,'x-request-id'))?safeHeader(req,'x-request-id'):crypto.randomUUID();return {client_application:safeHeader(req,'x-client-application'),connector_id:safeHeader(req,'x-connector-id'),session_id:safeHeader(req,'x-session-id'),request_id:requestId,correlation_id:requestId,mcp_endpoint:endpoint||'Unknown',deployment_commit:String(process.env.VERCEL_GIT_COMMIT_SHA||'Unknown').slice(0,120),operation,tool_name:toolName};}
async function recordRequestOrigin(req,token,operation,toolName,endpoint){return api('/rest/v1/rpc/portal_mcp_record_request_origin',token,{p_origin:requestOriginMetadata(req,operation,toolName,endpoint)});}
function send(res,status,body){res.status(status).setHeader('Content-Type','application/json; charset=utf-8');res.setHeader('Cache-Control','no-store');res.setHeader('X-Content-Type-Options','nosniff');return res.end(JSON.stringify(body));}
function error(id,code,message){return {jsonrpc:'2.0',id,error:{code,message}};}
function toStructuredContent(value){
 if(value!==null&&typeof value==='object'&&!Array.isArray(value))return value;
 if(Array.isArray(value))return {items:value,total:value.length};
 return {value};
}
function redactUpstreamDiagnostic(value){
 const text=String(value||'').replace(/[0-9a-f]{8}-[0-9a-f-]{27,}/gi,'[uuid]').replace(/[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/gi,'[email]').replace(/\b[A-Za-z0-9._~-]{12,}\b/g,'[redacted]').slice(0,300);
 return text||'Upstream request rejected';
}
function mcpDiagnostic(req,method,toolName,rpc,role,e){
 const diagnosticId=crypto.randomUUID();
 const entry={event:'mcp_diagnostic',diagnostic_id:diagnosticId,environment:RUNTIME.environment,deployment_id:RUNTIME.deploymentId||'Unknown',tool_name:toolName||'Unknown',jsonrpc_method:method||'Unknown',role_classification:role||'Unknown',rpc_name:rpc||'Unknown',error_class:e?.constructor?.name||'Error',supabase_error_code:e?.upstreamCode||'UNKNOWN',sanitized_message:redactUpstreamDiagnostic(e?.upstreamMessage||e?.message)};
 console.error(JSON.stringify(entry));
 return diagnosticId;
}
function diagnosticErrorResponse(id,diagnosticId){return {jsonrpc:'2.0',id,error:{code:-32603,message:'Internal error',data:{diagnostic_id:diagnosticId}}};}
async function api(path,token,body,timeoutMs=DEFAULT_SUPABASE_REQUEST_TIMEOUT_MS){
 const r=await fetch(SUPABASE_URL+path,{method:body===undefined?'GET':'POST',headers:{apikey:API_KEY,Authorization:'Bearer '+token,...(body===undefined?{}:{'Content-Type':'application/json'})},...(body===undefined?{}:{body:JSON.stringify(body)}),signal:AbortSignal.timeout(timeoutMs)});
 const data=await r.json().catch(()=>null);
 if(!r.ok)throw Object.assign(new Error('Upstream request rejected'),{status:r.status,upstreamCode:redactUpstreamDiagnostic(data?.code),upstreamMessage:redactUpstreamDiagnostic(data?.message)});
 return data;
}
async function resolveReportRoute(name,args,token){
 const route=await api('/rest/v1/rpc/portal_mcp_resolve_report',token,{p_selector:name,p_arguments:args});
 return route?.authorized===true;
}
async function upload(path,token,contentType,bytes){
 const r=await fetch(SUPABASE_URL+'/storage/v1/object/'+path,{method:'POST',headers:{apikey:API_KEY,Authorization:'Bearer '+token,'Content-Type':contentType,'x-upsert':'false'},body:bytes,signal:AbortSignal.timeout(15000)});
 const data=await r.json().catch(()=>null);
 if(!r.ok)throw Object.assign(new Error('Upload rejected'),{status:r.status,detail:data});
 return data;
}
async function removeStorageObject(bucket,path,token){
 const r=await fetch(SUPABASE_URL+'/storage/v1/object/'+bucket,{method:'DELETE',headers:{apikey:API_KEY,Authorization:'Bearer '+token,'Content-Type':'application/json'},body:JSON.stringify({prefixes:[path]}),signal:AbortSignal.timeout(15000)});
 const data=await r.json().catch(()=>null);
 if(!r.ok)throw Object.assign(new Error('Storage cleanup rejected'),{status:r.status});
 return data;
}
async function compensatePaymentAttachment(operationId,token){
 const cleanup=await api('/rest/v1/rpc/portal_mcp_begin_payment_attachment_cleanup',token,{p_operation_id:operationId});
 if(cleanup.status==='FINALIZED')return cleanup;
 if(cleanup.status==='CLEANUP_PENDING'){
  await removeStorageObject('payment-request-attachments',cleanup.object_path,token);
  await api('/rest/v1/rpc/portal_mcp_complete_payment_attachment_cleanup',token,{p_operation_id:operationId});
 }
 return cleanup;
}
async function download(path,token){
 const r=await fetch(SUPABASE_URL+'/storage/v1/object/authenticated/policy-attachments/'+path,{headers:{apikey:API_KEY,Authorization:'Bearer '+token},signal:AbortSignal.timeout(15000)});
 if(!r.ok)throw Object.assign(new Error('Download rejected'),{status:r.status});
 const bytes=Buffer.from(await r.arrayBuffer());
 if(bytes.length>3*1024*1024)throw Object.assign(new Error('Download exceeds MCP limit'),{status:413});
 return {base64:bytes.toString('base64'),content_type:r.headers.get('content-type')||'application/octet-stream',size:bytes.length};
}
module.exports=async function handler(req,res){
 const previewBody=typeof req.body==='string'?(()=>{try{return JSON.parse(req.body)}catch{return null}})():req.body;
 const previewReportRequest=previewBody?.method==='tools/list'||(previewBody?.method==='tools/call'&&(['list_reports',...REPORT_TOOL_NAMES].includes(previewBody.params?.name)));
 if(RUNTIME.environment==='preview'&&!previewReportRequest) return require('./mcp-operational-workspace')(req,res);
 const origin=requestOrigin();
 const resource=`${origin}/api/mcp`;
 const resourceMetadata=`${origin}/.well-known/oauth-protected-resource`;
 res.setHeader('Allow','POST, OPTIONS');
 if(req.url?.includes('.well-known/oauth-protected-resource'))return send(res,200,{resource,authorization_servers:[AUTH_SERVER],bearer_methods_supported:['header']});
 const challenge=`Bearer resource_metadata="${resourceMetadata}", error="invalid_token", error_description="Active portal sign-in is required"`;
 res.setHeader('WWW-Authenticate',challenge);
 if(req.method==='OPTIONS')return send(res,204,{});
 if(req.method!=='POST')return send(res,405,{error:'method_not_allowed'});
 const auth=req.headers.authorization||'';
 if(!/^Bearer [A-Za-z0-9._~-]+$/.test(auth))return send(res,401,{error:'authentication_required'});
 const token=auth.slice(7);
 let user;
 try{
  user=await api('/auth/v1/user',token);
  if(!user?.id)return send(res,401,{error:'authentication_required'});
 }catch{return send(res,401,{error:'invalid_or_expired_token'});}
 try{
  const access=await api('/rest/v1/rpc/portal_my_access',token,{});
  if(!access?.profile?.is_active)return send(res,403,{error:'portal_access_denied'});
 }catch(e){const diagnosticId=mcpDiagnostic(req,'authorization',null,'portal_my_access','AUTHENTICATED',e);return send(res,e.status===401?401:403,{error:e.status===401?'invalid_or_expired_token':'portal_access_denied',diagnostic_id:diagnosticId});}
 let authorization,isDirector=false;
 try{
  authorization=await api('/rest/v1/rpc/portal_my_authorization',token,{});
  if(!authorization?.active)return send(res,403,{error:'portal_access_denied'});
  isDirector=authorization.roles?.includes('DIRECTOR')===true;
 }catch(e){const diagnosticId=mcpDiagnostic(req,'authorization',null,'portal_my_authorization','AUTHENTICATED',e);return send(res,e.status===401?401:403,{error:e.status===401?'invalid_or_expired_token':'portal_access_denied',diagnostic_id:diagnosticId});}
 // Role resolution is server-side and occurs before tools/list or dispatch.
 // Managers never receive a mutation-capable tool, even if they call its name
 // directly; the closed catalog check below rejects it before any RPC access.
 const availableTools=isDirector?TOOLS.filter(t=>!UNSAFE_LEGACY_WRITE_TOOLS.has(t.name)):TOOLS.filter(t=>MANAGER_READ_ONLY_TOOLS.has(t.name));
 let m=req.body;
 if(typeof m==='string'){try{m=JSON.parse(m)}catch{return send(res,400,error(null,-32700,'Parse error'));}}
 if(!m||Array.isArray(m)||typeof m!=='object'||m.jsonrpc!=='2.0'||typeof m.method!=='string')return send(res,400,error(m?.id??null,-32600,'Invalid request'));
 const requestSize=JSON.stringify(m).length;
 if(requestSize>(['upload_policy_file','upload_payment_document','enqueue_bank_statement_import','preview_operational_changes','preview_bank_source_registration','register_source_evidence_bundle'].includes(m?.params?.name)?4300000:12000))return send(res,413,error(m.id??null,-32600,'Request too large'));
 if(m.id===undefined)return res.status(202).end();
 const id=m.id;
 // Streamable HTTP has no reliable notification channel to connected clients.
 // Breaking callable-schema changes require an explicit manifest/version bump.
 if(m.method==='initialize')return send(res,200,{jsonrpc:'2.0',id,result:{protocolVersion:PROTOCOL_VERSION,capabilities:{tools:{listChanged:true}},serverInfo:{name:isDirector?'chamah-portal-director':'chamah-portal-institution-readonly',version:SERVER_VERSION,contractVersion:CONTRACT_VERSION}}});
 if(m.method==='ping')return send(res,200,{jsonrpc:'2.0',id,result:{}});
 if(m.method==='tools/list')return send(res,200,{jsonrpc:'2.0',id,result:{tools:availableTools}});
 if(m.method!=='tools/call')return send(res,200,error(id,-32601,'Method not found'));
 // Some MCP gateways normalize tool inputs under `input` or `args` instead
 // of the JSON-RPC `arguments` member. Accept those equivalent envelopes at
 // the adapter boundary, while retaining the exact per-tool validation below.
 const name=m.params?.name,args=m.params?.arguments??m.params?.input??m.params?.args??{};
 if(!availableTools.some(t=>t.name===name)||!args||typeof args!=='object'||Array.isArray(args))return send(res,200,error(id,-32602,'Invalid or unauthorized tool'));
 if(name==='get_profile'){
  if(Object.keys(args).length)return send(res,200,error(id,-32602,'Unexpected arguments'));
  const profile={id:user.id,name:String(user.user_metadata?.full_name||user.email||'Director'),email:String(user.email||''),nickname:String(user.user_metadata?.full_name||user.email||'Director'),role_classification:isDirector?'DIRECTOR':'MANAGER'};
  return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:JSON.stringify(profile)}],structuredContent:profile,isError:false}});
 }
 if(name==='list_reports'){
  if(Object.keys(args).length)return send(res,200,error(id,-32602,'Unexpected arguments'));
  try{
   const menu=await api('/rest/v1/rpc/portal_mcp_list_reports',token,{});
   if(!menu?.registry||!Array.isArray(menu.reports))return send(res,200,error(id,-32003,'Report registry unavailable'));
   return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:JSON.stringify(menu)}],structuredContent:menu,isError:false}});
  }catch(e){
   const diagnosticId=mcpDiagnostic(req,'tools/call',name,'portal_mcp_list_reports','DIRECTOR',e);
   return send(res,200,diagnosticErrorResponse(id,diagnosticId));
  }
 }
 if(REPORT_TOOL_NAMES.has(name)){
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  try{
   if(!await resolveReportRoute(name,args,token))return send(res,200,error(id,-32003,'Report route denied by registry'));
  }catch(e){
   const diagnosticId=mcpDiagnostic(req,'tools/call',name,'portal_mcp_resolve_report','DIRECTOR',e);
   return send(res,200,diagnosticErrorResponse(id,diagnosticId));
  }
 }
 let rpc,params;
 switch(name){
 case 'propose_supplier_bank_detail':
  if(Object.keys(args).length!==3||!UUID.test(args.supplier_id||'')||!args.bank_detail||typeof args.bank_detail!=='object'||Array.isArray(args.bank_detail)||typeof args.idempotency_key!=='string'||!args.idempotency_key.trim()||args.idempotency_key.length>160)return send(res,200,error(id,-32602,'Invalid supplier bank proposal'));
  rpc='portal_mcp_propose_supplier_bank_detail';params={p_supplier_id:args.supplier_id,p_bank_detail:args.bank_detail,p_idempotency_key:args.idempotency_key};break;
 case 'request_supplier_bank_verification_approval': {
  if(Object.keys(args).length!==5||!UUID.test(args.supplier_bank_detail_id||'')||!['VERIFIED','REJECTED'].includes(args.decision)||!Number.isInteger(args.expected_row_version)||args.expected_row_version<1||typeof args.note!=='string'||!args.note.trim()||args.note.length>500||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,'Invalid supplier bank verification approval'));
  const payload={supplier_bank_detail_id:args.supplier_bank_detail_id,decision:args.decision,expected_row_version:args.expected_row_version,note:args.note.trim()};
  rpc='portal_request_approval';params={p_action_code:'SUPPLIER_BANK.VERIFY',p_resource_type:'SUPPLIER_BANK_DETAIL',p_resource_id:args.supplier_bank_detail_id,p_payload:payload,p_reason:args.reason};break;
 }
 case 'verify_supplier_bank_detail':
  if(Object.keys(args).length!==5||!UUID.test(args.supplier_bank_detail_id||'')||!['VERIFIED','REJECTED'].includes(args.decision)||!Number.isInteger(args.expected_row_version)||args.expected_row_version<1||!UUID.test(args.approval_id||'')||typeof args.note!=='string'||!args.note.trim()||args.note.length>500)return send(res,200,error(id,-32602,'Invalid supplier bank verification'));
  rpc='portal_mcp_verify_supplier_bank_detail';params={p_supplier_bank_detail_id:args.supplier_bank_detail_id,p_decision:args.decision,p_expected_row_version:args.expected_row_version,p_approval_id:args.approval_id,p_note:args.note.trim()};break;
 case 'record_payment_execution':
  if(Object.keys(args).length!==1||!args.execution||typeof args.execution!=='object'||Array.isArray(args.execution)||!Array.isArray(args.execution.allocations)||args.execution.allocations.length<1||args.execution.allocations.length>100)return send(res,200,error(id,-32602,'Invalid payment execution'));
  rpc='portal_mcp_record_payment_execution';params={p_execution:args.execution};break;
 case 'search_bank_reconciliation':
  if(Object.keys(args).some(k=>!['status','limit','offset'].includes(k))||(args.limit!==undefined&&(!Number.isInteger(args.limit)||args.limit<1||args.limit>100))||(args.offset!==undefined&&(!Number.isInteger(args.offset)||args.offset<0)))return send(res,200,error(id,-32602,'Invalid reconciliation search'));
  rpc='portal_mcp_search_reconciliation';params={p_status:args.status||null,p_limit:args.limit||25,p_offset:args.offset||0};break;
 case 'confirm_bank_reconciliation':
  if(Object.keys(args).some(k=>!['matches','idempotency_key','note'].includes(k))||!Array.isArray(args.matches)||args.matches.length<1||args.matches.length>100||typeof args.idempotency_key!=='string'||!args.idempotency_key.trim()||args.idempotency_key.length>160||args.matches.some(v=>!v||typeof v!=='object'||!UUID.test(v.payment_request_id||'')||!UUID.test(v.bank_transaction_id||'')||(v.payment_execution_id!==undefined&&v.payment_execution_id!==null&&!UUID.test(v.payment_execution_id))||typeof v.amount!=='number'||v.amount<=0))return send(res,200,error(id,-32602,'Invalid reconciliation confirmation'));
  rpc='portal_mcp_confirm_bank_reconciliation';params={p_matches:args.matches,p_idempotency_key:args.idempotency_key,p_note:args.note||null};break;
 case 'enqueue_bank_statement_import':
  if(Object.keys(args).length!==2||!args.statement||typeof args.statement!=='object'||Array.isArray(args.statement)||!UUID.test(args.statement.bank_account_id||'')||!Array.isArray(args.statement.rows)||args.statement.rows.length<1||args.statement.rows.length>5000||typeof args.idempotency_key!=='string'||!args.idempotency_key.trim()||args.idempotency_key.length>160)return send(res,200,error(id,-32602,'Invalid bank statement import'));
  rpc='portal_mcp_enqueue_financial_job';params={p_job_type:'STATEMENT_IMPORT',p_payload:args.statement,p_idempotency_key:args.idempotency_key};break;
 case 'enqueue_reconciliation_suggestions':
  if(Object.keys(args).length!==2||!args.criteria||typeof args.criteria!=='object'||Array.isArray(args.criteria)||typeof args.idempotency_key!=='string'||!args.idempotency_key.trim()||args.idempotency_key.length>160)return send(res,200,error(id,-32602,'Invalid reconciliation suggestion job'));
  rpc='portal_mcp_enqueue_financial_job';params={p_job_type:'MATCH_SUGGESTIONS',p_payload:args.criteria,p_idempotency_key:args.idempotency_key};break;
 case 'get_financial_job': if(Object.keys(args).length!==1||!UUID.test(args.job_id||''))return send(res,200,error(id,-32602,'Invalid financial job'));rpc='portal_mcp_get_financial_job';params={p_job_id:args.job_id};break;
 case 'search_suppliers': rpc='portal_mcp_search_suppliers';params={p_search:args.search||null,p_limit:args.limit||25,p_offset:args.offset||0};break;
 case 'find_supplier_duplicates': if(!args.supplier||typeof args.supplier!=='object')return send(res,200,error(id,-32602,'Invalid supplier'));rpc='portal_mcp_find_supplier_duplicates';params={p_supplier:args.supplier};break;
 case 'create_supplier': if(!args.supplier||typeof args.supplier!=='object')return send(res,200,error(id,-32602,'Invalid supplier'));rpc='portal_mcp_create_supplier';params={p_supplier:args.supplier};break;
 case 'update_supplier': if(!UUID.test(args.supplier_id||'')||!Number.isInteger(args.expected_row_version)||typeof args.patch!=='object')return send(res,200,error(id,-32602,'Invalid supplier update'));rpc='portal_mcp_update_supplier';params={p_supplier_id:args.supplier_id,p_patch:args.patch,p_expected_row_version:args.expected_row_version};break;
 case 'import_suppliers': if(!Array.isArray(args.rows)||args.rows.length<1||args.rows.length>100)return send(res,200,error(id,-32602,'Supplier import requires 1-100 rows'));rpc='portal_mcp_import_suppliers';params={p_rows:args.rows,p_source_name:args.source_name||'MCP'};break;
 case 'search_payment_requests': rpc='portal_mcp_search_payment_requests';params={p_search:args.search||null,p_status:args.status||null,p_limit:args.limit||25,p_offset:args.offset||0};break;
 case 'create_payment_request': if(!args.request||typeof args.request!=='object')return send(res,200,error(id,-32602,'Invalid payment request'));rpc='portal_mcp_create_payment_request';params={p_request:args.request};break;
 case 'update_payment_request': if(!UUID.test(args.payment_request_id||'')||!Number.isInteger(args.expected_row_version)||typeof args.patch!=='object')return send(res,200,error(id,-32602,'Invalid payment update'));rpc='portal_mcp_update_payment_request';params={p_payment_request_id:args.payment_request_id,p_patch:args.patch,p_expected_row_version:args.expected_row_version};break;
 case 'import_payment_requests': if(!Array.isArray(args.rows)||args.rows.length<1||args.rows.length>100)return send(res,200,error(id,-32602,'Payment import requires 1-100 rows'));rpc='portal_mcp_import_payment_requests';params={p_rows:args.rows,p_source_name:args.source_name||'MCP'};break;
 case 'upload_payment_document': {
  if(Object.keys(args).length!==6||!UUID.test(args.payment_request_id||'')||!['INVOICE','RECEIPT','BANK_CONFIRMATION','OTHER'].includes(args.document_type)||!['application/pdf','image/png','image/jpeg'].includes(args.content_type)||typeof args.base64!=='string'||typeof args.idempotency_key!=='string'||!args.idempotency_key.trim()||args.idempotency_key.length>160)return send(res,200,error(id,-32602,'Invalid payment document'));
  const bytes=Buffer.from(args.base64,'base64'); if(!bytes.length||bytes.length>3*1024*1024)return send(res,200,error(id,-32602,'File exceeds 3 MiB'));
  const digest=crypto.createHash('sha256').update(bytes).digest('hex'); let prepared;
  try{
   prepared=await api('/rest/v1/rpc/portal_mcp_prepare_payment_attachment',token,{p_payment_request_id:args.payment_request_id,p_document_type:args.document_type,p_filename:args.filename,p_content_type:args.content_type,p_size:bytes.length,p_sha256:digest,p_idempotency_key:args.idempotency_key});
   if(prepared.status==='FINALIZED'){const result={status:'IDEMPOTENT_REPLAY',payment_request_document_id:prepared.payment_request_document_id,object_path:prepared.object_path,verified:true};return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:JSON.stringify(result)}],structuredContent:result,isError:false}});}
   if(prepared.status==='CLEANUP_PENDING'){await compensatePaymentAttachment(prepared.operation_id,token);return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:'Previous failed upload was cleaned; retry safely'}],isError:true}});}
   try{await upload('payment-request-attachments/'+prepared.object_path,token,args.content_type,bytes);}catch(e){if(e.status!==400)throw e;}
   const result=await api('/rest/v1/rpc/portal_mcp_finalize_payment_attachment',token,{p_operation_id:prepared.operation_id});
   return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:JSON.stringify(result)}],structuredContent:result,isError:false}});
  }catch(e){
   if(prepared?.operation_id){try{const cleanup=await compensatePaymentAttachment(prepared.operation_id,token);if(cleanup.status==='FINALIZED'){const result={status:'IDEMPOTENT_REPLAY',payment_request_document_id:cleanup.payment_request_document_id,object_path:cleanup.object_path,verified:true};return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:JSON.stringify(result)}],structuredContent:result,isError:false}});}}catch{}}
   return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:'Upload failed safely; retry with the same idempotency key'}],isError:true}});
  }
 }
 case 'request_payment_transition_approval': {
  const action={APPROVED:'PAYMENT_REQUEST.APPROVE',PAID:'PAYMENT_REQUEST.PAY',VERIFIED:'PAYMENT_REQUEST.VERIFY',CANCELLED:'PAYMENT_REQUEST.CANCEL'}[args.target_status];
  if(!action||!UUID.test(args.payment_request_id||'')||!Number.isInteger(args.expected_row_version)||typeof args.detail!=='object'||typeof args.reason!=='string'||args.reason.trim().length<3)return send(res,200,error(id,-32602,'Invalid payment approval'));
  rpc='portal_request_approval';params={p_action_code:action,p_resource_type:'PAYMENT_REQUEST',p_resource_id:args.payment_request_id,p_payload:{payment_request_id:args.payment_request_id,target_status:args.target_status,expected_row_version:args.expected_row_version,detail:args.detail},p_reason:args.reason};break;
 }
 case 'transition_payment_request': if(!UUID.test(args.payment_request_id||'')||!Number.isInteger(args.expected_row_version)||!['PENDING','APPROVED','PAID','VERIFIED','CANCELLED'].includes(args.target_status)||typeof args.detail!=='object'||(args.target_status!=='PENDING'&&!UUID.test(args.approval_id||'')))return send(res,200,error(id,-32602,'Invalid payment transition'));rpc='portal_mcp_transition_payment_request';params={p_payment_request_id:args.payment_request_id,p_target_status:args.target_status,p_expected_row_version:args.expected_row_version,p_approval_id:args.approval_id||null,p_detail:args.detail};break;
 case 'analyze_suppliers_payments': if(Object.keys(args).length)return send(res,200,error(id,-32602,'Unexpected arguments'));rpc='portal_mcp_analyze_suppliers_payments';params={};break;
 case 'list_policies':
  if(Object.keys(args).some(k=>k!=='search')||(args.search!==undefined&&(typeof args.search!=='string'||args.search.length>120)))return send(res,200,error(id,-32602,'Invalid search'));
  rpc='portal_mcp_list_policies';params={p_search:args.search||null};break;
 case 'read_policy':
  if(Object.keys(args).length!==1||!UUID.test(args.document_id||''))return send(res,200,error(id,-32602,'Invalid document ID'));
  rpc='portal_mcp_read_policy';params={p_document_id:args.document_id};break;
 case 'list_calculation_rules':
  if(Object.keys(args).some(k=>!['rule_type','lifecycle_status'].includes(k))||(args.rule_type!==undefined&&(typeof args.rule_type!=='string'||args.rule_type.length>80))||(args.lifecycle_status!==undefined&&!['DRAFT','APPROVED','ACTIVE','REPLACED','RETIRED'].includes(args.lifecycle_status)))return send(res,200,error(id,-32602,'Invalid rule filters'));
  rpc='portal_mcp_list_calculation_rules';params={p_rule_type:args.rule_type||null,p_lifecycle_status:args.lifecycle_status||null};break;
 case 'get_budget_actuals':
  if(Object.keys(args).length!==2||typeof args.from_month!=='string'||typeof args.to_month!=='string'||Number.isNaN(Date.parse(args.from_month))||Number.isNaN(Date.parse(args.to_month)))return send(res,200,error(id,-32602,'Invalid budget actual month range'));
  rpc='portal_mcp_budget_actuals';params={p_from_month:args.from_month,p_to_month:args.to_month};break;
 case 'get_monthly_expense_report':
  if((args.mode!==undefined&&!['summary','detailed','audit'].includes(args.mode))||Object.keys(args).some(k=>!['from_month','to_month','allocation_unit_id','mode'].includes(k))||typeof args.from_month!=='string'||typeof args.to_month!=='string'||Number.isNaN(Date.parse(args.from_month))||Number.isNaN(Date.parse(args.to_month))||args.to_month<args.from_month||(args.allocation_unit_id!==undefined&&args.allocation_unit_id!==null&&!UUID.test(args.allocation_unit_id)))return send(res,200,error(id,-32602,'Invalid monthly expense report request'));
  rpc='portal_mcp_monthly_expense_report';params={p_from_month:args.from_month,p_to_month:args.to_month,p_allocation_unit_id:args.allocation_unit_id||null,p_mode:args.mode||'summary'};break;
 case 'get_monthly_financial_report':
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if((args.mode!==undefined&&!['summary','detailed','audit'].includes(args.mode))||Object.keys(args).some(k=>!['from_month','to_month','allocation_unit_id','report_type','mode'].includes(k))||typeof args.from_month!=='string'||typeof args.to_month!=='string'||!/^\d{4}-(0[1-9]|1[0-2])-01$/.test(args.from_month)||!/^\d{4}-(0[1-9]|1[0-2])-01$/.test(args.to_month)||args.to_month<args.from_month||(args.allocation_unit_id!==undefined&&args.allocation_unit_id!==null&&!UUID.test(args.allocation_unit_id))||!['profit_loss','cashflow'].includes(args.report_type))return send(res,200,error(id,-32602,'Invalid monthly financial report request'));
  rpc='portal_mcp_monthly_financial_report';params={p_from_month:args.from_month,p_to_month:args.to_month,p_allocation_unit_id:args.allocation_unit_id||null,p_report_type:args.report_type,p_mode:args.mode||'summary'};break;
 case 'get_monthly_budget_report':
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if((args.mode!==undefined&&!['summary','detailed','audit'].includes(args.mode))||Object.keys(args).some(k=>!['from_month','to_month','allocation_unit_id','mode'].includes(k))||typeof args.from_month!=='string'||typeof args.to_month!=='string'||!/^\d{4}-(0[1-9]|1[0-2])-01$/.test(args.from_month)||!/^\d{4}-(0[1-9]|1[0-2])-01$/.test(args.to_month)||args.to_month<args.from_month||(args.allocation_unit_id!==undefined&&args.allocation_unit_id!==null&&!UUID.test(args.allocation_unit_id)))return send(res,200,error(id,-32602,'Invalid monthly budget report request'));
  rpc='portal_mcp_monthly_budget_report';params={p_from_month:args.from_month,p_to_month:args.to_month,p_allocation_unit_id:args.allocation_unit_id||null,p_mode:args.mode||'summary'};break;
 case 'get_workforce_reports':
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if(Object.keys(args).some(k=>!['report_id','from_month','to_month','daycare_ids','employee_id','mode'].includes(k))||!['R06','R07','R08'].includes(args.report_id)||typeof args.from_month!=='string'||typeof args.to_month!=='string'||!/^\d{4}-(0[1-9]|1[0-2])-01$/.test(args.from_month)||!/^\d{4}-(0[1-9]|1[0-2])-01$/.test(args.to_month)||args.to_month<args.from_month||(args.mode!==undefined&&!['summary','detailed','audit'].includes(args.mode))||(args.daycare_ids!==undefined&&(!Array.isArray(args.daycare_ids)||args.daycare_ids.length>100||args.daycare_ids.some(v=>!UUID.test(v))))||(args.employee_id!==undefined&&args.employee_id!==null&&!UUID.test(args.employee_id))||(args.report_id==='R08'&&!UUID.test(args.employee_id||'')))return send(res,200,error(id,-32602,'Invalid workforce report request'));
  rpc='portal_mcp_workforce_reports';params={p_report_id:args.report_id,p_from_month:args.from_month,p_to_month:args.to_month,p_daycare_ids:args.daycare_ids||null,p_employee_id:args.employee_id||null,p_mode:args.mode||'summary'};break;
 case 'preview_employee_budget_allocation':
  if(Object.keys(args).some(k=>!['employee_id','allocation_unit_id','budget_category_id','allocation_percent','effective_from','effective_to','source_provenance','idempotency_key'].includes(k))||!UUID.test(args.employee_id||'')||!UUID.test(args.allocation_unit_id||'')||!UUID.test(args.budget_category_id||'')||typeof args.allocation_percent!=='number'||args.allocation_percent<=0||args.allocation_percent>100||typeof args.effective_from!=='string'||Number.isNaN(Date.parse(args.effective_from))||(args.effective_to!==undefined&&args.effective_to!==null&&(typeof args.effective_to!=='string'||Number.isNaN(Date.parse(args.effective_to))))||!args.source_provenance||typeof args.source_provenance!=='object'||Array.isArray(args.source_provenance)||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8||args.idempotency_key.length>200)return send(res,200,error(id,-32602,'Invalid employee budget allocation Preview'));
  rpc='portal_mcp_preview_employee_budget_allocation';params={p_employee_id:args.employee_id,p_allocation_unit_id:args.allocation_unit_id,p_budget_category_id:args.budget_category_id,p_percent:args.allocation_percent,p_effective_from:args.effective_from,p_effective_to:args.effective_to||null,p_source_provenance:args.source_provenance,p_idempotency_key:args.idempotency_key.trim()};break;
 case 'request_employee_budget_allocation_approval':
  if(Object.keys(args).length!==2||!UUID.test(args.batch_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,'Invalid employee allocation approval request'));
  rpc='portal_mcp_request_employee_budget_allocation_approval';params={p_batch_id:args.batch_id,p_reason:args.reason.trim()};break;
 case 'commit_employee_budget_allocation':
  if(Object.keys(args).length!==3||!UUID.test(args.batch_id||'')||!UUID.test(args.approval_id||'')||!Number.isInteger(args.expected_row_version)||args.expected_row_version<1)return send(res,200,error(id,-32602,'Invalid employee allocation commit request'));
  rpc='portal_mcp_commit_employee_budget_allocation';params={p_batch_id:args.batch_id,p_approval_id:args.approval_id,p_expected_row_version:args.expected_row_version};break;
 case 'get_employee_budget_allocation_batch':
  if(Object.keys(args).length!==1||!UUID.test(args.batch_id||''))return send(res,200,error(id,-32602,'Invalid employee allocation batch ID'));
  rpc='portal_mcp_get_employee_budget_allocation_batch';params={p_batch_id:args.batch_id};break;
 case 'preview_department_expense_policies':
  if(Object.keys(args).length!==3||!Array.isArray(args.policies)||args.policies.length<1||args.policies.length>100||args.policies.some(p=>!p||typeof p!=='object'||Array.isArray(p)||Object.keys(p).some(k=>!['allocation_unit_id','source_type_code','expense_treatment','effective_from','effective_to','notes'].includes(k))||!UUID.test(p.allocation_unit_id||'')||p.expense_treatment!=='INTENTIONALLY_NON_BUDGETED')||!args.source_provenance||typeof args.source_provenance!=='object'||Array.isArray(args.source_provenance)||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8||args.idempotency_key.length>200)return send(res,200,error(id,-32602,'Invalid department expense policy Preview'));
  rpc='portal_mcp_preview_department_expense_policies';params={p_policies:args.policies,p_source_provenance:args.source_provenance,p_idempotency_key:args.idempotency_key.trim()};break;
 case 'request_department_expense_policy_approval':
  if(Object.keys(args).length!==2||!UUID.test(args.batch_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,'Invalid department expense policy approval request'));
  rpc='portal_mcp_request_department_expense_policy_approval';params={p_batch_id:args.batch_id,p_reason:args.reason.trim()};break;
 case 'commit_department_expense_policies':
  if(Object.keys(args).length!==3||!UUID.test(args.batch_id||'')||!UUID.test(args.approval_id||'')||!Number.isInteger(args.expected_row_version)||args.expected_row_version<1)return send(res,200,error(id,-32602,'Invalid department expense policy commit request'));
  rpc='portal_mcp_commit_department_expense_policies';params={p_batch_id:args.batch_id,p_approval_id:args.approval_id,p_expected_row_version:args.expected_row_version};break;
 case 'get_department_expense_policy_batch':
  if(Object.keys(args).length!==1||!UUID.test(args.batch_id||''))return send(res,200,error(id,-32602,'Invalid department expense policy batch ID'));
  rpc='portal_mcp_get_department_expense_policy_batch';params={p_batch_id:args.batch_id};break;
 case 'read_calculation_rule':
  if(Object.keys(args).some(k=>!['rule_key','version'].includes(k))||!UUID.test(args.rule_key||'')||(args.version!==undefined&&(!Number.isInteger(args.version)||args.version<1)))return send(res,200,error(id,-32602,'Invalid rule identity'));
  rpc='portal_mcp_read_calculation_rule';params={p_rule_key:args.rule_key,p_version:args.version||null};break;
 case 'preview_calculation_rule':
  if(Object.keys(args).length!==2||!args.payload||typeof args.payload!=='object'||Array.isArray(args.payload)||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8||args.idempotency_key.length>160)return send(res,200,error(id,-32602,'Rule Preview requires one payload and an idempotency key'));
  rpc='portal_mcp_preview_calculation_rule';params={p_payload:args.payload,p_idempotency_key:args.idempotency_key.trim()};break;
 case 'request_calculation_rule_approval':
  if(Object.keys(args).length!==2||!UUID.test(args.batch_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,'Invalid rule approval request'));
  rpc='portal_mcp_request_calculation_rule_approval';params={p_batch_id:args.batch_id,p_reason:args.reason.trim()};break;
 case 'commit_calculation_rule':
  if(Object.keys(args).length!==3||!UUID.test(args.batch_id||'')||!UUID.test(args.approval_id||'')||!Number.isInteger(args.expected_batch_version)||args.expected_batch_version<1)return send(res,200,error(id,-32602,'Invalid rule commit'));
  rpc='portal_mcp_commit_rule_instruction';params={p_batch_id:args.batch_id,p_approval_id:args.approval_id,p_expected_batch_version:args.expected_batch_version};break;
 case 'get_calculation_rule_batch':
  if(Object.keys(args).length!==1||!UUID.test(args.batch_id||''))return send(res,200,error(id,-32602,'Invalid rule batch'));
  rpc='portal_mcp_get_calculation_rule_batch';params={p_batch_id:args.batch_id};break;
 case 'preview_rule_applicability':
  if(Object.keys(args).length!==2||!args.payload||typeof args.payload!=='object'||Array.isArray(args.payload)||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8)return send(res,200,error(id,-32602,'Invalid applicability Preview'));
  rpc='portal_mcp_preview_rule_applicability';params={p_payload:args.payload,p_idempotency_key:args.idempotency_key.trim()};break;
 case 'request_rule_applicability_approval':
  if(Object.keys(args).length!==2||!UUID.test(args.batch_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3)return send(res,200,error(id,-32602,'Invalid applicability approval'));
  rpc='portal_mcp_request_rule_applicability_approval';params={p_batch_id:args.batch_id,p_reason:args.reason.trim()};break;
 case 'commit_rule_applicability':
  if(Object.keys(args).length!==3||!UUID.test(args.batch_id||'')||!UUID.test(args.approval_id||'')||!Number.isInteger(args.expected_batch_version))return send(res,200,error(id,-32602,'Invalid applicability commit'));
  rpc='portal_mcp_commit_rule_applicability';params={p_batch_id:args.batch_id,p_approval_id:args.approval_id,p_expected_batch_version:args.expected_batch_version};break;
 case 'preview_rule_override':
  if(Object.keys(args).length!==2||!args.payload||typeof args.payload!=='object'||Array.isArray(args.payload)||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8)return send(res,200,error(id,-32602,'Invalid override Preview'));
  rpc='portal_mcp_preview_rule_override';params={p_payload:args.payload,p_idempotency_key:args.idempotency_key.trim()};break;
 case 'request_rule_override_approval':
  if(Object.keys(args).length!==2||!UUID.test(args.batch_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3)return send(res,200,error(id,-32602,'Invalid override approval'));
  rpc='portal_mcp_request_rule_override_approval';params={p_batch_id:args.batch_id,p_reason:args.reason.trim()};break;
 case 'commit_rule_override':
  if(Object.keys(args).length!==3||!UUID.test(args.batch_id||'')||!UUID.test(args.approval_id||'')||!Number.isInteger(args.expected_batch_version))return send(res,200,error(id,-32602,'Invalid override commit'));
  rpc='portal_mcp_commit_rule_override';params={p_batch_id:args.batch_id,p_approval_id:args.approval_id,p_expected_batch_version:args.expected_batch_version};break;
 case 'read_calculation_result':
  if(Object.keys(args).length!==1||!UUID.test(args.calculation_result_id||''))return send(res,200,error(id,-32602,'Invalid calculation result'));
  rpc='portal_mcp_read_calculation_result';params={p_result_id:args.calculation_result_id};break;
 case 'resolve_calculation_rule':
  if(Object.keys(args).length!==3||typeof args.rule_type!=='string'||args.rule_type.length>80||typeof args.effective_date!=='string'||Number.isNaN(Date.parse(args.effective_date))||!args.runtime_context||typeof args.runtime_context!=='object'||Array.isArray(args.runtime_context))return send(res,200,error(id,-32602,'Invalid rule resolution request'));
  rpc='portal_mcp_resolve_calculation_rule';params={p_rule_type:args.rule_type,p_effective_date:args.effective_date,p_runtime_context:args.runtime_context};break;
 case 'execute_calculation_rule':
  if(Object.keys(args).some(k=>!['rule_type','effective_date','runtime_context','inputs','input_source_evidence','result_mode'].includes(k))||typeof args.rule_type!=='string'||typeof args.effective_date!=='string'||Number.isNaN(Date.parse(args.effective_date))||!args.runtime_context||typeof args.runtime_context!=='object'||Array.isArray(args.runtime_context)||!args.inputs||typeof args.inputs!=='object'||Array.isArray(args.inputs)||!args.input_source_evidence||typeof args.input_source_evidence!=='object'||Array.isArray(args.input_source_evidence)||(args.result_mode!==undefined&&!['CURRENT_RECALCULATION','HISTORICAL_LOCKED'].includes(args.result_mode)))return send(res,200,error(id,-32602,'Invalid governed calculation request'));
  rpc='portal_mcp_execute_calculation_rule';params={p_rule_type:args.rule_type,p_effective_date:args.effective_date,p_runtime_context:args.runtime_context,p_inputs:args.inputs,p_input_source_evidence:args.input_source_evidence,p_result_mode:args.result_mode||'CURRENT_RECALCULATION'};break;
 case 'list_daycares':
  if(Object.keys(args).length)return send(res,200,error(id,-32602,'Unexpected arguments'));
  rpc='portal_mcp_list_daycares';params={};break;
 case 'staff_by_daycare':
  if(Object.keys(args).length!==1||!UUID.test(args.daycare_id||''))return send(res,200,error(id,-32602,'Invalid daycare ID'));
  rpc='portal_mcp_staff_by_daycare';params={requested_daycare_id:args.daycare_id};break;
 case 'search_daycares':
  if(Object.keys(args).some(k=>!['search','limit','offset'].includes(k))||(args.search!==undefined&&(typeof args.search!=='string'||args.search.length>120))||(args.limit!==undefined&&(!Number.isInteger(args.limit)||args.limit<1||args.limit>100))||(args.offset!==undefined&&(!Number.isInteger(args.offset)||args.offset<0)))return send(res,200,error(id,-32602,'Invalid daycare search'));
  rpc='portal_mcp_search_daycares';params={p_search:args.search||null,p_limit:args.limit||25,p_offset:args.offset||0};break;
 case 'preview_daycare_import':
  if(Object.keys(args).some(k=>!['rows','source_name','idempotency_key'].includes(k))||!Array.isArray(args.rows)||args.rows.length<1||args.rows.length>100||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8||args.idempotency_key.length>160)return send(res,200,error(id,-32602,'Daycare preview requires 1-100 rows and an idempotency key'));
  rpc='portal_mcp_preview_daycare_import';params={p_rows:args.rows,p_source_name:args.source_name||'ChatGPT',p_idempotency_key:args.idempotency_key.trim()};break;
 case 'request_daycare_import_approval':
  if(Object.keys(args).length!==2||!UUID.test(args.batch_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,'Invalid daycare approval request'));
  rpc='portal_mcp_request_daycare_import_approval';params={p_batch_id:args.batch_id,p_reason:args.reason.trim()};break;
 case 'commit_daycare_import':
  if(Object.keys(args).length!==2||!UUID.test(args.batch_id||'')||!UUID.test(args.approval_id||''))return send(res,200,error(id,-32602,'Invalid daycare commit'));
  rpc='portal_mcp_commit_daycare_import';params={p_batch_id:args.batch_id,p_approval_id:args.approval_id};break;
 case 'data_capabilities':
  if(Object.keys(args).length)return send(res,200,error(id,-32602,'Unexpected arguments'));
  rpc='portal_mcp_data_capabilities';params={};break;
 case 'search_operational_data':
  if(!['employees','banking','payments','payroll'].includes(args.domain)||Object.keys(args).some(k=>!['domain','search','limit','offset'].includes(k))||(args.search!==undefined&&(typeof args.search!=='string'||args.search.length>120))||(args.limit!==undefined&&(!Number.isInteger(args.limit)||args.limit<1||args.limit>100))||(args.offset!==undefined&&(!Number.isInteger(args.offset)||args.offset<0||args.offset>10000)))return send(res,200,error(id,-32602,'Invalid operational search'));
  if(args.domain==='payroll'){rpc='portal_mcp_search_records';params={p_entity:'payroll_records',p_search:args.search||null,p_limit:args.limit||25,p_offset:args.offset||0};}
  else {rpc='portal_mcp_search_operational_data';params={p_domain:args.domain,p_search:args.search||null,p_limit:args.limit||25,p_offset:args.offset||0};}break;
 case 'analyze_operational_data':
  if(Object.keys(args).length!==1||!['employees','banking','payments','payroll'].includes(args.domain))return send(res,200,error(id,-32602,'Invalid analysis domain'));
  rpc='portal_mcp_analyze_operational_data';params={p_domain:args.domain};break;
 case 'find_employee_duplicates':
  if(Object.keys(args).length!==1||!args.employee||typeof args.employee!=='object'||Array.isArray(args.employee)||Object.keys(args.employee).some(k=>!['employee_code','national_id','email','phone'].includes(k)))return send(res,200,error(id,-32602,'Invalid employee duplicate request'));
  rpc='portal_mcp_find_employee_duplicates';params={p_employee:args.employee};break;
 case 'create_employee':
  if(Object.keys(args).length!==1||!args.employee||typeof args.employee!=='object'||Array.isArray(args.employee))return send(res,200,error(id,-32602,'Invalid employee'));
  rpc='portal_mcp_create_employee';params={p_employee:args.employee};break;
 case 'update_employee':
  if(Object.keys(args).length!==3||!UUID.test(args.employee_id||'')||!Number.isInteger(args.expected_row_version)||args.expected_row_version<1||!args.patch||typeof args.patch!=='object'||Array.isArray(args.patch)||!Object.keys(args.patch).length)return send(res,200,error(id,-32602,'Invalid employee update'));
  rpc='portal_mcp_update_employee';params={p_employee_id:args.employee_id,p_patch:args.patch,p_expected_row_version:args.expected_row_version};break;
 case 'import_employees':
  if(Object.keys(args).some(k=>!['rows','source_name'].includes(k))||!Array.isArray(args.rows)||args.rows.length<1||args.rows.length>100||(args.source_name!==undefined&&(typeof args.source_name!=='string'||args.source_name.length>120)))return send(res,200,error(id,-32602,'Employee import requires 1-100 rows'));
  rpc='portal_mcp_import_employees';params={p_rows:args.rows,p_source_name:args.source_name||'MCP'};break;
 case 'operational_catalog':
  if(Object.keys(args).length)return send(res,200,error(id,-32602,'Unexpected arguments'));
  rpc='portal_mcp_operational_contract_catalog';params={};break;
 case 'employee_profile':
  if(Object.keys(args).length!==1||!UUID.test(args.employee_id||''))return send(res,200,error(id,-32602,'Invalid employee ID'));
  rpc='portal_mcp_employee_profile';params={p_employee_id:args.employee_id};break;
 case 'preview_operational_changes':
  if(args.contract_version!=='1.0.0'||Object.keys(args).some(k=>!['contract_version','rows','source_name','source_provenance','idempotency_key'].includes(k))||!Array.isArray(args.rows)||args.rows.length<1||args.rows.length>1000||!args.source_provenance||typeof args.source_provenance!=='object'||Array.isArray(args.source_provenance)||Object.keys(args.source_provenance).length<1||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8||args.idempotency_key.length>160)return send(res,200,error(id,-32602,args.contract_version?'Operational preview requires contract_version 1.0.0, 1-1000 rows, source provenance, and an idempotency key':'VERSION_MISMATCH'));
  const correctionRows=args.rows.some(r=>{
   if(!r||typeof r!=='object')return false;
   const operation=typeof r.operation==='string'?r.operation.toUpperCase():typeof r.op==='string'?r.op.toUpperCase():'';
   if(['CREATE','INSERT','IMPORT'].includes(operation))return false;
   return ['UPDATE','PATCH','DELETE','CORRECTION'].includes(operation)||(r.record_id&&r.values&&typeof r.values==='object');
  });
  if(correctionRows){
   const reason=typeof args.source_provenance.reason==='string'?args.source_provenance.reason:args.source_provenance.correction_reason;
   if(typeof reason!=='string'||reason.trim().length<3||!Array.isArray(args.source_provenance.affected_records)||typeof args.source_provenance.historical_impact!=='string'||!args.source_provenance.historical_impact.trim())return send(res,200,error(id,-32602,'Correction reason, affected records, and historical impact are required'));
  }
  if(args.rows.some(r=>r?.entity==='employees'&&r?.record_id&&r?.values&&['employee_code','national_id','first_name','last_name'].some(k=>Object.prototype.hasOwnProperty.call(r.values,k)))&&args.source_provenance.enhanced_confirmation!==true)return send(res,200,error(id,-32602,'Enhanced confirmation is required for identity-sensitive employee corrections'));
  rpc='portal_mcp_preview_operational_changes';params={p_contract_version:args.contract_version,p_rows:args.rows,p_source_name:args.source_name||'ChatGPT',p_source_provenance:args.source_provenance,p_idempotency_key:args.idempotency_key.trim()};break;
 case 'preview_bank_source_registration': {
  const allowed=new Set(['contract_version','files','idempotency_key']);
  const validFile=f=>f&&typeof f==='object'&&!Array.isArray(f)&&Object.keys(f).every(k=>['source_file_name','source_file_sha256','source_sheet_name','reporting_month','source_fingerprint','rows'].includes(k))&&typeof f.source_file_name==='string'&&f.source_file_name.length>0&&f.source_file_name.length<=500&&/^[0-9a-f]{64}$/.test(f.source_file_sha256||'')&&typeof f.source_sheet_name==='string'&&f.source_sheet_name.length>0&&f.source_sheet_name.length<=200&&/^\d{4}-\d{2}-01$/.test(f.reporting_month||'')&&typeof f.source_fingerprint==='string'&&f.source_fingerprint.length>=8&&Array.isArray(f.rows)&&f.rows.length>=1&&f.rows.length<=2000&&f.rows.every(row=>row&&typeof row==='object'&&!Array.isArray(row)&&Object.keys(row).every(k=>['original_row','source_record_id','source_fingerprint','payload'].includes(k))&&Number.isInteger(row.original_row)&&row.original_row>=1&&typeof row.source_fingerprint==='string'&&row.source_fingerprint.length>=8&&row.payload&&typeof row.payload==='object'&&!Array.isArray(row.payload));
  if(args.contract_version!=='1.0.0'||Object.keys(args).some(k=>!allowed.has(k))||!Array.isArray(args.files)||args.files.length<1||args.files.length>20||!args.files.every(validFile)||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8||args.idempotency_key.length>160)return send(res,200,error(id,-32602,args.contract_version?'Invalid governed bank source registration':'VERSION_MISMATCH'));
  const rows=args.files.map(file=>({entity:'bank_source_files',values:file}));
  const sourceProvenance={source_system:'BANK_FILE',reporting_months:[...new Set(args.files.map(file=>file.reporting_month))],files:args.files.map(file=>({source_file_name:file.source_file_name,source_file_sha256:file.source_file_sha256,source_fingerprint:file.source_fingerprint,row_count:file.rows.length}))};
  rpc='portal_mcp_preview_operational_changes';params={p_contract_version:args.contract_version,p_rows:rows,p_source_name:'Governed bank source registration',p_source_provenance:sourceProvenance,p_idempotency_key:args.idempotency_key.trim()};break;
 }
 case 'request_operational_approval':
  if(Object.keys(args).length!==3||args.contract_version!=='1.0.0'||!UUID.test(args.batch_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,args.contract_version?'Invalid operational approval request':'VERSION_MISMATCH'));
  rpc='portal_mcp_request_operational_approval';params={p_contract_version:args.contract_version,p_batch_id:args.batch_id,p_reason:args.reason.trim()};break;
 case 'commit_operational_changes':
  if(Object.keys(args).length!==3||args.contract_version!=='1.0.0'||!UUID.test(args.batch_id||'')||!UUID.test(args.approval_id||''))return send(res,200,error(id,-32602,args.contract_version?'Invalid operational commit':'VERSION_MISMATCH'));
  rpc='portal_mcp_commit_operational_changes_v1';params={p_batch_id:args.batch_id,p_approval_id:args.approval_id,p_contract_version:args.contract_version};break;
 case 'get_operational_batch':
  if(Object.keys(args).length!==1||!UUID.test(args.batch_id||''))return send(res,200,error(id,-32602,'Invalid operational batch'));
  rpc='portal_mcp_get_operational_batch';params={p_batch_id:args.batch_id};break;
 case 'get_operational_batch_status':
  if(Object.keys(args).length!==1||!UUID.test(args.batch_id||''))return send(res,200,error(id,-32602,'Invalid operational batch status request'));
  rpc='portal_mcp_get_operational_batch_status';params={p_batch_id:args.batch_id};break;
 case 'get_operational_batch_page':
  if(Object.keys(args).some(k=>!['batch_id','detail_type','limit','cursor'].includes(k))||!UUID.test(args.batch_id||'')||!['staged_rows','committed_records','record_audit','authorization_audit','source_lineage','discrepancies'].includes(args.detail_type)||(args.limit!==undefined&&(!Number.isInteger(args.limit)||args.limit<1||args.limit>100))||(args.cursor!==undefined&&args.cursor!==null&&(typeof args.cursor!=='string'||args.cursor.length>500)))return send(res,200,error(id,-32602,'Invalid operational batch page request'));
  rpc='portal_mcp_get_operational_batch_page';params={p_batch_id:args.batch_id,p_detail_type:args.detail_type,p_limit:args.limit||25,p_cursor:args.cursor||null};break;
 case 'portal_mcp_list_operational_exceptions':
  if(Object.keys(args).some(k=>!['batch_id','entity_domain','reporting_month','related_daycare_id','related_child_id','related_employee_id','status','exception_type','limit','offset'].includes(k))||(['batch_id','related_daycare_id','related_child_id','related_employee_id'].some(k=>args[k]!==undefined&&!UUID.test(args[k])))||(args.reporting_month!==undefined&&(typeof args.reporting_month!=='string'||Number.isNaN(Date.parse(args.reporting_month))))||(args.limit!==undefined&&(!Number.isInteger(args.limit)||args.limit<1||args.limit>500))||(args.offset!==undefined&&(!Number.isInteger(args.offset)||args.offset<0)))return send(res,200,error(id,-32602,'Invalid exception filters'));
  rpc='portal_mcp_list_operational_exceptions';params={p_batch_id:args.batch_id||null,p_entity_domain:args.entity_domain||null,p_reporting_month:args.reporting_month||null,p_related_daycare_id:args.related_daycare_id||null,p_related_child_id:args.related_child_id||null,p_related_employee_id:args.related_employee_id||null,p_status:args.status||null,p_exception_type:args.exception_type||null,p_limit:args.limit||100,p_offset:args.offset||0};break;
 case 'portal_mcp_operational_exception_summary':
  if(Object.keys(args).some(k=>!['canonical_domain','exception_subtype','school_year_id','reporting_month','related_daycare_id','status'].includes(k))||(['school_year_id','related_daycare_id'].some(k=>args[k]!==undefined&&!UUID.test(args[k])))||(args.reporting_month!==undefined&&(typeof args.reporting_month!=='string'||Number.isNaN(Date.parse(args.reporting_month)))))return send(res,200,error(id,-32602,'Invalid exception summary filters'));
  rpc='portal_mcp_operational_exception_summary';params={p_canonical_domain:args.canonical_domain||null,p_exception_subtype:args.exception_subtype||null,p_school_year_id:args.school_year_id||null,p_reporting_month:args.reporting_month||null,p_related_daycare_id:args.related_daycare_id||null,p_status:args.status||null};break;
 case 'portal_mcp_get_operational_exception':
  if(Object.keys(args).length!==1||!UUID.test(args.exception_id||''))return send(res,200,error(id,-32602,'Invalid exception ID'));
  rpc='portal_mcp_get_operational_exception';params={p_exception_id:args.exception_id};break;
 case 'portal_mcp_register_batch_exceptions':
  if(Object.keys(args).length!==1||!UUID.test(args.batch_id||''))return send(res,200,error(id,-32602,'Invalid exception batch ID'));
  rpc='portal_mcp_register_batch_exceptions';params={p_batch_id:args.batch_id};break;
 case 'portal_mcp_resolve_operational_exception':
  if(Object.keys(args).some(k=>!['exception_id','manual_decision','resolution_note','resolution_batch_id','evidence_payload'].includes(k))||!UUID.test(args.exception_id||'')||typeof args.manual_decision!=='string'||!args.manual_decision.trim()||typeof args.resolution_note!=='string'||!args.resolution_note.trim()||(args.resolution_batch_id!==undefined&&args.resolution_batch_id!==null&&!UUID.test(args.resolution_batch_id))||(args.evidence_payload!==undefined&&(typeof args.evidence_payload!=='object'||Array.isArray(args.evidence_payload))))return send(res,200,error(id,-32602,'Invalid exception resolution'));
  rpc='portal_mcp_resolve_operational_exception';params={p_exception_id:args.exception_id,p_manual_decision:args.manual_decision.trim(),p_resolution_note:args.resolution_note.trim(),p_resolution_batch_id:args.resolution_batch_id||null,p_evidence_payload:args.evidence_payload||{}};break;
 case 'list_operational_batches':
  if(Object.keys(args).some(k=>!['entity','month','status','source','limit','offset'].includes(k))||(args.entity!==undefined&&(typeof args.entity!=='string'||!/^[a-z_]{1,80}$/i.test(args.entity)))||(args.month!==undefined&&(typeof args.month!=='string'||Number.isNaN(Date.parse(args.month))))||(args.status!==undefined&&!['READY','CONFLICTS','COMMITTED'].includes(args.status))||(args.source!==undefined&&(typeof args.source!=='string'||args.source.length>120))||(args.limit!==undefined&&(!Number.isInteger(args.limit)||args.limit<1||args.limit>100))||(args.offset!==undefined&&(!Number.isInteger(args.offset)||args.offset<0||args.offset>10000)))return send(res,200,error(id,-32602,'Invalid operational batch filters'));
  rpc='portal_mcp_list_operational_batches';params={p_entity:args.entity||null,p_month:args.month||null,p_status:args.status||null,p_source:args.source||null,p_limit:args.limit||25,p_offset:args.offset||0};break;
 case 'register_source_evidence_bundle': {
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if(Object.keys(args).some(k=>!['task_id','operation_id','idempotency_key','encoding','bundle_base64'].includes(k))||typeof args.task_id!=='string'||args.task_id.trim().length<8||args.task_id.length>200||!UUID.test(args.operation_id||'')||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8||args.idempotency_key.length>160||args.encoding!=='gzip+base64'||typeof args.bundle_base64!=='string'||args.bundle_base64.length<16||args.bundle_base64.length>5000000)return send(res,200,error(id,-32602,'Invalid compressed source-evidence bundle'));
  let bundle;
  try {
   const raw=zlib.gunzipSync(Buffer.from(args.bundle_base64,'base64'));
   if(raw.length>20000000) return send(res,200,error(id,-32602,'Decompressed source-evidence bundle exceeds 20MB'));
   bundle=JSON.parse(raw.toString('utf8'));
  } catch(e) { return send(res,200,error(id,-32602,'Invalid gzip+base64 source-evidence bundle')); }
  if(!bundle||!Array.isArray(bundle.source_batches)||!Array.isArray(bundle.source_rows)||bundle.source_batches.length<1||bundle.source_rows.length<1||bundle.source_rows.length>20000)return send(res,200,error(id,-32602,'Bundle must contain source_batches and source_rows'));
  rpc='portal_mcp_register_source_evidence';params={p_task_id:args.task_id.trim(),p_operation_id:args.operation_id,p_idempotency_key:args.idempotency_key.trim(),p_source_batches:bundle.source_batches,p_source_rows:bundle.source_rows};break;
 }
 case 'resolve_source_lineage':
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if(Object.keys(args).some(k=>!['task_id','operation_id','idempotency_key','target_batch_id','source_system','source_file'].includes(k))||typeof args.task_id!=='string'||args.task_id.trim().length<8||args.task_id.length>200||!UUID.test(args.operation_id||'')||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8||args.idempotency_key.length>160||!UUID.test(args.target_batch_id||'')||(args.source_system!==undefined&&(typeof args.source_system!=='string'||args.source_system.length>120))||(args.source_file!==undefined&&(typeof args.source_file!=='string'||args.source_file.length>500)))return send(res,200,error(id,-32602,'Invalid source lineage resolution request'));
  rpc='portal_mcp_resolve_source_lineage';params={p_task_id:args.task_id.trim(),p_operation_id:args.operation_id,p_idempotency_key:args.idempotency_key.trim(),p_target_batch_id:args.target_batch_id,p_source_system:args.source_system||null,p_source_file:args.source_file||null};break;
 case 'register_source_evidence':
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if(Object.keys(args).some(k=>!['task_id','operation_id','idempotency_key','source_batches','source_rows'].includes(k))||typeof args.task_id!=='string'||args.task_id.trim().length<8||args.task_id.length>200||!UUID.test(args.operation_id||'')||typeof args.idempotency_key!=='string'||args.idempotency_key.trim().length<8||args.idempotency_key.length>160||!Array.isArray(args.source_batches)||args.source_batches.length<1||args.source_batches.length>20||!Array.isArray(args.source_rows)||args.source_rows.length<1||args.source_rows.length>2000)return send(res,200,error(id,-32602,'Source evidence registration requires task, operation, idempotency key, source batches, and source rows'));
  if(args.source_batches.some(b=>!b||typeof b!=='object'||!b.source_batch_id||!b.source_file||!b.source_domain||!b.source_file_fingerprint)||args.source_rows.some(r=>!r||typeof r!=='object'||!r.source_batch_id||!Number.isInteger(r.source_row_number)||r.source_row_number<1||!r.row_fingerprint||r.original_payload===undefined))return send(res,200,error(id,-32602,'Every source batch and source row requires preserved identity, fingerprint, and payload'));
  rpc='portal_mcp_register_source_evidence';params={p_task_id:args.task_id.trim(),p_operation_id:args.operation_id,p_idempotency_key:args.idempotency_key.trim(),p_source_batches:args.source_batches,p_source_rows:args.source_rows};break;
 case 'get_bank_report_preparation_policy':
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if(Object.keys(args).length)return send(res,200,error(id,-32602,'Unexpected arguments'));
  rpc='portal_bank_report_preparation_policy';params={};break;
 case 'production_inventory_scan':
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if(Object.keys(args).length!==1||args.project_id!=='vyyfuaqmbxvfqgbfqooc')return send(res,200,error(id,-32602,'Invalid Production project'));
  rpc='portal_director_production_inventory_scan';params={p_project_id:'vyyfuaqmbxvfqgbfqooc'};break;
 case 'preview_lineage_reconciliation':
  if(!isDirector||Object.keys(args).length!==3||typeof args.task_id!=='string'||!Array.isArray(args.batch_ids)||args.batch_ids.length!==2||!args.batch_ids.every(x=>UUID.test(x))||typeof args.idempotency_key!=='string'||args.idempotency_key.length<8)return send(res,200,error(id,-32602,'Invalid lineage reconciliation Preview'));
  rpc='portal_mcp_preview_lineage_reconciliation';params={p_task_id:args.task_id,p_batch_ids:args.batch_ids,p_idempotency_key:args.idempotency_key};break;
 case 'request_lineage_reconciliation_approval':
  if(!isDirector||Object.keys(args).length!==2||!UUID.test(args.operation_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3)return send(res,200,error(id,-32602,'Invalid lineage reconciliation approval'));
  rpc='portal_mcp_request_lineage_reconciliation_approval';params={p_operation_id:args.operation_id,p_reason:args.reason.trim()};break;
 case 'commit_lineage_reconciliation':
  if(!isDirector||Object.keys(args).length!==2||!UUID.test(args.operation_id||'')||!UUID.test(args.approval_id||''))return send(res,200,error(id,-32602,'Invalid lineage reconciliation commit'));
  rpc='portal_mcp_commit_lineage_reconciliation';params={p_operation_id:args.operation_id,p_approval_id:args.approval_id};break;
 case 'search_operational_records':
  if(Object.keys(args).some(k=>!['entity','search','limit','offset'].includes(k))||typeof args.entity!=='string'||!/^[a-z_]{1,80}$/.test(args.entity)||(args.search!==undefined&&(typeof args.search!=='string'||args.search.length>120))||(args.limit!==undefined&&(!Number.isInteger(args.limit)||args.limit<1||args.limit>100))||(args.offset!==undefined&&(!Number.isInteger(args.offset)||args.offset<0||args.offset>10000)))return send(res,200,error(id,-32602,'Invalid operational record search'));
  rpc='portal_mcp_search_records';params={p_entity:args.entity,p_search:args.search||null,p_limit:args.limit||25,p_offset:args.offset||0};break;
 case 'get_operational_record':
  if(Object.keys(args).length!==2||typeof args.entity!=='string'||!/^[a-z_]{1,80}$/.test(args.entity)||!UUID.test(args.record_id||''))return send(res,200,error(id,-32602,'Invalid operational record request'));
  rpc='portal_mcp_get_record';params={p_entity:args.entity,p_record_id:args.record_id};break;
 case 'operational_report':
  if(Object.keys(args).length)return send(res,200,error(id,-32602,'Unexpected arguments'));
  rpc='portal_mcp_operational_report';params={};break;
 case 'get_tuition_collection_status':
  if(!isDirector)return send(res,200,error(id,-32003,'Director authorization required'));
  if(Object.keys(args).some(k=>!['from_month','to_month','daycare_id','child_id','classroom_id','mode','limit','offset'].includes(k))||typeof args.from_month!=='string'||typeof args.to_month!=='string'||!/^\d{4}-(0[1-9]|1[0-2])-01$/.test(args.from_month)||!/^\d{4}-(0[1-9]|1[0-2])-01$/.test(args.to_month)||args.to_month<args.from_month||['daycare_id','child_id','classroom_id'].some(k=>args[k]!=null&&(typeof args[k]!=='string'||!UUID.test(args[k])))||(args.mode!==undefined&&!['summary','gaps','missing','classes','detail'].includes(args.mode))||(args.mode==='detail'&&!args.child_id)||(args.limit!==undefined&&(!Number.isInteger(args.limit)||args.limit<1||args.limit>100))||(args.offset!==undefined&&(!Number.isInteger(args.offset)||args.offset<0)))return send(res,200,error(id,-32602,'Invalid tuition collection status request'));
  rpc='portal_mcp_tuition_collection_status';params={p_from_month:args.from_month,p_to_month:args.to_month,p_daycare_id:args.daycare_id||null,p_child_id:args.child_id||null,p_classroom_id:args.classroom_id||null,p_mode:args.mode||'summary',p_limit:args.limit??50,p_offset:args.offset??0};break;
 case 'child_reconciliation':
  if(Object.keys(args).some(k=>!['month','daycare_id','child_id'].includes(k))||typeof args.month!=='string'||Number.isNaN(Date.parse(args.month))||(args.daycare_id!==undefined&&!UUID.test(args.daycare_id))||(args.child_id!==undefined&&!UUID.test(args.child_id)))return send(res,200,error(id,-32602,'Invalid child reconciliation request'));
  rpc='portal_mcp_child_reconciliation';params={p_month:args.month,p_daycare_id:args.daycare_id||null,p_child_id:args.child_id||null};break;
 case 'archive_operational_record':
  if(Object.keys(args).length!==5||typeof args.entity!=='string'||!/^[a-z_]{1,80}$/.test(args.entity)||!UUID.test(args.record_id||'')||!Number.isInteger(args.expected_row_version)||args.expected_row_version<1||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500||!UUID.test(args.approval_id||''))return send(res,200,error(id,-32602,'Invalid operational archive request'));
  rpc='portal_mcp_archive_operational_record';params={p_entity:args.entity,p_record_id:args.record_id,p_expected_row_version:args.expected_row_version,p_reason:args.reason.trim(),p_approval_id:args.approval_id};break;
 case 'create_policy':
  if(Object.keys(args).some(k=>!['title','category','body'].includes(k))||typeof args.title!=='string'||!args.title.trim()||args.title.length>200||(args.category!==undefined&&(typeof args.category!=='string'||args.category.length>120))||(args.body!==undefined&&(typeof args.body!=='string'||args.body.length>100000)))return send(res,200,error(id,-32602,'Invalid policy'));
  rpc='portal_mcp_create_policy';params={p_title:args.title,p_category:args.category||'כללי',p_body:args.body||''};break;
 case 'update_policy':
  if(Object.keys(args).length!==5||!UUID.test(args.document_id||'')||typeof args.title!=='string'||!args.title.trim()||args.title.length>200||typeof args.category!=='string'||args.category.length>120||typeof args.body!=='string'||args.body.length>100000||typeof args.expected_updated_at!=='string'||Number.isNaN(Date.parse(args.expected_updated_at)))return send(res,200,error(id,-32602,'Invalid policy update'));
  rpc='portal_mcp_update_policy';params={p_document_id:args.document_id,p_title:args.title,p_category:args.category,p_body:args.body,p_expected_updated_at:args.expected_updated_at};break;
 case 'request_policy_archive_approval':
  if(Object.keys(args).length!==2||!UUID.test(args.document_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,'Invalid approval request'));
  rpc='portal_request_approval';params={p_action_code:'POLICY.DELETE',p_resource_type:'POLICY',p_resource_id:args.document_id,p_payload:{document_id:args.document_id,reason:args.reason.trim()},p_reason:args.reason};break;
 case 'archive_policy':
  if(Object.keys(args).length!==3||!UUID.test(args.document_id||'')||!UUID.test(args.approval_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,'Invalid archive request'));
  rpc='portal_mcp_archive_policy';params={p_document_id:args.document_id,p_approval_id:args.approval_id,p_reason:args.reason};break;
 case 'request_bulk_policy_archive_approval':
  if(Object.keys(args).length!==2||!Array.isArray(args.document_ids)||args.document_ids.length<1||args.document_ids.length>50||new Set(args.document_ids).size!==args.document_ids.length||args.document_ids.some(v=>!UUID.test(v))||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,'Invalid bulk approval request'));
  rpc='portal_request_approval';params={p_action_code:'POLICY.BULK',p_resource_type:'POLICY',p_resource_id:null,p_payload:{document_ids:args.document_ids,reason:args.reason.trim()},p_reason:args.reason};break;
 case 'bulk_archive_policies':
  if(Object.keys(args).length!==3||!Array.isArray(args.document_ids)||args.document_ids.length<1||args.document_ids.length>50||new Set(args.document_ids).size!==args.document_ids.length||args.document_ids.some(v=>!UUID.test(v))||!UUID.test(args.approval_id||'')||typeof args.reason!=='string'||args.reason.trim().length<3||args.reason.length>500)return send(res,200,error(id,-32602,'Invalid bulk request'));
  rpc='portal_mcp_bulk_archive_policies';params={p_document_ids:args.document_ids,p_approval_id:args.approval_id,p_reason:args.reason};break;
 case 'upload_policy_file': {
  if(Object.keys(args).length!==4||!UUID.test(args.document_id||'')||typeof args.filename!=='string'||!args.filename.trim()||args.filename.length>120||!['application/pdf','image/png','image/jpeg','text/plain'].includes(args.content_type)||typeof args.base64!=='string'||args.base64.length>4194304||!/^[A-Za-z0-9+/]+={0,2}$/.test(args.base64))return send(res,200,error(id,-32602,'Invalid file'));
  const bytes=Buffer.from(args.base64,'base64');
  if(!bytes.length||bytes.length>3*1024*1024)return send(res,200,error(id,-32602,'File exceeds 3 MiB'));
  const safeName=args.filename.trim().replace(/[^A-Za-z0-9._-]+/g,'_').slice(0,120)||'attachment';
  const objectPath=`policy-attachments/${user.id}/${args.document_id}/${crypto.randomUUID()}-${safeName}`;
  try{
   await upload(objectPath,token,args.content_type,bytes);
   const result=await api('/rest/v1/rpc/portal_mcp_record_file',token,{p_document_id:args.document_id,p_object_path:objectPath.replace('policy-attachments/',''),p_size:bytes.length,p_content_type:args.content_type});
   return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:JSON.stringify(result)}],structuredContent:result,isError:false}});
  }catch(e){return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:e.status===403?'Permission denied':'Upload failed'}],isError:true}});}
 }
 case 'download_policy_file': {
  if(Object.keys(args).length!==1||typeof args.object_path!=='string'||args.object_path.length>500||args.object_path.startsWith('/')||args.object_path.includes('..')||!new RegExp('^'+user.id+'/[0-9a-f-]{36}/[0-9a-f-]{36}-[A-Za-z0-9._-]+$','i').test(args.object_path))return send(res,200,error(id,-32602,'Invalid object path'));
  try{
   const result=await download(args.object_path,token);
   return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:JSON.stringify(result)}],structuredContent:result,isError:false}});
  }catch(e){return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:e.status===403?'Permission denied':'Download failed'}],isError:true}});}
 }
 }
 const originOperation={preview_operational_changes:'PREVIEW',preview_bank_source_registration:'PREVIEW',preview_daycare_import:'PREVIEW',request_operational_approval:'APPROVAL',request_daycare_import_approval:'APPROVAL',request_supplier_bank_verification_approval:'APPROVAL',request_payment_transition_approval:'APPROVAL',request_policy_archive_approval:'APPROVAL',request_bulk_policy_archive_approval:'APPROVAL',commit_operational_changes:'COMMIT',commit_daycare_import:'COMMIT',verify_supplier_bank_detail:'COMMIT',transition_payment_request:'COMMIT',register_source_evidence:'PREVIEW',register_source_evidence_bundle:'PREVIEW',archive_operational_record:'ARCHIVE',archive_policy:'DELETE',bulk_archive_policies:'DELETE'}[name];
 if(originOperation)try{await recordRequestOrigin(req,token,originOperation,name,resource);}catch(e){return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:'Request-origin audit unavailable'}],isError:true}});}
 try{
  const timeoutMs=name==='commit_operational_changes'?OPERATIONAL_COMMIT_REQUEST_TIMEOUT_MS:DEFAULT_SUPABASE_REQUEST_TIMEOUT_MS;
  const result=await api('/rest/v1/rpc/'+rpc,token,params,timeoutMs);
  let structuredContent=toStructuredContent(result);
  if(REPORT_TOOLS_WITH_EXCEPTION_CONTEXT.has(name)){
   const exceptionSummary=await api('/rest/v1/rpc/portal_mcp_operational_exception_summary',token,{
    p_canonical_domain:null,p_exception_subtype:null,p_school_year_id:null,
    p_reporting_month:args.from_month===args.to_month?args.from_month:(args.month||null),
    p_related_daycare_id:args.daycare_id||null,p_status:null
   },timeoutMs);
   if(structuredContent&&typeof structuredContent==='object'&&!Array.isArray(structuredContent))structuredContent={...structuredContent,exception_summary:exceptionSummary};
  }
  if(name==='get_operational_batch_page'&&Buffer.byteLength(JSON.stringify(structuredContent),'utf8')>MAX_OPERATIONAL_BATCH_PAGE_RESPONSE_BYTES)return send(res,200,error(id,-32001,'Operational batch page exceeds response-size limit; reduce limit and retry with the same cursor'));
  return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:JSON.stringify(structuredContent)}],structuredContent,isError:false}});
 }catch(e){
  const diagnosticId=mcpDiagnostic(req,m.method,name,rpc,isDirector?'DIRECTOR':'MANAGER',e);
  const safeMessage=redactUpstreamDiagnostic(e.upstreamMessage||'Upstream request rejected');
  const detail=e.status===401?'Session expired or invalid':e.status===403?'Permission denied':(e.upstreamCode||'UPSTREAM_ERROR')+': '+safeMessage;
  const stagePrefix='COMMIT_STAGE_DIAGNOSTIC:';
  const stageText=String(e.upstreamMessage||'');
  let stageDiagnostic;
  const stageStart=stageText.indexOf(stagePrefix);
  if(stageStart>=0){try{stageDiagnostic=JSON.parse(stageText.slice(stageStart+stagePrefix.length).split('\n')[0]);}catch{stageDiagnostic=undefined;}}
  const structured={error_code:e.upstreamCode||'UPSTREAM_ERROR',message:safeMessage,rpc,diagnostic_id:diagnosticId};
  if(stageDiagnostic&&typeof stageDiagnostic==='object')structured.stage_diagnostic=stageDiagnostic;
  return send(res,200,{jsonrpc:'2.0',id,result:{content:[{type:'text',text:detail}],structuredContent:structured,isError:true}});
 }
};
