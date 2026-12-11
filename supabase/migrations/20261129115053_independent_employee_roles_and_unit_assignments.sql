-- Roles are employee/employment history, not a daycare-assignment attribute.
-- Existing employee_assignments remain intact; role_id becomes optional so an
-- allocation-unit assignment (including UNIT-OFFICE) can exist independently.
alter table public.employee_assignments alter column role_id drop not null;

create table if not exists public.employee_roles (
  employee_role_id uuid primary key default gen_random_uuid(),
  employment_id uuid not null references public.employments(employment_id) on delete restrict,
  role_code varchar(80) not null references public.roles(role_code) on delete restrict,
  effective_from date not null,
  effective_to date,
  is_primary boolean not null default false,
  source_batch_id uuid references public.mcp_ingestion_batches(batch_id) on delete restrict,
  source_row integer,
  notes text,
  created_at timestamptz not null default timezone('utc',now()),
  created_by_user_id uuid references auth.users(id),
  updated_at timestamptz not null default timezone('utc',now()),
  updated_by_user_id uuid references auth.users(id),
  row_version integer not null default 1 check(row_version>0),
  check(effective_to is null or effective_to>=effective_from),
  unique(employment_id,role_code,effective_from)
);
create index if not exists employee_roles_employment_period_idx on public.employee_roles(employment_id,effective_from,effective_to);
create index if not exists employee_roles_role_period_idx on public.employee_roles(role_code,effective_from,effective_to);
alter table public.employee_roles enable row level security;
revoke all on table public.employee_roles from public,anon,authenticated;
drop trigger if exists employee_roles_set_updated_at_and_version on public.employee_roles;
create trigger employee_roles_set_updated_at_and_version before update on public.employee_roles
for each row execute function public.set_updated_at_and_version();

create or replace function private.portal_role_marker_defaults()
returns trigger language plpgsql set search_path=public,private,pg_temp as $$
begin
  if new.role_group in ('ADMINISTRATION','MAINTENANCE') then new.daycare_relevant:=false; end if;
  return new;
end $$;
drop trigger if exists roles_marker_defaults on public.roles;
create trigger roles_marker_defaults before insert or update of role_group on public.roles
for each row execute function private.portal_role_marker_defaults();

alter function private.portal_mcp_entity_meta(text) rename to portal_mcp_entity_meta_before_independent_employee_roles_v1;
create function private.portal_mcp_entity_meta(p_entity text)
returns jsonb language sql immutable set search_path=public,private,pg_temp as $$
 select case
  when p_entity='employee_roles' then jsonb_build_object(
    'table','employee_roles','id','employee_role_id','stable',jsonb_build_array('employment_id','role_code','effective_from'),
    'generic',true,'required',jsonb_build_array('employment_id','role_code','effective_from'),
    'writable',jsonb_build_array('employment_id','role_code','effective_from','effective_to','is_primary','source_batch_id','source_row','notes'))
  when p_entity='employee_assignments' then jsonb_build_object(
    'table','employee_assignments','id','assignment_id','stable',jsonb_build_array('employment_id','allocation_unit_id','effective_from','daycare_id','classroom_id'),
    'required',jsonb_build_array('employment_id','allocation_unit_id','effective_from'),
    'writable',jsonb_build_array('employment_id','allocation_unit_id','daycare_id','classroom_id','role_id','effective_from','effective_to','is_primary','notes'))
  else private.portal_mcp_entity_meta_before_independent_employee_roles_v1(p_entity) end
$$;

