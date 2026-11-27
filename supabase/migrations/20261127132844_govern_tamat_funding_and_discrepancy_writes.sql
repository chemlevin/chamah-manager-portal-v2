-- Governed operational writes for TAMAT child funding facts and discrepancies.
-- Infrastructure only: this migration does not mutate existing business rows.

alter table public.child_discrepancies
  add column if not exists row_version integer not null default 1
  check (row_version > 0);

create index if not exists government_funding_records_report_id_idx
  on public.government_funding_records(government_funding_report_id);
create index if not exists government_funding_records_daycare_id_idx
  on public.government_funding_records(daycare_id);
create index if not exists government_funding_records_child_id_idx
  on public.government_funding_records(child_id);
create index if not exists child_discrepancies_child_id_idx
  on public.child_discrepancies(child_id);
create index if not exists child_discrepancies_daycare_id_idx
  on public.child_discrepancies(daycare_id);
create index if not exists child_discrepancies_row_version_idx
  on public.child_discrepancies(child_discrepancy_id,row_version);

drop trigger if exists track120_bump_row_version on public.government_funding_records;
create trigger track120_bump_row_version
before update on public.government_funding_records
for each row execute function private.portal_bump_row_version();

drop trigger if exists track120_bump_row_version on public.child_discrepancies;
create trigger track120_bump_row_version
before update on public.child_discrepancies
for each row execute function private.portal_bump_row_version();

alter table public.government_funding_records enable row level security;
alter table public.child_discrepancies enable row level security;
revoke all on public.government_funding_records, public.child_discrepancies
  from public, anon, authenticated;

alter function private.portal_mcp_entity_meta(text)
  rename to portal_mcp_entity_meta_before_tamat_governance_v1;

create or replace function private.portal_mcp_entity_meta(p_entity text)
returns jsonb
language sql
immutable
set search_path=public,private,pg_temp
as $$
 select case p_entity
 when 'government_funding_records' then jsonb_build_object(
   'table','government_funding_records',
   'id','government_funding_record_id',
   'stable',jsonb_build_array('source_system','source_record_id'),
   'generic',true,
   'required',jsonb_build_array(
     'government_funding_report_id','funding_month','source_payload',
     'source_system','source_record_id'),
   'writable',jsonb_build_array(
     'government_funding_report_id','daycare_id','funding_month','child_id',
     'amount','child_count','source_payload','source_system','source_record_id',
     'source_version','source_mapping_version'),
   'stable_mode','ALL')
 when 'child_discrepancies' then jsonb_build_object(
   'table','child_discrepancies',
   'id','child_discrepancy_id',
   'stable',jsonb_build_array(
     'discrepancy_type','child_id','daycare_id','discrepancy_month','source_record_id'),
   'generic',true,
   'required',jsonb_build_array(
     'discrepancy_type','severity','status','evidence','source_payload','source_record_id'),
   'writable',jsonb_build_array(
     'child_id','daycare_id','discrepancy_month','source_record_id',
     'discrepancy_type','severity','status','evidence','resolution','source_payload'))
 else private.portal_mcp_entity_meta_before_tamat_governance_v1(p_entity)
 end
$$;
revoke all on function private.portal_mcp_entity_meta(text)
  from public,anon,authenticated;

alter function private.portal_mcp_match_operational_row_v2(jsonb)
  rename to portal_mcp_match_row_before_tamat_governance_v1;

