-- Persist every writable bank-allocation dimension through the governed
-- optimistic-concurrency update path. The previous implementation accepted
-- movement_type and document_url in Preview but silently omitted both from
-- UPDATE, allowing Commit to report success without applying those values.

create or replace function private.portal_mcp_apply_operational_row(p_row jsonb)
returns jsonb
language plpgsql
security definer
set search_path=public,private,pg_temp
as $$
declare
  e text:=p_row->>'entity';
  rid uuid:=nullif(p_row->>'record_id','')::uuid;
  v jsonb:=p_row->'values';
  expected integer:=nullif(p_row->>'expected_row_version','')::integer;
  result jsonb;
begin
  if e='bank_allocations' then
    if rid is null then
      return private.portal_mcp_apply_operational_row_before_payroll_employee_link_v1(p_row);
    end if;
    if expected is null then
      raise exception 'Bank allocation correction requires expected_row_version' using errcode='22023';
    end if;

    update public.bank_allocations t set
      allocation_unit_id=coalesce((v->>'allocation_unit_id')::uuid,t.allocation_unit_id),
      daycare_id=case when v?'daycare_id' then nullif(v->>'daycare_id','')::uuid else t.daycare_id end,
      budget_category_id=case when v?'budget_category_id' then nullif(v->>'budget_category_id','')::uuid else t.budget_category_id end,
      budget_month=coalesce((v->>'budget_month')::date,t.budget_month),
      allocation_amount=coalesce((v->>'allocation_amount')::numeric,t.allocation_amount),
      accounting_status_id=case when v?'accounting_status_id' then nullif(v->>'accounting_status_id','')::uuid else t.accounting_status_id end,
      notes=case when v?'notes' then nullif(v->>'notes','') else t.notes end,
      document_url=case when v?'document_url' then nullif(v->>'document_url','') else t.document_url end,
      movement_type=case when v?'movement_type' then nullif(v->>'movement_type','') else t.movement_type end,
      updated_by_user_id=auth.uid()
    where t.bank_allocation_id=rid and t.row_version=expected
    returning to_jsonb(t.*) into result;

    if result is null then
      raise exception 'Record missing, immutable, or changed concurrently' using errcode='P0001';
    end if;
    if v?'movement_type' and result->>'movement_type' is distinct from nullif(v->>'movement_type','') then
      raise exception 'Bank allocation movement_type did not persist' using errcode='P0001';
    end if;
    if v?'document_url' and result->>'document_url' is distinct from nullif(v->>'document_url','') then
      raise exception 'Bank allocation document_url did not persist' using errcode='P0001';
    end if;
    return result;
  end if;

  if e<>'payroll_records' then
    return private.portal_mcp_apply_operational_row_before_payroll_employee_link_v1(p_row);
  end if;
  if rid is null or expected is null then
    raise exception 'Payroll employee-link correction requires record_id and expected_row_version' using errcode='22023';
  end if;
  if v is null or not (v ? 'employee_id')
     or exists(select 1 from jsonb_object_keys(v) k where k not in ('employee_id','employee_match_status')) then
    raise exception 'Only payroll employee linkage fields are writable' using errcode='22023';
  end if;
  if nullif(v->>'employee_id','') is null then
    raise exception 'Canonical employee_id is required' using errcode='23502';
  end if;
  update public.payroll_records p set
    employee_id=(v->>'employee_id')::uuid,
    employee_match_status=coalesce(nullif(v->>'employee_match_status',''),'LINKED'),
    updated_by_user_id=auth.uid()
  where p.payroll_record_id=rid and p.row_version=expected
  returning to_jsonb(p.*) into result;
  if result is null then raise exception 'Concurrent update or missing payroll record' using errcode='P0001'; end if;
  return result;
end
$$;

revoke all on function private.portal_mcp_apply_operational_row(jsonb) from public,anon,authenticated;

comment on function private.portal_mcp_apply_operational_row(jsonb) is
  'Governed operational apply path with optimistic concurrency and persisted read-back validation for bank allocation movement_type and document_url.';