alter function private.portal_mcp_match_operational_row(jsonb) rename to portal_mcp_match_operational_row_before_independent_employee_roles_v1;
create function private.portal_mcp_match_operational_row(p_row jsonb)
returns jsonb language plpgsql stable security definer set search_path=public,private,pg_temp as $$
declare e text:=p_row->>'entity'; v jsonb:=p_row->'values'; found jsonb; matches integer:=0;
begin
 if nullif(p_row->>'record_id','') is not null then return private.portal_mcp_match_operational_row_before_independent_employee_roles_v1(p_row); end if;
 if e='employee_roles' then
  select count(*),(jsonb_agg(to_jsonb(t))->0) into matches,found from public.employee_roles t
   where t.employment_id=(v->>'employment_id')::uuid and t.role_code=v->>'role_code' and t.effective_from=(v->>'effective_from')::date;
 elsif e='employee_assignments' and nullif(v->>'role_id','') is null then
  select count(*),(jsonb_agg(to_jsonb(t))->0) into matches,found from public.employee_assignments t
   where t.employment_id=(v->>'employment_id')::uuid and t.allocation_unit_id=(v->>'allocation_unit_id')::uuid
     and t.effective_from=(v->>'effective_from')::date and t.daycare_id is not distinct from nullif(v->>'daycare_id','')::uuid
     and t.classroom_id is not distinct from nullif(v->>'classroom_id','')::uuid;
 else return private.portal_mcp_match_operational_row_before_independent_employee_roles_v1(p_row); end if;
 if matches>1 then return p_row||jsonb_build_object('_match_conflict','AMBIGUOUS_STABLE_IDENTIFIERS'); end if;
 if matches=1 then return p_row||jsonb_build_object('record_id',found->>case when e='employee_roles' then 'employee_role_id' else 'assignment_id' end,'expected_row_version',found->'row_version','_matched_record',found); end if;
 return p_row;
end $$;

alter function private.portal_mcp_apply_operational_row(jsonb) rename to portal_mcp_apply_operational_row_before_independent_employee_roles_v1;
create function private.portal_mcp_apply_operational_row(p_row jsonb)
returns jsonb language plpgsql security definer set search_path=public,private,pg_temp as $$
declare e text:=p_row->>'entity'; rid uuid:=nullif(p_row->>'record_id','')::uuid; v jsonb:=p_row->'values'; expected integer:=nullif(p_row->>'expected_row_version','')::integer; result jsonb;
begin
 if e<>'employee_roles' then return private.portal_mcp_apply_operational_row_before_independent_employee_roles_v1(p_row); end if;
 if rid is null then
  insert into public.employee_roles(employment_id,role_code,effective_from,effective_to,is_primary,source_batch_id,source_row,notes,created_by_user_id,updated_by_user_id)
  values((v->>'employment_id')::uuid,v->>'role_code',(v->>'effective_from')::date,nullif(v->>'effective_to','')::date,coalesce((v->>'is_primary')::boolean,false),nullif(v->>'source_batch_id','')::uuid,nullif(v->>'source_row','')::integer,nullif(v->>'notes',''),auth.uid(),auth.uid())
  returning to_jsonb(employee_roles.*) into result;
 else
  update public.employee_roles t set effective_to=case when v?'effective_to' then nullif(v->>'effective_to','')::date else t.effective_to end,is_primary=coalesce((v->>'is_primary')::boolean,t.is_primary),notes=case when v?'notes' then nullif(v->>'notes','') else t.notes end,updated_by_user_id=auth.uid()
  where employee_role_id=rid and row_version=expected returning to_jsonb(t.*) into result;
 end if;
 if result is null then raise exception 'Record missing or changed concurrently' using errcode='P0001'; end if;
 return result;
end $$;

alter function public.portal_mcp_employee_profile(uuid) rename to portal_mcp_employee_profile_before_independent_roles_v1;
create function public.portal_mcp_employee_profile(p_employee_id uuid)
returns jsonb language sql stable security definer set search_path=public,private,pg_temp as $$
 select coalesce(public.portal_mcp_employee_profile_before_independent_roles_v1(p_employee_id),'{}'::jsonb)
   || jsonb_build_object('employee_roles',coalesce((
     select jsonb_agg(to_jsonb(er)||jsonb_build_object('role',to_jsonb(r)) order by er.effective_from,er.employee_role_id)
     from public.employee_roles er join public.employments x using(employment_id) join public.roles r using(role_code)
     where x.employee_id=p_employee_id and private.portal_is_authorized(auth.uid(),'OPERATIONS.READ')
   ),'[]'::jsonb));
$$;
revoke all on function public.portal_mcp_employee_profile(uuid) from public,anon;
grant execute on function public.portal_mcp_employee_profile(uuid) to authenticated;

comment on table public.employee_roles is 'Historical employee roles independent of daycare or allocation-unit assignments; source provenance is retained.';
comment on column public.employee_assignments.role_id is 'Legacy optional role projection. Canonical role history is public.employee_roles.';
