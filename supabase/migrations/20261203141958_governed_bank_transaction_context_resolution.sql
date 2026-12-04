-- Govern bank transaction context resolution through the canonical
-- Preview -> Director Approval -> Commit workflow. Context writes are
-- update-only and never create bank_allocations.

alter table public.bank_transaction_contexts
  add column if not exists daycare_id uuid references public.daycares(daycare_id),
  add column if not exists affects_budget boolean not null default true;

comment on column public.bank_transaction_contexts.affects_budget is
  'False for information-only resolutions. Such context rows must not have canonical bank_allocations.';

alter function private.portal_mcp_entity_meta(text)
  rename to portal_mcp_entity_meta_before_bank_context_resolution_v1;

create function private.portal_mcp_entity_meta(p_entity text)
returns jsonb
language sql
stable
set search_path=public,private,pg_temp
as $function$
  select case when p_entity='bank_transaction_contexts' then jsonb_build_object(
    'table','bank_transaction_contexts',
    'id','bank_transaction_context_id',
    'stable',jsonb_build_array('source_record_id'),
    'generic',true,
    'required','[]'::jsonb,
    'writable',jsonb_build_array(
      'classification_status','allocation_unit_id','daycare_id',
      'budget_category_id','budget_month','movement_type',
      'allocation_amount','source_classification','affects_budget'
    )
  ) else private.portal_mcp_entity_meta_before_bank_context_resolution_v1(p_entity) end
$function$;

revoke all on function private.portal_mcp_entity_meta(text) from public,anon,authenticated;

alter function private.portal_mcp_apply_generic_row(jsonb)
  rename to portal_mcp_apply_generic_before_bank_context_resolution_v1;

create function private.portal_mcp_apply_generic_row(p_row jsonb)
returns jsonb
language plpgsql
security definer
set search_path=public,private,pg_temp
as $function$
declare
  v jsonb:=p_row->'values';
  rid uuid:=nullif(p_row->>'record_id','')::uuid;
  expected integer:=nullif(p_row->>'expected_row_version','')::integer;
  result jsonb;
