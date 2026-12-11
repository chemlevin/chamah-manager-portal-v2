-- Governed Production bank import closure.
-- Source files are registered through the same Preview -> Approval -> Commit
-- envelope as every other operational write. Preview performs a transactional
-- dry-run through the exact Commit apply functions, so table constraints,
-- foreign keys, uniqueness and triggers cannot diverge from Commit.

create table if not exists public.operational_import_runs (
  import_run_id uuid primary key default gen_random_uuid(),
  import_code text not null unique,
  domain text not null,
  source_name text not null,
  source_file text not null,
  reporting_months date[] not null,
  expected_source_rows integer not null check (expected_source_rows >= 0),
  persisted_component_rows integer not null check (persisted_component_rows >= 0),
  created_child_records integer not null default 0 check (created_child_records >= 0),
  execution_batches jsonb not null,
  reconciliation jsonb not null,
  status text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by_user_id uuid references auth.users(id),
  updated_by_user_id uuid references auth.users(id),
  row_version integer not null default 1 check (row_version > 0),
  constraint operational_import_runs_status_check
    check (status = any (array['VERIFIED'::text,'SUPERSEDED'::text]))
);

alter table public.canonical_source_rows
  add column if not exists source_system text,
  add column if not exists source_file text,
  add column if not exists reporting_month date;

create or replace function private.portal_bank_source_import_batch_id(p_sha256 text)
returns uuid
language sql immutable
set search_path=public,private,pg_temp
as $$
  select (
    substr(md5('CHAMAH:BANK_FILE:'||lower(trim(p_sha256))),1,8)||'-'||
    substr(md5('CHAMAH:BANK_FILE:'||lower(trim(p_sha256))),9,4)||'-5'||
    substr(md5('CHAMAH:BANK_FILE:'||lower(trim(p_sha256))),14,3)||'-a'||
    substr(md5('CHAMAH:BANK_FILE:'||lower(trim(p_sha256))),18,3)||'-'||
    substr(md5('CHAMAH:BANK_FILE:'||lower(trim(p_sha256))),21,12)
  )::uuid
$$;

create or replace function private.portal_bank_source_row_id(
  p_sha256 text,p_sheet text,p_original_row integer,p_row_fingerprint text
) returns uuid
language sql immutable
set search_path=public,private,pg_temp
as $$
  select (
    substr(md5(lower(trim(p_sha256))||'|'||p_sheet||'|'||p_original_row::text||'|'||p_row_fingerprint),1,8)||'-'||
    substr(md5(lower(trim(p_sha256))||'|'||p_sheet||'|'||p_original_row::text||'|'||p_row_fingerprint),9,4)||'-5'||
    substr(md5(lower(trim(p_sha256))||'|'||p_sheet||'|'||p_original_row::text||'|'||p_row_fingerprint),14,3)||'-b'||
    substr(md5(lower(trim(p_sha256))||'|'||p_sheet||'|'||p_original_row::text||'|'||p_row_fingerprint),18,3)||'-'||
    substr(md5(lower(trim(p_sha256))||'|'||p_sheet||'|'||p_original_row::text||'|'||p_row_fingerprint),21,12)
  )::uuid
$$;

alter function private.portal_mcp_entity_meta(text)
  rename to portal_mcp_entity_meta_before_governed_bank_import_v1;

create function private.portal_mcp_entity_meta(p_entity text)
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

alter function private.portal_mcp_match_operational_row_v2(jsonb)
  rename to portal_mcp_match_operational_row_v2_before_governed_bank_import_v1;

