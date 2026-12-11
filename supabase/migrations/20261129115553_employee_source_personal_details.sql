alter table public.employees
  add column if not exists address_full text,
  add column if not exists spouse_national_id varchar(20),
  add column if not exists spouse_first_name varchar(120),
  add column if not exists bank_code varchar(20),
  add column if not exists bank_account_number varchar(80),
  add column if not exists source_last_batch_id uuid references public.mcp_ingestion_batches(batch_id) on delete restrict,
  add column if not exists source_last_row integer;

create or replace function private.portal_mcp_apply_operational_row(p_row jsonb)
returns jsonb language plpgsql security definer set search_path=public,private,pg_temp as $$
declare e text:=p_row->>'entity'; rid uuid:=nullif(p_row->>'record_id','')::uuid; v jsonb:=p_row->'values'; expected integer:=nullif(p_row->>'expected_row_version','')::integer; result jsonb;
begin
 if e='employee_roles' then
  if rid is null then
   insert into public.employee_roles(employment_id,role_code,effective_from,effective_to,is_primary,source_batch_id,source_row,notes,created_by_user_id,updated_by_user_id)
   values((v->>'employment_id')::uuid,v->>'role_code',(v->>'effective_from')::date,nullif(v->>'effective_to','')::date,coalesce((v->>'is_primary')::boolean,false),nullif(v->>'source_batch_id','')::uuid,nullif(v->>'source_row','')::integer,nullif(v->>'notes',''),auth.uid(),auth.uid())
   returning to_jsonb(employee_roles.*) into result;
  else
   update public.employee_roles t set effective_to=case when v?'effective_to' then nullif(v->>'effective_to','')::date else t.effective_to end,is_primary=coalesce((v->>'is_primary')::boolean,t.is_primary),notes=case when v?'notes' then nullif(v->>'notes','') else t.notes end,updated_by_user_id=auth.uid()
   where employee_role_id=rid and row_version=expected returning to_jsonb(t.*) into result;
  end if;
 elsif e='employees' then
  result:=private.portal_mcp_apply_operational_row_before_independent_employee_roles_v1(p_row);
  update public.employees t set
    address_full=case when v?'address_full' then nullif(v->>'address_full','') else t.address_full end,
    spouse_national_id=case when v?'spouse_national_id' then nullif(v->>'spouse_national_id','') else t.spouse_national_id end,
    spouse_first_name=case when v?'spouse_first_name' then nullif(v->>'spouse_first_name','') else t.spouse_first_name end,
    bank_code=case when v?'bank_code' then nullif(v->>'bank_code','') else t.bank_code end,
    bank_account_number=case when v?'bank_account_number' then nullif(v->>'bank_account_number','') else t.bank_account_number end,
    source_last_batch_id=case when v?'source_last_batch_id' then nullif(v->>'source_last_batch_id','')::uuid else t.source_last_batch_id end,
    source_last_row=case when v?'source_last_row' then nullif(v->>'source_last_row','')::integer else t.source_last_row end,
    updated_by_user_id=auth.uid()
  where t.employee_id=(result->>'employee_id')::uuid
  returning to_jsonb(t.*) into result;
 else
  return private.portal_mcp_apply_operational_row_before_independent_employee_roles_v1(p_row);
 end if;
 if result is null then raise exception 'Record missing or changed concurrently' using errcode='P0001'; end if;
 return result;
end $$;

comment on column public.employees.address_full is 'Latest source-backed address; history remains in audit and ingestion lineage.';
comment on column public.employees.source_last_batch_id is 'Latest governed ingestion batch that enriched source-backed personal details.';
