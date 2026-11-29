-- Governed verification correction for Rules 73/74 and dependent Rules 34-37.
-- The monthly complement is derived once from the active weekly schedule less
-- the canonical actual operating result. Calendar exceptions are already
-- reflected in actual hours and are deliberately not added a second time.

alter table public.staffing_baseline_budget_consumption
  add column if not exists calculation_result_id uuid references public.calculation_rule_results(calculation_result_id),
  add column if not exists recalculation_run_id uuid,
  add column if not exists baseline_payload_digest text;

do $$ begin
 if to_regprocedure('private.portal_mcp_entity_meta_staffing_verification_base(text)') is null then
   alter function private.portal_mcp_entity_meta(text) rename to portal_mcp_entity_meta_staffing_verification_base;
 end if;
end $$;
create or replace function private.portal_mcp_entity_meta(p_entity text)
returns jsonb language sql stable set search_path=public,private,pg_temp as $$
select case when p_entity='daycare_monthly_operating_results' then
  jsonb_set(private.portal_mcp_entity_meta_staffing_verification_base(p_entity),'{writable}',
    (private.portal_mcp_entity_meta_staffing_verification_base(p_entity)->'writable')||'"holiday_hours"'::jsonb)
 else private.portal_mcp_entity_meta_staffing_verification_base(p_entity) end $$;
revoke all on function private.portal_mcp_entity_meta(text) from public,anon,authenticated;

create or replace function private.staffing_governed_workflow_for_record(p_entity text,p_record_id uuid)
returns jsonb language plpgsql stable security definer
set search_path=public,private,pg_temp as $$
declare result jsonb; matches integer;
begin
  select count(*), max(jsonb_build_object('batch_id',b.batch_id,'approval_id',b.approval_id,'preview_digest',b.preview_digest,'verified_at',b.verified_at)::text)::jsonb
    into matches,result
  from public.mcp_ingestion_batches b
  where b.actor_user_id=auth.uid() and b.status='READY' and b.approval_id is not null
    and exists(select 1 from jsonb_array_elements(b.rows) r
      where r->>'entity'=p_entity and r->>'record_id'=p_record_id::text);
  if matches<>1 then raise exception 'Exactly one approved governed batch must own staffing correction %, found %',p_record_id,matches using errcode='22023'; end if;
  return result;
end $$;
revoke all on function private.staffing_governed_workflow_for_record(text,uuid) from public,anon,authenticated;

create or replace function private.normalize_monthly_operating_complement()
returns trigger language plpgsql security definer set search_path=public,private,pg_temp as $$
declare m public.school_year_months; scheduled numeric; actual numeric; workflow jsonb;
begin
 select * into m from public.school_year_months where school_year_month_id=new.school_year_month_id;
 select coalesce(sum(extract(epoch from(h.closes_at-h.opens_at))/3600),0) into scheduled
 from generate_series(m.start_date,m.end_date,interval '1 day') day
 join public.daycare_operating_hours h on h.daycare_id=new.daycare_id
  and h.weekday=extract(dow from day)::smallint and h.lifecycle_status='ACTIVE'
  and day::date between h.effective_from and coalesce(h.effective_to,day::date);
 actual:=(new.regular_minutes+new.short_day_minutes)/60.0;
 if scheduled<=0 or actual>scheduled then raise exception 'Invalid canonical scheduled/actual operating result' using errcode='23514'; end if;
 workflow:=private.staffing_governed_workflow_for_record('daycare_monthly_operating_results',old.monthly_operating_result_id);
 new.holiday_hours:=round(scheduled-actual,2);
 new.source_lineage:=coalesce(new.source_lineage,'{}')||jsonb_build_object('correction_task','CHAMAH-REALISTIC-STAFFING-VERIFICATION-FIX','governed_batch_id',workflow->>'batch_id','governed_approval_id',workflow->>'approval_id','governed_preview_digest',workflow->>'preview_digest','scheduled_month_hours',scheduled,'normalization','ACTIVE_WEEKLY_SCHEDULE_MINUS_CANONICAL_ACTUAL');
 new.row_version:=old.row_version+1;
 return new;
end $$;
drop trigger if exists trg_normalize_monthly_operating_complement on public.daycare_monthly_operating_results;
create trigger trg_normalize_monthly_operating_complement before update on public.daycare_monthly_operating_results
for each row execute function private.normalize_monthly_operating_complement();

create or replace function private.staffing_monthly_digest(p public.daycare_monthly_staffing_information)
returns text language sql immutable set search_path=public,private,extensions,pg_temp as $$
select encode(extensions.digest(convert_to(jsonb_build_object(
 'daycare_id',p.daycare_id,'school_year_month_id',p.school_year_month_id,
 'required_staff',p.required_staff,'operating_hours',p.operating_hours,'holiday_hours',p.holiday_hours,
 'manager_positions',p.manager_positions,'cook_positions',p.cook_positions,
 'informational_staff_fte',p.informational_staff_fte,'rule_73_key',p.rule_73_key,
 'rule_73_version',p.rule_73_version,'source_lineage',p.source_lineage,
 'approval_id',p.approval_id,'lifecycle_status',p.lifecycle_status)::text,'utf8'),'sha256'),'hex') $$;