create function private.portal_mcp_match_operational_row_v2(p_row jsonb)
returns jsonb language plpgsql stable security definer
set search_path=public,private,pg_temp
as $$
declare v jsonb:=p_row->'values'; found uuid; matches integer;
begin
  if p_row->>'entity'='bank_source_files' then return p_row; end if;
  if p_row->>'entity'='bank_allocations'
     and nullif(v->>'bank_transaction_id','') is null
     and nullif(v->>'bank_transaction_source_fingerprint','') is not null then
    select count(*),(array_agg(t.bank_transaction_id order by t.bank_transaction_id))[1] into matches,found
      from public.bank_transactions t
     where t.source_fingerprint=v->>'bank_transaction_source_fingerprint'
       and (nullif(v->>'bank_transaction_bank_account_id','') is null
            or t.bank_account_id=nullif(v->>'bank_transaction_bank_account_id','')::uuid);
    if matches=0 then return p_row||jsonb_build_object('_match_conflict','BANK_TRANSACTION_SOURCE_NOT_FOUND'); end if;
    if matches>1 then return p_row||jsonb_build_object('_match_conflict','AMBIGUOUS_BANK_TRANSACTION_SOURCE'); end if;
    v:=(v-'bank_transaction_source_fingerprint'-'bank_transaction_bank_account_id')
       ||jsonb_build_object('bank_transaction_id',found);
    p_row:=jsonb_set(p_row,'{values}',v,true);
  end if;
  return private.portal_mcp_match_operational_row_v2_before_governed_bank_import_v1(p_row);
end
$$;

create or replace function private.portal_mcp_apply_bank_source_file(p_row jsonb)
returns jsonb language plpgsql security definer
set search_path=public,private,extensions,pg_temp
as $$
declare
  v jsonb:=p_row->'values'; f jsonb; r jsonb; bid uuid; inserted public.import_batches;
  sha text:=lower(trim(v->>'source_file_sha256')); file_name text:=v->>'source_file_name';
  sheet_name text:=v->>'source_sheet_name'; reporting_month date:=nullif(v->>'reporting_month','')::date;
  file_fingerprint text:=v->>'source_fingerprint'; row_count integer;
begin
  if sha !~ '^[0-9a-f]{64}$' then raise exception 'source_file_sha256 must be lowercase SHA-256' using errcode='22023'; end if;
  if file_name is null or sheet_name is null or reporting_month is null
     or reporting_month<>date_trunc('month',reporting_month)::date
     or file_fingerprint is null or jsonb_typeof(v->'rows')<>'array' then
    raise exception 'Invalid bank source registration' using errcode='22023';
  end if;
  row_count:=jsonb_array_length(v->'rows');
  if row_count<1 then raise exception 'Bank source file must contain rows' using errcode='22023'; end if;
  if exists(select 1 from jsonb_array_elements(v->'rows') x
    where nullif(x->>'original_row','') is null or (x->>'original_row')::int<1
       or jsonb_typeof(x->'payload')<>'object'
       or nullif(x->>'source_fingerprint','') is null) then
    raise exception 'Every bank source row requires original_row, payload and source_fingerprint' using errcode='22023';
  end if;
  if exists(select 1 from jsonb_array_elements(v->'rows') x group by x->>'source_fingerprint' having count(*)>1) then
    raise exception 'Duplicate source fingerprint inside bank file' using errcode='23505';
  end if;
  bid:=private.portal_bank_source_import_batch_id(sha);
  insert into public.import_batches(
    import_batch_id,source_type,source_name,source_file_name,source_sheet_name,
    triggered_by_user_id,completed_at,status,total_rows,accepted_rows,warning_rows,rejected_rows,metadata
  ) values(
    bid,'BANK_FILE','MCP_GOVERNED_SOURCE_REGISTRATION',file_name,sheet_name,
    auth.uid(),now(),'COMPLETED',row_count,row_count,0,0,
    jsonb_build_object('full_file_sha256',sha,'reporting_month',reporting_month,
      'source_fingerprint',file_fingerprint,'registered_via','MCP_PREVIEW_APPROVAL_COMMIT',
      'mcp_batch_id',p_row->>'_batch_id','approval_id',p_row->>'_approval_id')
  ) on conflict(import_batch_id) do update set source_file_name=excluded.source_file_name
    where public.import_batches.metadata->>'full_file_sha256'=sha
  returning * into inserted;
  if inserted.import_batch_id is null then raise exception 'Deterministic source batch collision' using errcode='23505'; end if;
  insert into public.canonical_source_batches(
    source_batch_id,source_domain,source_file,source_file_fingerprint,status,row_count,metadata,created_by
  ) values(bid,'BANK_FILE',file_name,file_fingerprint,'COMMITTED',row_count,
    jsonb_build_object('full_file_sha256',sha,'source_sheet',sheet_name,'reporting_month',reporting_month,
      'import_batch_id',bid,'mcp_batch_id',p_row->>'_batch_id'),auth.uid())
  on conflict(source_batch_id) do update set source_file=excluded.source_file
    where public.canonical_source_batches.source_file_fingerprint=excluded.source_file_fingerprint;
  for r in select value from jsonb_array_elements(v->'rows') loop
    insert into public.canonical_source_rows(
      source_row_id,source_batch_id,source_sheet,source_row_number,source_record_id,
      original_payload,row_fingerprint,resolution_status,source_system,source_file,reporting_month
    ) values(
      private.portal_bank_source_row_id(sha,sheet_name,(r->>'original_row')::int,r->>'source_fingerprint'),
      bid,sheet_name,(r->>'original_row')::int,
      coalesce(nullif(r->>'source_record_id',''),file_name||':'||(r->>'original_row')),
      r->'payload',r->>'source_fingerprint','COMMITTED','BANK_FILE',file_name,reporting_month
    ) on conflict(source_batch_id,row_fingerprint) do update set source_row_number=excluded.source_row_number
      where public.canonical_source_rows.original_payload=excluded.original_payload;
  end loop;
  return to_jsonb(inserted)||jsonb_build_object('source_file_sha256',sha,'source_row_count',row_count,'reused',inserted.created_at<now()-interval '1 millisecond');
