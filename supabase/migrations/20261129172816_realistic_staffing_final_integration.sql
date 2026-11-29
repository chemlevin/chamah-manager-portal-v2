-- Separate Rule 73 monthly information from the persistent Rule 74 annual baseline.
alter table public.daycare_monthly_operating_results
  add column if not exists holiday_hours numeric(10,2) not null default 0
  constraint daycare_monthly_operating_results_holiday_hours_check check (holiday_hours >= 0);

create table if not exists public.daycare_monthly_staffing_information (
  monthly_staffing_information_id uuid primary key default gen_random_uuid(),
  daycare_id uuid not null references public.daycares(daycare_id),
  school_year_month_id uuid not null references public.school_year_months(school_year_month_id),
  required_staff numeric(10,2) not null check (required_staff >= 0),
  operating_hours numeric(10,2) not null check (operating_hours >= 0),
  holiday_hours numeric(10,2) not null check (holiday_hours >= 0),
  manager_positions numeric(10,2) not null check (manager_positions >= 0),
  cook_positions numeric(10,2) not null check (cook_positions >= 0),
  informational_staff_fte numeric(10,2) not null check (informational_staff_fte >= 0 and informational_staff_fte * 2 = trunc(informational_staff_fte * 2)),
  rule_73_key uuid not null,
  rule_73_version integer not null,
  source_lineage jsonb not null,
  lifecycle_status text not null default 'ACTIVE' check (lifecycle_status in ('ACTIVE','REPLACED','LOCKED')),
  approval_id uuid,
  payload_digest text not null,
  created_by_user_id uuid,
  created_at timestamptz not null default now(),
  row_version integer not null default 1,
  unique(daycare_id, school_year_month_id, rule_73_key, rule_73_version)
);

create table if not exists public.daycare_annual_staffing_baselines (
  annual_staffing_baseline_id uuid primary key default gen_random_uuid(),
  school_year_id uuid not null references public.school_years(school_year_id),
  daycare_id uuid not null references public.daycares(daycare_id),
  baseline_month date not null check (extract(month from baseline_month)=9),
  effective_from date not null,
  effective_to date,
  approved_staff_fte numeric(10,2) not null check (approved_staff_fte >= 0 and approved_staff_fte * 2 = trunc(approved_staff_fte * 2)),
  change_kind text not null check (change_kind in ('INITIAL_SEPTEMBER_BASELINE','PERMANENT_STRUCTURAL_CHANGE')),
  change_reason text not null check (length(btrim(change_reason)) >= 8),
  rule_74_key uuid not null,
  rule_74_version integer not null,
  source_rule_73_key uuid not null,
  source_rule_73_version integer not null,
  source_monthly_result_id uuid references public.daycare_monthly_staffing_information(monthly_staffing_information_id),
  source_lineage jsonb not null,
  lifecycle_status text not null default 'ACTIVE' check (lifecycle_status in ('ACTIVE','REPLACED','LOCKED')),
  previous_baseline_id uuid references public.daycare_annual_staffing_baselines(annual_staffing_baseline_id),
  approval_id uuid not null,
  payload_digest text not null,
  created_by_user_id uuid,
  created_at timestamptz not null default now(),
  row_version integer not null default 1,
  unique(school_year_id, daycare_id, effective_from, rule_74_key, rule_74_version)
);

create unique index if not exists daycare_annual_staffing_baselines_one_active
  on public.daycare_annual_staffing_baselines(school_year_id,daycare_id)
  where lifecycle_status='ACTIVE';