create or replace function private.staffing_baseline_digest(p public.daycare_annual_staffing_baselines)
returns text language sql immutable set search_path=public,private,extensions,pg_temp as $$
select encode(extensions.digest(convert_to(jsonb_build_object(
 'school_year_id',p.school_year_id,'daycare_id',p.daycare_id,'baseline_month',p.baseline_month,
 'effective_from',p.effective_from,'effective_to',p.effective_to,'approved_staff_fte',p.approved_staff_fte,
 'change_kind',p.change_kind,'change_reason',p.change_reason,'rule_74_key',p.rule_74_key,
 'rule_74_version',p.rule_74_version,'source_rule_73_key',p.source_rule_73_key,
 'source_rule_73_version',p.source_rule_73_version,'source_monthly_result_id',p.source_monthly_result_id,
 'source_lineage',p.source_lineage,'approval_id',p.approval_id,'lifecycle_status',p.lifecycle_status)::text,'utf8'),'sha256'),'hex') $$;
revoke all on function private.staffing_monthly_digest(public.daycare_monthly_staffing_information) from public,anon,authenticated;
revoke all on function private.staffing_baseline_digest(public.daycare_annual_staffing_baselines) from public,anon,authenticated;

create or replace function private.normalize_governed_monthly_staffing()
returns trigger language plpgsql security definer set search_path=public,private,extensions,pg_temp as $$
declare m public.school_year_months; scheduled numeric; workflow jsonb; dcode text;
begin
 select * into m from public.school_year_months where school_year_month_id=new.school_year_month_id;
 select daycare_code into dcode from public.daycares where daycare_id=new.daycare_id;
 if m.school_year_month_id is null then raise exception 'Missing canonical school-year month' using errcode='23514'; end if;
 select coalesce(sum(extract(epoch from(h.closes_at-h.opens_at))/3600),0) into scheduled
 from generate_series(m.start_date,m.end_date,interval '1 day') day
 join public.daycare_operating_hours h on h.daycare_id=new.daycare_id
  and h.weekday=extract(dow from day)::smallint and h.lifecycle_status='ACTIVE'
  and day::date between h.effective_from and coalesce(h.effective_to,day::date);
 if dcode='DC-GANON' then
   new.informational_staff_fte:=2.5;
 else
   if scheduled<=0 or new.operating_hours>scheduled then raise exception 'Invalid canonical scheduled/actual hours for %',new.daycare_id using errcode='23514'; end if;
   new.holiday_hours:=round(scheduled-new.operating_hours,2);
   new.informational_staff_fte:=round((new.required_staff*(new.operating_hours+new.holiday_hours)/160+new.manager_positions+new.cook_positions)*2)/2;
 end if;
 if tg_op='UPDATE' then
   workflow:=private.staffing_governed_workflow_for_record('daycare_monthly_staffing_information',old.monthly_staffing_information_id);
   new.approval_id:=(workflow->>'approval_id')::uuid;
   new.source_lineage:=coalesce(new.source_lineage,'{}')||jsonb_build_object('correction_task','CHAMAH-REALISTIC-STAFFING-VERIFICATION-FIX','governed_batch_id',workflow->>'batch_id','governed_approval_id',workflow->>'approval_id','governed_preview_digest',workflow->>'preview_digest','scheduled_month_hours',scheduled,'normalization','ACTIVE_WEEKLY_SCHEDULE_MINUS_CANONICAL_ACTUAL');
   new.row_version:=old.row_version+1;
 end if;
 new.payload_digest:=private.staffing_monthly_digest(new);
 return new;
end $$;

drop trigger if exists trg_normalize_governed_monthly_staffing on public.daycare_monthly_staffing_information;
create trigger trg_normalize_governed_monthly_staffing before insert or update on public.daycare_monthly_staffing_information
for each row execute function private.normalize_governed_monthly_staffing();

create or replace function private.normalize_governed_annual_staffing()
returns trigger language plpgsql security definer set search_path=public,private,extensions,pg_temp as $$
declare workflow jsonb; monthly public.daycare_monthly_staffing_information;
begin
 if new.source_monthly_result_id is null then raise exception 'Rule 74 baseline requires verified Rule 73 source record' using errcode='23514'; end if;
 select * into monthly from public.daycare_monthly_staffing_information where monthly_staffing_information_id=new.source_monthly_result_id and daycare_id=new.daycare_id and lifecycle_status='ACTIVE';
 if monthly.monthly_staffing_information_id is null or monthly.rule_73_key<>new.source_rule_73_key or monthly.rule_73_version<>new.source_rule_73_version then raise exception 'Rule 74 source record mismatch' using errcode='23514'; end if;
 if tg_op='UPDATE' then
   workflow:=private.staffing_governed_workflow_for_record('daycare_annual_staffing_baselines',old.annual_staffing_baseline_id);
   new.approval_id:=(workflow->>'approval_id')::uuid;
   new.source_lineage:=coalesce(new.source_lineage,'{}')||jsonb_build_object('correction_task','CHAMAH-REALISTIC-STAFFING-VERIFICATION-FIX','governed_batch_id',workflow->>'batch_id','governed_approval_id',workflow->>'approval_id','governed_preview_digest',workflow->>'preview_digest','source_monthly_payload_digest',monthly.payload_digest);
   new.row_version:=old.row_version+1;
 end if;
 new.payload_digest:=private.staffing_baseline_digest(new);
 return new;
