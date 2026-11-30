-- Strict allowlisted projection for generic relationship-fact CREATE/UPDATE.
-- Staging metadata never enters the typed canonical row conversion.
create or replace function private.portal_mcp_apply_generic_row(p_row jsonb)
returns jsonb language plpgsql security definer set search_path=public,private,pg_temp as $$
declare
  m jsonb:=private.portal_mcp_entity_meta(p_row->>'entity');
  v jsonb:=p_row->'values';
  rid uuid:=nullif(p_row->>'record_id','')::uuid;
  expected int:=coalesce(nullif(p_row->>'expected_row_version','')::int,1);
  cols text[]; set_list text; result jsonb; has_updated boolean;
begin
  if m is null or not coalesce((m->>'generic')::boolean,false) then raise exception 'Unsupported generic entity'; end if;
  if p_row->>'entity'='operational_period_relationship_facts' and rid is null then
    insert into public.operational_period_relationship_facts
      (relationship_type,subject_id,reporting_month,business_context,daycare_id,classroom_id,role_id,relationship_status,source_batch_id,source_row_id,source_record_id,source_system,source_fingerprint,matching_key,original_payload,applied_rule_id,applied_rule_version,calculation_evidence,rule_key,rule_version,evidence_type,source_lineage,effective_from,effective_to)
    select x.relationship_type,x.subject_id,x.reporting_month,x.business_context,x.daycare_id,x.classroom_id,x.role_id,x.relationship_status,x.source_batch_id,x.source_row_id,x.source_record_id,x.source_system,x.source_fingerprint,x.matching_key,x.original_payload,x.applied_rule_id,x.applied_rule_version,x.calculation_evidence,x.rule_key,x.rule_version,x.evidence_type,x.source_lineage,x.effective_from,x.effective_to
    from jsonb_populate_record(null::public.operational_period_relationship_facts,jsonb_build_object(
      'relationship_type',v->'relationship_type','subject_id',v->'subject_id','reporting_month',v->'reporting_month',
      'business_context',case when jsonb_typeof(v->'business_context')='object' then v->'business_context' else '{}'::jsonb end,
      'daycare_id',v->'daycare_id','classroom_id',v->'classroom_id','role_id',v->'role_id','relationship_status',v->'relationship_status',
      'source_batch_id',v->'source_batch_id','source_row_id',v->'source_row_id','source_record_id',v->'source_record_id','source_system',v->'source_system','source_fingerprint',v->'source_fingerprint','matching_key',v->'matching_key',
      'original_payload',case when jsonb_typeof(v->'original_payload')='object' then v->'original_payload' else '{}'::jsonb end,
      'applied_rule_id',v->'applied_rule_id','applied_rule_version',v->'applied_rule_version',
      'calculation_evidence',case when jsonb_typeof(v->'calculation_evidence')='object' then v->'calculation_evidence' else '{}'::jsonb end,
      'rule_key',v->'rule_key','rule_version',v->'rule_version','evidence_type',v->'evidence_type',
      'source_lineage',case when jsonb_typeof(v->'source_lineage')='object' then v->'source_lineage' else '{}'::jsonb end,
      'effective_from',v->'effective_from','effective_to',v->'effective_to')) x
    returning to_jsonb(operational_period_relationship_facts.*) into result;
    if result is null then raise exception 'Relationship fact CREATE failed'; end if;
    return result;
  end if;
  if p_row->>'entity'='operational_period_relationship_facts' then v:=v-array['relationship_type','subject_id','reporting_month','business_context','daycare_id','classroom_id','role_id','relationship_status']; end if;
  select array_agg(key order by key) into cols from jsonb_object_keys(v) key where key in(select jsonb_array_elements_text(m->'writable'));
  if cols is null or exists(select 1 from jsonb_object_keys(v) key where key not in(select jsonb_array_elements_text(m->'writable'))) then raise exception 'Unsupported or empty field set' using errcode='22023'; end if;
  select exists(select 1 from information_schema.columns where table_schema='public' and table_name=m->>'table' and column_name='updated_by_user_id') into has_updated;
  select string_agg(format('%I=x.%I',c,c),',') into set_list from unnest(cols)c;
  if has_updated then set_list:=set_list||',updated_by_user_id=auth.uid()'; end if;
  execute format('update public.%I t set %s from jsonb_populate_record(null::public.%I,$1) x where t.%I=$2 and t.row_version=$3 returning to_jsonb(t.*)',m->>'table',set_list,m->>'table',m->>'id') into result using v,rid,expected;
  if result is null then raise exception 'Concurrent update or missing record' using errcode='40001'; end if;
  return result;
end $$;