create table if not exists public.staffing_baseline_budget_consumption (
  staffing_baseline_budget_consumption_id uuid primary key default gen_random_uuid(),
  annual_staffing_baseline_id uuid not null references public.daycare_annual_staffing_baselines(annual_staffing_baseline_id),
  daycare_id uuid not null references public.daycares(daycare_id),
  calculation_rule_id uuid not null references public.calculation_rules(calculation_rule_id),
  budget_rule_key uuid not null,
  budget_rule_version integer not null,
  baseline_rule_key uuid not null,
  annual_rate numeric(12,2) not null check (annual_rate >= 0),
  annual_amount numeric(14,2) not null check (annual_amount >= 0),
  monthly_amount numeric(14,2) not null check (monthly_amount >= 0),
  allocation_rule_key uuid not null,
  source_lineage jsonb not null,
  created_at timestamptz not null default now(),
  unique(annual_staffing_baseline_id, budget_rule_key, budget_rule_version)
);

alter table public.daycare_monthly_staffing_information enable row level security;
alter table public.daycare_annual_staffing_baselines enable row level security;
alter table public.staffing_baseline_budget_consumption enable row level security;
revoke all on public.daycare_monthly_staffing_information, public.daycare_annual_staffing_baselines, public.staffing_baseline_budget_consumption from public,anon,authenticated;
grant select on public.daycare_monthly_staffing_information, public.daycare_annual_staffing_baselines, public.staffing_baseline_budget_consumption to service_role;

create or replace function private.validate_realistic_staffing_record()
returns trigger language plpgsql security definer set search_path=public,private,pg_temp as $$
declare r73 public.calculation_rules; r74 public.calculation_rules; dcode text;
begin
 select * into r73 from public.calculation_rules where rule_key='b8a3d3cd-c8d9-4a56-8e15-4ed086843cef' and version=new.source_rule_73_version and lifecycle_status='APPROVED';
 select * into r74 from public.calculation_rules where rule_key='ffa80b01-9ea0-45d9-a5f0-43bb3bf58785' and version=new.rule_74_version and lifecycle_status='APPROVED';
 if r73.calculation_rule_id is null or r74.calculation_rule_id is null or new.source_rule_73_key<>r73.rule_key or new.rule_74_key<>r74.rule_key then raise exception 'Stable Rule 73/74 dependency mismatch' using errcode='23514'; end if;
 if not exists(select 1 from public.calculation_rule_applicability_sets a where a.calculation_rule_id=r73.calculation_rule_id and a.lifecycle_status='ACTIVE') or not exists(select 1 from public.calculation_rule_applicability_sets a where a.calculation_rule_id=r74.calculation_rule_id and a.lifecycle_status='ACTIVE') then raise exception 'Rules 73 and 74 must have active approved applicability' using errcode='23514'; end if;
 select daycare_code into dcode from public.daycares where daycare_id=new.daycare_id;
 if dcode='DC-GANON' and new.approved_staff_fte<>2.5 then raise exception 'Ganon baseline must be 2.5' using errcode='23514'; end if;
 if exists(select 1 from public.holiday_calendars where school_year_id=new.school_year_id and lifecycle_status<>'ACTIVE')
    or exists(select 1 from public.daycare_calendar_assignments where school_year_id=new.school_year_id and lifecycle_status<>'ACTIVE')
    or exists(select 1 from public.daycare_operating_hours where effective_from<=new.effective_from and coalesce(effective_to,new.effective_from)>=new.effective_from and lifecycle_status<>'ACTIVE')
 then raise exception 'Canonical calendar inputs are not fully approved' using errcode='23514'; end if;
 return new;
end $$;

drop trigger if exists trg_validate_realistic_staffing_baseline on public.daycare_annual_staffing_baselines;
create trigger trg_validate_realistic_staffing_baseline before insert on public.daycare_annual_staffing_baselines for each row execute function private.validate_realistic_staffing_record();