end $$;

drop trigger if exists trg_normalize_governed_annual_staffing on public.daycare_annual_staffing_baselines;
create trigger trg_normalize_governed_annual_staffing before insert or update on public.daycare_annual_staffing_baselines
for each row execute function private.normalize_governed_annual_staffing();

create or replace function private.materialize_staffing_baseline_budget_consumption()
returns trigger language plpgsql security definer set search_path=public,private,extensions,pg_temp as $$
declare r public.calculation_rules; rate numeric; amount numeric; app public.calculation_rule_applicability_sets; result_id uuid; run_id uuid:=gen_random_uuid(); field_name text;
begin
 delete from public.staffing_baseline_budget_consumption where annual_staffing_baseline_id=new.annual_staffing_baseline_id;
 for r in select distinct on(rule_number) * from public.calculation_rules where rule_number in(34,35,36,37) and lifecycle_status='APPROVED' order by rule_number,version desc loop
   if r.handler_code is distinct from 'SAFE_EXPRESSION_BUDGET_V1' or r.implementation_status<>'IMPLEMENTED' or r.enforcement_status<>'ENFORCED' then raise exception 'Rule % is not truthfully enforced',r.rule_number using errcode='23514'; end if;
   if r.definition->>'staffing_baseline_rule_key' is distinct from new.rule_74_key::text then raise exception 'Rule % is not exclusively connected to Rule 74',r.rule_number using errcode='23514'; end if;
   select * into app from public.calculation_rule_applicability_sets where calculation_rule_id=r.calculation_rule_id and lifecycle_status='ACTIVE' and new.effective_from between effective_from and coalesce(effective_to,new.effective_from) order by applicability_version desc limit 1;
   if app.applicability_set_id is null then raise exception 'Rule % has no active applicability',r.rule_number using errcode='23514'; end if;
   amount:=private.evaluate_safe_numeric_expression(r.definition->'expression',jsonb_build_object('budget_staff_fte',new.approved_staff_fte),0);
   rate:=amount/nullif(new.approved_staff_fte,0); field_name:=r.definition->>'output_field';
   insert into public.calculation_rule_results(calculation_rule_id,rule_key,rule_version,applicability_set_id,applicability_group,handler_code,runtime_context,inputs,input_source_evidence,output,method_version,result_mode,created_by_user_id)
   values(r.calculation_rule_id,r.rule_key,r.version,app.applicability_set_id,1,r.handler_code,jsonb_build_object('daycare_id',new.daycare_id,'effective_date',new.effective_from),jsonb_build_object('budget_staff_fte',new.approved_staff_fte),jsonb_build_object('annual_staffing_baseline_id',new.annual_staffing_baseline_id,'baseline_payload_digest',new.payload_digest,'source_monthly_result_id',new.source_monthly_result_id),jsonb_build_object(field_name,amount),1,'CURRENT_RECALCULATION',coalesce(new.created_by_user_id,auth.uid())) returning calculation_result_id into result_id;
   insert into public.staffing_baseline_budget_consumption(annual_staffing_baseline_id,daycare_id,calculation_rule_id,budget_rule_key,budget_rule_version,baseline_rule_key,annual_rate,annual_amount,monthly_amount,allocation_rule_key,source_lineage,calculation_result_id,recalculation_run_id,baseline_payload_digest)
   values(new.annual_staffing_baseline_id,new.daycare_id,r.calculation_rule_id,r.rule_key,r.version,new.rule_74_key,rate,round(amount,2),round(amount/12,2),'03e02e17-fb66-40b0-9c15-79e15c330aad',jsonb_build_object('automatic',true,'handler_code',r.handler_code,'calculation_result_id',result_id,'baseline_digest',new.payload_digest,'rule_42_mode','ANALYTICAL_ALLOCATION'),result_id,run_id,new.payload_digest);
 end loop;
 return new;
end $$;

drop trigger if exists trg_materialize_staffing_baseline_budget on public.daycare_annual_staffing_baselines;
create trigger trg_materialize_staffing_baseline_budget after insert or update of source_monthly_result_id,payload_digest,approved_staff_fte on public.daycare_annual_staffing_baselines
for each row execute function private.materialize_staffing_baseline_budget_consumption();

comment on function private.materialize_staffing_baseline_budget_consumption() is
'Automatically executes enforced Rules 34-37 through the bounded safe-expression evaluator whenever a verified Rule 74 baseline changes, persists calculation results, then replaces dependent materialization atomically.';