end
$$;

alter function private.portal_mcp_apply_operational_row_v2(jsonb)
  rename to portal_mcp_apply_operational_row_v2_before_governed_bank_import_v1;

create function private.portal_mcp_apply_operational_row_v2(p_row jsonb)
returns jsonb language plpgsql security definer
set search_path=public,private,extensions,pg_temp
as $$
begin
  if p_row->>'entity'='bank_source_files' then
    return private.portal_mcp_apply_bank_source_file(p_row);
  end if;
  return private.portal_mcp_apply_operational_row_v2_before_governed_bank_import_v1(p_row);
end
$$;

create or replace function private.portal_mcp_assert_exact_commit_constraints(p_rows jsonb)
returns void language plpgsql security definer
set search_path=public,private,extensions,pg_temp
as $$
declare r jsonb; idx integer:=0;
begin
  begin
    for r in select value from jsonb_array_elements(p_rows) loop
      idx:=idx+1;
      r:=jsonb_set(r,'{_commit_row_index}',to_jsonb(idx),true);
      r:=jsonb_set(r,'{_batch_id}',to_jsonb('00000000-0000-0000-0000-000000000000'::text),true);
      r:=jsonb_set(r,'{_approval_id}',to_jsonb('00000000-0000-0000-0000-000000000000'::text),true);
      perform private.portal_mcp_apply_operational_row_v2(r);
    end loop;
    raise exception using errcode='ZX001',message='COMMIT_CONSTRAINT_DRY_RUN_OK';
  exception when sqlstate 'ZX001' then null;
  end;
end
$$;

alter function public.portal_mcp_preview_operational_changes(jsonb,text,jsonb,text)
  rename to portal_mcp_preview_operational_changes_before_governed_bank_import_v1;