create or replace function private.materialize_staffing_baseline_budget_consumption()
returns trigger language plpgsql security definer set search_path=public,private,pg_temp as $$
declare r public.calculation_rules; rate numeric; dependency text;
begin
 for r in select * from public.calculation_rules where rule_number in (34,35,36,37) and lifecycle_status='APPROVED' order by rule_number loop
   dependency:=r.definition->>'staffing_baseline_rule_key';
   if dependency is distinct from new.rule_74_key::text then raise exception 'Rule % is not exclusively connected to Rule 74 stable key',r.rule_number using errcode='23514'; end if;
   rate:=coalesce((r.definition->>'annual_cost_per_budget_staff_fte')::numeric,(r.definition->>'annual_amount_per_budget_staff_fte')::numeric);
   if rate is null then raise exception 'Rule % annual rate missing',r.rule_number using errcode='23514'; end if;
   insert into public.staffing_baseline_budget_consumption(annual_staffing_baseline_id,daycare_id,calculation_rule_id,budget_rule_key,budget_rule_version,baseline_rule_key,annual_rate,annual_amount,monthly_amount,allocation_rule_key,source_lineage)
   values(new.annual_staffing_baseline_id,new.daycare_id,r.calculation_rule_id,r.rule_key,r.version,new.rule_74_key,rate,round(new.approved_staff_fte*rate,2),round(new.approved_staff_fte*rate/12,2),'03e02e17-fb66-40b0-9c15-79e15c330aad',jsonb_build_object('baseline_id',new.annual_staffing_baseline_id,'baseline_digest',new.payload_digest,'rule_42_mode','ANALYTICAL_ALLOCATION'));
 end loop;
 return new;
end $$;
drop trigger if exists trg_materialize_staffing_baseline_budget on public.daycare_annual_staffing_baselines;
create trigger trg_materialize_staffing_baseline_budget after insert on public.daycare_annual_staffing_baselines for each row execute function private.materialize_staffing_baseline_budget_consumption();

-- Extend the canonical governed Preview/Approval/Commit entity contract.
do $$ begin if to_regprocedure('private.portal_mcp_entity_meta_realistic_staffing_base(text)') is null then alter function private.portal_mcp_entity_meta(text) rename to portal_mcp_entity_meta_realistic_staffing_base; end if; end $$;
create or replace function private.portal_mcp_entity_meta(p_entity text)
returns jsonb language sql stable set search_path=public,private,pg_temp as $$
select case p_entity
 when 'daycare_monthly_staffing_information' then jsonb_build_object('table',p_entity,'id','monthly_staffing_information_id','stable',jsonb_build_array('daycare_id','school_year_month_id','rule_73_key','rule_73_version'),'required',jsonb_build_array('daycare_id','school_year_month_id','required_staff','operating_hours','holiday_hours','manager_positions','cook_positions','informational_staff_fte','rule_73_key','rule_73_version','source_lineage','payload_digest'),'writable',jsonb_build_array('daycare_id','school_year_month_id','required_staff','operating_hours','holiday_hours','manager_positions','cook_positions','informational_staff_fte','rule_73_key','rule_73_version','source_lineage','lifecycle_status','approval_id','payload_digest'),'generic',true)
 when 'daycare_annual_staffing_baselines' then jsonb_build_object('table',p_entity,'id','annual_staffing_baseline_id','stable',jsonb_build_array('school_year_id','daycare_id','effective_from','rule_74_key','rule_74_version'),'required',jsonb_build_array('school_year_id','daycare_id','baseline_month','effective_from','effective_to','approved_staff_fte','change_kind','change_reason','rule_74_key','rule_74_version','source_rule_73_key','source_rule_73_version','source_lineage','approval_id','payload_digest'),'writable',jsonb_build_array('school_year_id','daycare_id','baseline_month','effective_from','effective_to','approved_staff_fte','change_kind','change_reason','rule_74_key','rule_74_version','source_rule_73_key','source_rule_73_version','source_monthly_result_id','source_lineage','lifecycle_status','previous_baseline_id','approval_id','payload_digest'),'generic',true)
 else private.portal_mcp_entity_meta_realistic_staffing_base(p_entity) end $$;

