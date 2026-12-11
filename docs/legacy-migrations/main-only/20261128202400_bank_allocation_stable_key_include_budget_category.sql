-- Bank allocations may split one bank transaction into multiple budget categories
-- for the same allocation unit and budget month (for example source 104).
alter function private.portal_mcp_entity_meta(text)
  rename to portal_mcp_entity_meta_before_bank_allocation_category_v1;

create function private.portal_mcp_entity_meta(p_entity text)
returns jsonb
language sql
immutable
set search_path to 'public','private','pg_temp'
as $$
 select case when p_entity='bank_allocations' then jsonb_build_object(
   'table','bank_allocations',
   'id','bank_allocation_id',
   'stable',jsonb_build_array(
     'bank_transaction_id','allocation_unit_id','budget_month','budget_category_id'))
 else private.portal_mcp_entity_meta_before_bank_allocation_category_v1(p_entity)
 end
$$;

alter function private.portal_mcp_match_operational_row(jsonb)
  rename to portal_mcp_match_operational_row_before_bank_allocation_category_v1;

create function private.portal_mcp_match_operational_row(p_row jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public','private','pg_temp'
as $$
declare
  v jsonb:=p_row->'values';
  found jsonb;
  matches integer:=0;
begin
  if p_row->>'entity'<>'bank_allocations'
     or nullif(p_row->>'record_id','') is not null then
    return private.portal_mcp_match_operational_row_before_bank_allocation_category_v1(p_row);
  end if;

  select count(*),(jsonb_agg(to_jsonb(t))->0)
    into matches,found
  from public.bank_allocations t
  where t.bank_transaction_id=(v->>'bank_transaction_id')::uuid
    and t.allocation_unit_id=(v->>'allocation_unit_id')::uuid
    and t.budget_month=(v->>'budget_month')::date
    and t.budget_category_id is not distinct from nullif(v->>'budget_category_id','')::uuid;

  if matches>1 then
    return p_row||jsonb_build_object('_match_conflict','AMBIGUOUS_STABLE_IDENTIFIERS');
  end if;
  if matches=1 then
    return p_row||jsonb_build_object(
      'record_id',found->>'bank_allocation_id',
      'expected_row_version',found->'row_version',
      '_matched_record',found);
  end if;
  return p_row;
end
$$;