create function public.portal_mcp_preview_operational_changes(
  p_rows jsonb,p_source_name text,p_source_provenance jsonb,p_idempotency_key text
) returns jsonb language plpgsql security definer
set search_path=public,private,extensions,pg_temp
as $$
declare result jsonb; staged jsonb;
begin
  result:=public.portal_mcp_preview_operational_changes_before_governed_bank_import_v1(
    p_rows,p_source_name,p_source_provenance,p_idempotency_key);
  if result->>'status'='READY' then
    select rows into staged from public.mcp_ingestion_batches where batch_id=(result->>'batch_id')::uuid;
    perform private.portal_mcp_assert_exact_commit_constraints(staged);
  end if;
  return result||jsonb_build_object('commit_constraints_validated',result->>'status'='READY');
end
$$;

alter function public.portal_mcp_operational_catalog()
  rename to portal_mcp_operational_catalog_before_governed_bank_import_v1;

create function public.portal_mcp_operational_catalog()
returns jsonb language plpgsql stable security definer
set search_path=public,private,pg_temp
as $$
declare c jsonb; entities jsonb; statuses jsonb; e jsonb;
begin
  c:=public.portal_mcp_operational_catalog_before_governed_bank_import_v1();
  select coalesce(jsonb_agg(to_jsonb(m[1])),'[]'::jsonb) into statuses
    from pg_constraint con
    cross join lateral regexp_matches(pg_get_constraintdef(con.oid,true),'''([^'']+)''::text','g') m
   where con.conrelid='public.operational_import_runs'::regclass
     and con.conname='operational_import_runs_status_check';
  entities:=coalesce(c->'entities','[]'::jsonb);
  select coalesce(jsonb_agg(case when value->>'entity'='operational_import_runs'
    then value||jsonb_build_object('allowed_values',jsonb_build_object('status',statuses)) else value end),'[]'::jsonb)
    into entities from jsonb_array_elements(entities);
  if not exists(select 1 from jsonb_array_elements(entities) x where x->>'entity'='operational_import_runs') then
    entities:=entities||jsonb_build_array(jsonb_build_object('entity','operational_import_runs','id','import_run_id',
      'stable_keys',jsonb_build_array('import_code'),'allowed_values',jsonb_build_object('status',statuses),
      'approval_required',true));
  end if;
  entities:=entities||jsonb_build_array(jsonb_build_object(
    'entity','bank_source_files','id','import_batch_id','stable_keys',jsonb_build_array('source_file_sha256'),
    'required_on_create',private.portal_mcp_entity_meta('bank_source_files')->'required',
    'writable',private.portal_mcp_entity_meta('bank_source_files')->'writable','supports_create',true,
    'idempotent',true,'returns',jsonb_build_array('import_batch_id','source_file_sha256','source_row_count'),
    'workflow',jsonb_build_array('Preview','Approval','Commit','Read-back')));
  return jsonb_set(c,'{entities}',entities,true)||jsonb_build_object(
    'bank_allocation_transaction_identity',jsonb_build_object(
      'accepted_input','bank_transaction_source_fingerprint',
      'optional_disambiguator','bank_transaction_bank_account_id',
      'resolved_to','bank_transaction_id',
      'required_allocation_dimensions',jsonb_build_array(
        'allocation_unit_id_or_daycare_id','budget_category_id','budget_month')));
end
$$;

revoke all on function private.portal_bank_source_import_batch_id(text),
  private.portal_bank_source_row_id(text,text,integer,text),
  private.portal_mcp_entity_meta(text),private.portal_mcp_match_operational_row_v2(jsonb),
  private.portal_mcp_apply_bank_source_file(jsonb),private.portal_mcp_apply_operational_row_v2(jsonb),
  private.portal_mcp_assert_exact_commit_constraints(jsonb) from public,anon,authenticated;
revoke all on function public.portal_mcp_preview_operational_changes(jsonb,text,jsonb,text),
  public.portal_mcp_operational_catalog() from public,anon;
grant execute on function public.portal_mcp_preview_operational_changes(jsonb,text,jsonb,text),
  public.portal_mcp_operational_catalog() to authenticated;

comment on function private.portal_mcp_assert_exact_commit_constraints(jsonb) is
  'Transactional dry-run through the exact Commit apply path; all mutations are rolled back by the ZX001 sentinel.';