do $$ begin if to_regprocedure('private.portal_mcp_match_operational_row_realistic_staffing_base(jsonb)') is null then alter function private.portal_mcp_match_operational_row_v2(jsonb) rename to portal_mcp_match_operational_row_realistic_staffing_base; end if; end $$;
create or replace function private.portal_mcp_match_operational_row_v2(p_row jsonb)
returns jsonb language plpgsql stable security definer set search_path=public,private,pg_temp as $$
declare e text:=p_row->>'entity';v jsonb:=p_row->'values';found jsonb;matches int:=0;
begin
 if e not in ('daycare_monthly_staffing_information','daycare_annual_staffing_baselines') then return private.portal_mcp_match_operational_row_realistic_staffing_base(p_row); end if;
 if nullif(p_row->>'record_id','') is not null then return p_row; end if;
 if e='daycare_monthly_staffing_information' then select count(*),(jsonb_agg(to_jsonb(t))->0) into matches,found from public.daycare_monthly_staffing_information t where t.daycare_id=(v->>'daycare_id')::uuid and t.school_year_month_id=(v->>'school_year_month_id')::uuid and t.rule_73_key=(v->>'rule_73_key')::uuid and t.rule_73_version=(v->>'rule_73_version')::int;
 else select count(*),(jsonb_agg(to_jsonb(t))->0) into matches,found from public.daycare_annual_staffing_baselines t where t.school_year_id=(v->>'school_year_id')::uuid and t.daycare_id=(v->>'daycare_id')::uuid and t.effective_from=(v->>'effective_from')::date and t.rule_74_key=(v->>'rule_74_key')::uuid and t.rule_74_version=(v->>'rule_74_version')::int; end if;
 if matches>1 then return p_row||jsonb_build_object('_match_conflict','AMBIGUOUS_STABLE_IDENTIFIERS'); end if;
 if matches=1 then return p_row||jsonb_build_object('record_id',found->>(private.portal_mcp_entity_meta(e)->>'id'),'expected_row_version',found->'row_version','_matched_record',found); end if;
 return p_row;
end $$;

comment on table public.daycare_monthly_staffing_information is 'Rule 73 monthly informational staffing; never an annual budget baseline.';
comment on table public.daycare_annual_staffing_baselines is 'Rule 74 approved persistent annual staffing baseline; changes only through governed permanent structural change.';

-- A lifecycle-only calendar correction may legitimately restage the exact 730
-- already-registered source rows. The previous helper attempted to register a
-- second source batch and then failed on immutable source-row identities.
create or replace function private.portal_mcp_register_calendar_source_evidence(p_batch_id uuid)
returns void language plpgsql security definer set search_path=public,private,extensions,pg_temp as $$
declare b public.mcp_ingestion_batches; v_source_batch_id uuid; v_day_count int; v_matched int;
begin
 select * into b from public.mcp_ingestion_batches where batch_id=p_batch_id for update;
 if b.batch_id is null or not exists(select 1 from jsonb_array_elements(b.rows) r where r->>'entity'='holiday_calendars') then return; end if;
 select nullif(r->'values'->>'source_batch_id','')::uuid into v_source_batch_id from jsonb_array_elements(b.rows) r where r->>'entity'='holiday_calendars' limit 1;
 select count(*) into v_day_count from jsonb_array_elements(b.rows) r where r->>'entity'='holiday_calendar_days';
 if v_day_count=0 then raise exception 'Calendar batch contains no calendar-day source evidence' using errcode='22023'; end if;
 select count(*) into v_matched
 from jsonb_array_elements(b.rows) r
 join public.canonical_source_rows s on s.source_row_id=(r->'values'->>'source_row_id')::uuid and s.row_fingerprint=r->'values'->>'source_fingerprint'
 where r->>'entity'='holiday_calendar_days';
 if v_matched=v_day_count and exists(select 1 from public.canonical_source_batches where source_batch_id=v_source_batch_id) then return; end if;
 raise exception 'Calendar source evidence must reuse the exact registered source batch and rows' using errcode='22023';
end $$;