begin
  if p_row->>'entity'<>'bank_transaction_contexts' then
    return private.portal_mcp_apply_generic_before_bank_context_resolution_v1(p_row);
  end if;

  if rid is null or expected is null then
    raise exception 'bank_transaction_contexts is update-only and requires record_id and expected_row_version'
      using errcode='22023';
  end if;
  if jsonb_typeof(v)<>'object' or v='{}'::jsonb or exists(
    select 1 from jsonb_object_keys(v) key
    where key not in (
      'classification_status','allocation_unit_id','daycare_id',
      'budget_category_id','budget_month','movement_type',
      'allocation_amount','source_classification','affects_budget'
    )
  ) then
    raise exception 'Unsupported or empty field set' using errcode='22023';
  end if;
  if v ? 'source_classification' and jsonb_typeof(v->'source_classification')<>'object' then
    raise exception 'source_classification must be a JSON object' using errcode='22023';
  end if;

  update public.bank_transaction_contexts c
     set classification_status=case when v ? 'classification_status' then v->>'classification_status' else c.classification_status end,
         allocation_unit_id=case when v ? 'allocation_unit_id' then nullif(v->>'allocation_unit_id','')::uuid else c.allocation_unit_id end,
         daycare_id=case when v ? 'daycare_id' then nullif(v->>'daycare_id','')::uuid else c.daycare_id end,
         budget_category_id=case when v ? 'budget_category_id' then nullif(v->>'budget_category_id','')::uuid else c.budget_category_id end,
         budget_month=case when v ? 'budget_month' then nullif(v->>'budget_month','')::date else c.budget_month end,
         movement_type=case when v ? 'movement_type' then nullif(v->>'movement_type','') else c.movement_type end,
         allocation_amount=case when v ? 'allocation_amount' then (v->>'allocation_amount')::numeric else c.allocation_amount end,
         affects_budget=case when v ? 'affects_budget' then (v->>'affects_budget')::boolean else c.affects_budget end,
         source_classification=c.source_classification
           || case when v ? 'source_classification' then v->'source_classification' else '{}'::jsonb end
           || case when v ? 'affects_budget' then jsonb_build_object('affects_budget',(v->>'affects_budget')::boolean) else '{}'::jsonb end,
         updated_at=now(),
         updated_by_user_id=auth.uid(),
         row_version=c.row_version+1
   where c.bank_transaction_context_id=rid
     and c.row_version=expected
  returning to_jsonb(c.*) into result;

  if result is null then
    raise exception 'Concurrent update or missing record' using errcode='P0001';
  end if;

  if (result->>'classification_status')='RESOLVED'
     and not (result->>'affects_budget')::boolean then
    if nullif(result->>'allocation_unit_id','') is not null
       or nullif(result->>'daycare_id','') is not null
       or nullif(result->>'budget_category_id','') is not null then
      raise exception 'Information-only resolutions cannot retain budget allocation dimensions'
        using errcode='22023';
    end if;
    if exists(
      select 1 from public.bank_allocations a
      where a.bank_transaction_id=(result->>'bank_transaction_id')::uuid
    ) then
      raise exception 'Information-only resolution conflicts with an existing bank allocation'
        using errcode='22023';
    end if;
  elsif (result->>'classification_status')='RESOLVED'
        and (result->>'affects_budget')::boolean then
    if (nullif(result->>'allocation_unit_id','') is null and nullif(result->>'daycare_id','') is null)
       or nullif(result->>'budget_category_id','') is null
       or nullif(result->>'budget_month','') is null
       or nullif(result->>'movement_type','') is null then
      raise exception 'Budget-impacting resolutions require unit/daycare, category, month and movement type'
        using errcode='22023';
    end if;
  end if;

  if nullif(result->>'daycare_id','') is not null
     and nullif(result->>'allocation_unit_id','') is not null
     and not exists(
       select 1 from public.daycares d
       where d.daycare_id=(result->>'daycare_id')::uuid
         and d.allocation_unit_id=(result->>'allocation_unit_id')::uuid
     ) then
    raise exception 'daycare_id does not belong to allocation_unit_id' using errcode='22023';
  end if;

  return result;
end
$function$;

revoke all on function private.portal_mcp_apply_generic_row(jsonb) from public,anon,authenticated;

alter function public.portal_mcp_operational_catalog()
  rename to portal_mcp_operational_catalog_before_bank_context_resolution_v1;

create function public.portal_mcp_operational_catalog()
returns jsonb
language plpgsql
stable
security definer
set search_path=public,private,pg_temp
as $function$
declare
  c jsonb:=public.portal_mcp_operational_catalog_before_bank_context_resolution_v1();
  entities jsonb;
begin
  entities:=coalesce(c->'entities','[]'::jsonb)||jsonb_build_array(jsonb_build_object(
    'entity','bank_transaction_contexts',
    'id','bank_transaction_context_id',
    'stable_keys',jsonb_build_array('source_record_id'),
    'required_on_create','[]'::jsonb,
    'writable',private.portal_mcp_entity_meta('bank_transaction_contexts')->'writable',
    'supports_create',false,
    'supports_update',true,
    'approval_required',true,
    'workflow',jsonb_build_array('Preview','Director Approval','Commit','Read-back'),
    'information_only_contract',jsonb_build_object(
      'affects_budget',false,
      'creates_bank_allocations',false
    )
  ));
  return jsonb_set(c,'{entities}',entities,true);
end
$function$;

revoke all on function public.portal_mcp_operational_catalog() from public,anon;
grant execute on function public.portal_mcp_operational_catalog() to authenticated;

comment on function private.portal_mcp_apply_generic_row(jsonb) is
  'Governed update-only bank_transaction_context resolution with optimistic concurrency; all other generic entities delegate to the prior canonical implementation.';

