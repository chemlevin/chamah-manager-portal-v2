-- Preview had not received the historical operational_import_runs catalog
-- wrapper. Keep the entity contract explicit so both environments converge.
alter table public.canonical_source_rows
  add column if not exists source_system text,
  add column if not exists source_file text,
  add column if not exists reporting_month date;

create or replace function private.portal_mcp_entity_meta(p_entity text)
returns jsonb language sql stable
set search_path=public,private,pg_temp
as $$
  select case when p_entity='bank_source_files' then jsonb_build_object(
    'id','import_batch_id','stable',jsonb_build_array('source_file_sha256'),
    'generic',false,
    'required',jsonb_build_array('source_file_name','source_file_sha256','source_sheet_name','reporting_month','source_fingerprint','rows'),
    'writable',jsonb_build_array('source_file_name','source_file_sha256','source_sheet_name','reporting_month','source_fingerprint','rows')
  ) when p_entity='operational_import_runs' then jsonb_build_object(
    'table','operational_import_runs','id','import_run_id','stable',jsonb_build_array('import_code'),
    'generic',true,
    'required',jsonb_build_array('import_code','domain','source_name','source_file','reporting_months','expected_source_rows','persisted_component_rows','created_child_records','execution_batches','reconciliation','status'),
    'writable',jsonb_build_array('import_code','domain','source_name','source_file','reporting_months','expected_source_rows','persisted_component_rows','created_child_records','execution_batches','reconciliation','status')
  ) else private.portal_mcp_entity_meta_before_governed_bank_import_v1(p_entity) end
$$;

revoke all on function private.portal_mcp_entity_meta(text) from public,anon,authenticated;
