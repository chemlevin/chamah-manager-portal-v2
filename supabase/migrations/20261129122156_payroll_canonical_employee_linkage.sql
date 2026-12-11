-- Payroll facts belong directly to canonical employees and reporting months.
-- employment_id remains as a nullable legacy/historical relationship; it is
-- neither required nor consulted when establishing the canonical employee link.
alter table public.payroll_records
  add column if not exists employee_id uuid references public.employees(employee_id) on delete restrict;

create index if not exists payroll_records_employee_month_idx
  on public.payroll_records(employee_id,payroll_month,payroll_record_id);

comment on column public.payroll_records.employee_id is
  'Canonical employee identity for this payroll fact, independent of employment dates, roles, and assignments. Multiple records per employee/month are permitted.';

-- Preserve compatibility while governed batches populate employee_id. LINKED
-- means a canonical employee is known directly, or through the legacy
-- employment relationship during the transition. UNRESOLVED remains linkless.
alter table public.payroll_records drop constraint if exists payroll_records_match_consistency_chk;
alter table public.payroll_records add constraint payroll_records_match_consistency_chk check (
  (employee_match_status='LINKED' and (employee_id is not null or employment_id is not null)
    and temporary_approved_by_user_id is null and temporary_approved_at is null)
  or (employee_match_status='APPROVED_TEMPORARY' and employee_id is null and employment_id is null
    and temporary_approved_by_user_id is not null and temporary_approved_at is not null)
  or (employee_match_status in ('MISSING','UNRESOLVED') and employee_id is null and employment_id is null
    and temporary_approved_by_user_id is null and temporary_approved_at is null)
);

-- New payroll writes that still use the legacy employment_id receive a stored
-- direct employee link. Explicit employee_id always wins, and no dates are used.
create or replace function private.payroll_set_canonical_employee_id()
returns trigger language plpgsql security invoker set search_path=public,pg_temp as $$
begin
  if new.employee_id is null and new.employment_id is not null then
    select e.employee_id into new.employee_id
    from public.employments e where e.employment_id=new.employment_id;
  end if;
  return new;
end $$;

drop trigger if exists payroll_records_set_canonical_employee_id on public.payroll_records;
create trigger payroll_records_set_canonical_employee_id
before insert or update of employment_id,employee_id on public.payroll_records
for each row execute function private.payroll_set_canonical_employee_id();

-- Extend the governed Preview/Reconciliation/Approval/Commit path with one
-- narrowly writable payroll relationship field. Corrections require an exact
-- record UUID and row version; CREATE remains delegated to the prior contract.
alter function private.portal_mcp_entity_meta(text)
  rename to portal_mcp_entity_meta_before_payroll_employee_link_v1;
create or replace function private.portal_mcp_entity_meta(p_entity text)
returns jsonb language sql stable security definer set search_path=public,private,pg_temp as $$
  select case when p_entity='payroll_records' then jsonb_build_object(
    'table','payroll_records','id','payroll_record_id',
    'stable',jsonb_build_array('source_record_identifier','sheet_payroll_row_id'),
    'required',jsonb_build_array(),
    'writable',jsonb_build_array('employee_id','employee_match_status')
  ) else private.portal_mcp_entity_meta_before_payroll_employee_link_v1(p_entity) end
$$;

alter function private.portal_mcp_apply_operational_row(jsonb)
  rename to portal_mcp_apply_operational_row_before_payroll_employee_link_v1;
create or replace function private.portal_mcp_apply_operational_row(p_row jsonb)
returns jsonb language plpgsql security definer set search_path=public,private,pg_temp as $$
declare e text:=p_row->>'entity'; rid uuid:=nullif(p_row->>'record_id','')::uuid;
  v jsonb:=p_row->'values'; expected integer:=nullif(p_row->>'expected_row_version','')::integer; result jsonb;
begin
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
end $$;

-- Preserve every prior profile field and add complete payroll history grouped
-- by month. The legacy fallback keeps profiles complete until approved direct
-- links are committed; once employee_id exists it is authoritative.
alter function public.portal_mcp_employee_profile(uuid)
  rename to portal_mcp_employee_profile_before_payroll_employee_link_v1;
create or replace function public.portal_mcp_employee_profile(p_employee_id uuid)
returns jsonb language sql stable security definer set search_path=public,private,pg_temp as $$
  select coalesce(public.portal_mcp_employee_profile_before_payroll_employee_link_v1(p_employee_id),'{}'::jsonb)
    || jsonb_build_object(
      'payroll_records_by_month',coalesce((
        select jsonb_agg(jsonb_build_object(
          'payroll_month',g.payroll_month,
          'records',g.records,
          'record_count',jsonb_array_length(g.records)
        ) order by g.payroll_month)
        from (
          select p.payroll_month,
            jsonb_agg(to_jsonb(p) order by p.payroll_record_id) records
          from public.payroll_records p
          left join public.employments x on x.employment_id=p.employment_id
          where private.portal_is_authorized(auth.uid(),'OPERATIONS.READ')
            and coalesce(p.employee_id,x.employee_id)=p_employee_id
          group by p.payroll_month
        ) g
      ),'[]'::jsonb),
      'payroll_link_contract',jsonb_build_object(
        'canonical_key','employee_id + payroll_month',
        'employment_independent',true,
        'multiple_records_per_employee_month',true,
        'missing_payroll_implies_termination',false
      )
    )
$$;

revoke all on function public.portal_mcp_employee_profile(uuid) from public,anon;
grant execute on function public.portal_mcp_employee_profile(uuid) to authenticated;

comment on function public.portal_mcp_employee_profile(uuid) is
  'Canonical employee profile including all payroll facts grouped by payroll month. Direct employee linkage is independent of employment, roles, and assignments.';
