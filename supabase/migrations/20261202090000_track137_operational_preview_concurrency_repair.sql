-- TRACK137: restore optimistic-concurrency validation in operational Preview.
-- TRACK131/TRACK133 replaced the shared matcher while adding payroll handling
-- and accidentally bypassed explicit-record and child identity validation for
-- every non-payroll entity. Commit continued to reject stale rows, but only
-- after Director approval. Preview must reject them before approval.

create or replace function private.portal_mcp_match_operational_row_v2(p_row jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path=public,private,pg_temp
as $$
declare
  e text := p_row->>'entity';
  v jsonb := p_row->'values';
  m jsonb := private.portal_mcp_entity_meta(e);
  rid uuid := nullif(p_row->>'record_id','')::uuid;
  found jsonb;
  matches integer;
  employee jsonb;
  code text;
  employee_id uuid;
  v_source_system text := nullif(v->>'source_system','');
  v_source_record_id text := nullif(v->>'source_record_id','');
  v_national_id text := public.portal_normalize_national_id(v->>'national_id');
begin
  if m is null then
    return p_row || jsonb_build_object('_match_conflict','UNSUPPORTED_ENTITY');
  end if;

  -- One concurrency gate for every explicit correction, regardless of entity.
  if rid is not null then
    found := private.portal_mcp_get_record_json(e,rid);
    if found is null then
      return p_row || jsonb_build_object('_match_conflict','RECORD_NOT_FOUND');
    end if;
    if nullif(p_row->>'expected_row_version','') is null then
      return p_row || jsonb_build_object(
        '_matched_record',found,
        '_match_conflict','EXPECTED_ROW_VERSION_REQUIRED');
    end if;
    if (p_row->>'expected_row_version')::integer
       <> coalesce((found->>'row_version')::integer,1) then
      return p_row || jsonb_build_object(
        '_matched_record',found,
        '_match_conflict','STALE_ROW_VERSION');
    end if;
    return p_row || jsonb_build_object('_matched_record',found);
  end if;

  -- Preserve national-ID-first child identity and source-row idempotency.
  if e = 'children' then
    if v_national_id is not null then
      select count(*),(jsonb_agg(to_jsonb(t))->0)
        into matches,found
        from public.children t
       where public.portal_normalize_national_id(t.national_id)=v_national_id;
      if matches > 1 then
        return p_row || jsonb_build_object('_match_conflict','AMBIGUOUS_NATIONAL_ID');
      end if;
      if matches = 1 then
        if v_source_system is not null and v_source_record_id is not null
           and ((found->>'source_system') is distinct from v_source_system
             or (found->>'source_record_id') is distinct from v_source_record_id) then
          return p_row || jsonb_build_object(
            '_matched_record',found,
            '_match_conflict','NATIONAL_ID_SOURCE_CONFLICT');
        end if;
        return p_row || jsonb_build_object(
          'record_id',found->>'child_id',
          'expected_row_version',coalesce(found->'row_version','1'::jsonb),
          '_matched_record',found);
      end if;
    end if;

    if v_source_system is not null and v_source_record_id is not null then
      select count(*),(jsonb_agg(to_jsonb(t))->0)
        into matches,found
        from public.children t
       where t.source_system=v_source_system
         and t.source_record_id=v_source_record_id;
      if matches > 1 then
        return p_row || jsonb_build_object('_match_conflict','AMBIGUOUS_SOURCE_ROW');
      end if;
      if matches = 1 then
        if v_national_id is not null
           and public.portal_normalize_national_id(found->>'national_id')
               is distinct from v_national_id then
          return p_row || jsonb_build_object(
            '_matched_record',found,
            '_match_conflict','SOURCE_ROW_NATIONAL_ID_CONFLICT');
        end if;
        return p_row || jsonb_build_object(
          'record_id',found->>'child_id',
          'expected_row_version',coalesce(found->'row_version','1'::jsonb),
          '_matched_record',found);
      end if;
    end if;
    return p_row;
  end if;

  -- Preserve TRACK133 payroll normalization without weakening the shared gate.
  if e = 'payroll_records' then
    code := nullif(v->>'employee_code','');
    employee_id := nullif(v->>'employee_id','')::uuid;
    if employee_id is null and code is not null then
      select to_jsonb(x) into employee
        from public.employees x
       where x.employee_code=code;
      if employee is null then
        return p_row || jsonb_build_object('_match_conflict','EMPLOYEE_CODE_NOT_FOUND');
      end if;
      employee_id := (employee->>'employee_id')::uuid;
    end if;
    if employee_id is null then
      return p_row || jsonb_build_object('_match_conflict','EMPLOYEE_ID_REQUIRED');
    end if;

    v := v
      || jsonb_build_object('employee_id',employee_id)
      || jsonb_build_object(
        'gross_pay',coalesce(v->'gross_pay',v->'gross'),
        'actual_net',coalesce(v->'actual_net',v->'net'),
        'employer_cost',coalesce(v->'employer_cost',v->'total_employer_cost'),
        'calculated_components',coalesce(v->'calculated_components','{}'::jsonb)
          || jsonb_build_object(
            'payroll_components',coalesce(v->'payroll_components','{}'::jsonb),
            'employer_contributions',coalesce(v->'employer_contributions','{}'::jsonb)),
        'monthly_inputs',coalesce(v->'monthly_inputs','{}'::jsonb)
          || jsonb_build_object(
            'deductions',coalesce(v->'deductions','{}'::jsonb),
            'previous_month_adjustments',coalesce(v->'previous_month_adjustments','{}'::jsonb)),
        'source_payload',coalesce(v->'source_payload','{}'::jsonb)
          || jsonb_build_object(
            'employee_id',employee_id,
            'employee_code',code,
            'employment_link_status','NOT_AVAILABLE'));
    return private.portal_mcp_match_operational_row(
      p_row || jsonb_build_object('values',v));
  end if;

  return private.portal_mcp_match_operational_row(p_row);
end;
$$;

revoke all on function private.portal_mcp_match_operational_row_v2(jsonb)
from public, anon, authenticated;