create or replace function private.portal_mcp_match_operational_row_v2(p_row jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path=public,private,pg_temp
as $$
declare
 e text:=p_row->>'entity';
 v jsonb:=p_row->'values';
 found jsonb;
 matches integer:=0;
 rid uuid:=nullif(p_row->>'record_id','')::uuid;
begin
 if e not in ('government_funding_records','child_discrepancies') then
   return private.portal_mcp_match_row_before_tamat_governance_v1(p_row);
 end if;

 if rid is not null then
   found:=private.portal_mcp_get_record_json(e,rid);
   return case when found is null then p_row
     else p_row||jsonb_build_object('_matched_record',found) end;
 end if;

 if e='government_funding_records' then
   if nullif(v->>'source_system','') is not null
      and nullif(v->>'source_record_id','') is not null then
     select count(*),(jsonb_agg(to_jsonb(t))->0)
       into matches,found
       from public.government_funding_records t
      where t.source_system=v->>'source_system'
        and t.source_record_id=v->>'source_record_id';
   elsif nullif(v->>'government_funding_report_id','') is not null
      and nullif(v->>'child_id','') is not null
      and nullif(v->>'funding_month','') is not null then
     select count(*),(jsonb_agg(to_jsonb(t))->0)
       into matches,found
       from public.government_funding_records t
      where t.government_funding_report_id=(v->>'government_funding_report_id')::uuid
        and t.child_id=(v->>'child_id')::uuid
        and t.funding_month=(v->>'funding_month')::date;
   else
     return p_row;
   end if;
 else
   if nullif(v->>'discrepancy_type','') is null
      or nullif(v->>'source_record_id','') is null then
     return p_row;
   end if;
   select count(*),(jsonb_agg(to_jsonb(t))->0)
     into matches,found
     from public.child_discrepancies t
    where t.discrepancy_type=v->>'discrepancy_type'
      and t.child_id is not distinct from nullif(v->>'child_id','')::uuid
      and t.daycare_id is not distinct from nullif(v->>'daycare_id','')::uuid
      and t.discrepancy_month is not distinct from nullif(v->>'discrepancy_month','')::date
      and t.source_record_id=v->>'source_record_id';
 end if;

 if matches>1 then
   return p_row||jsonb_build_object('_match_conflict','AMBIGUOUS_STABLE_IDENTIFIERS');
 end if;
 if matches=1 then
   return p_row||jsonb_build_object(
     'record_id',found->>(private.portal_mcp_entity_meta(e)->>'id'),
     'expected_row_version',found->'row_version',
     '_matched_record',found);
 end if;
 return p_row;
end
$$;
revoke all on function private.portal_mcp_match_operational_row_v2(jsonb)
  from public,anon,authenticated;

alter function private.portal_mcp_apply_generic_row(jsonb)
  rename to portal_mcp_apply_generic_before_tamat_governance_v1;

create or replace function private.portal_mcp_apply_generic_row(p_row jsonb)
returns jsonb
language plpgsql
security definer
set search_path=public,private,pg_temp
as $$
declare
 e text:=p_row->>'entity';
 v jsonb:=p_row->'values';
 rid uuid:=nullif(p_row->>'record_id','')::uuid;
 payload jsonb;
 authoritative numeric;
 proposed numeric;
begin
 if e='government_funding_records' and v ? 'amount' then
   payload:=v->'source_payload';
   if payload is null and rid is not null then
     select source_payload into payload
       from public.government_funding_records
      where government_funding_record_id=rid;
   end if;
   authoritative:=nullif(
     payload#>>'{original_values,0,numeric_values,ministry_with_refund,value}','')::numeric;
   proposed:=nullif(v->>'amount','')::numeric;
   if proposed is distinct from authoritative then
     raise exception 'amount must equal source_payload original ministry_with_refund value'
       using errcode='22023';
   end if;
 end if;
 return private.portal_mcp_apply_generic_before_tamat_governance_v1(p_row);
end
$$;
revoke all on function private.portal_mcp_apply_generic_row(jsonb)
  from public,anon,authenticated;

alter function public.portal_mcp_operational_catalog()
  rename to portal_mcp_catalog_before_tamat_governance_v1;

create or replace function public.portal_mcp_operational_catalog()
returns jsonb
language sql
stable
security definer
set search_path=public,private,pg_temp
as $$
 with base as (select public.portal_mcp_catalog_before_tamat_governance_v1() value),
 additions as (
   select jsonb_agg(jsonb_build_object(
     'entity',e,
     'id',private.portal_mcp_entity_meta(e)->>'id',
     'stable_keys',private.portal_mcp_entity_meta(e)->'stable',
     'writable',private.portal_mcp_entity_meta(e)->'writable',
     'required_on_create',private.portal_mcp_entity_meta(e)->'required',
     'approval_required',true,
     'supports_create',true,
     'supports_update',true,
     'supports_daycare_reassignment',true,
     'supports_report_reassignment',e='government_funding_records',
     'duplicate_policy','FAIL_CLOSED_OR_EXPLICIT_RECORD_ID_WITH_ROW_VERSION',
     'lineage_preserved',true,
     'audit_required',true
   ) order by e) value
   from unnest(array['child_discrepancies','government_funding_records']) e
 )
 select jsonb_set(
   base.value,
   '{entities}',
   base.value->'entities'||additions.value
 )
 from base,additions
$$;
revoke all on function public.portal_mcp_operational_catalog() from public,anon;
grant execute on function public.portal_mcp_operational_catalog() to authenticated;

notify pgrst, 'reload schema';
