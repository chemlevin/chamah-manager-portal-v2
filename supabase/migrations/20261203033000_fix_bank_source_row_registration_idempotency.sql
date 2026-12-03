-- Re-registering an immutable bank file must be idempotent on its source-row
-- coordinate. The source batch is deterministically derived from the full-file
-- SHA-256, so that coordinate can only recur when the same immutable file is
-- replayed.

create or replace function private.portal_mcp_apply_bank_source_file(p_row jsonb)
returns jsonb language plpgsql security definer
set search_path=public,private,extensions,pg_temp
as $$
declare
  v jsonb:=p_row->'values'; r jsonb; bid uuid; inserted public.import_batches;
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
    ) on conflict(source_batch_id,source_row_number) do nothing;
  end loop;
  return to_jsonb(inserted)||jsonb_build_object('source_file_sha256',sha,'source_row_count',row_count,'reused',inserted.created_at<now()-interval '1 millisecond');
end
$$;

revoke all on function private.portal_mcp_apply_bank_source_file(jsonb) from public,anon,authenticated;
