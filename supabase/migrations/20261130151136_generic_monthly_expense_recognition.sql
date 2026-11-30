-- CHAMAH-GENERIC-MONTHLY-EXPENSE-RECOGNITION

insert into public.calculation_rule_handlers(handler_code,rule_type,contract_version,implementation_status,enforcement_status,operation_code,input_contract,output_contract)
values(
  'PAYROLL_OCCUPANCY_ANALYTICAL_V1','OPERATIONAL_PROCEDURE',1,'IMPLEMENTED','ENFORCED','ANALYTICAL_PAYROLL_ALLOCATION',
  '{"required":["canonical_employee_id","effective_role","monthly_enrollment","employer_cost"],"missing_input_policy":"BLOCK_NOT_ZERO"}'::jsonb,
  '{"fields":["analytical_allocations","source_total","allocated_total","reconciles"],"canonical_fact_mutation":false}'::jsonb
)
on conflict(handler_code) do update set input_contract=excluded.input_contract,output_contract=excluded.output_contract;

create or replace function private.validate_monthly_expense_recognition_rule()
returns trigger language plpgsql security invoker set search_path=public,private,pg_temp as $$
declare recognition jsonb:=new.definition->'expense_recognition'; method text; eligible_count integer; eligible_distinct integer;
begin
  if recognition is not null then
    if jsonb_typeof(recognition)<>'object' then raise exception 'expense_recognition must be an object' using errcode='23514'; end if;
    method:=recognition->>'method';
    if method not in ('MONTHLY_PRORATA','DESIGNATED_MONTH','ACTUAL_OR_APPROVED_CHARGE_MONTH','ANNUAL_INFORMATION_ONLY') then raise exception 'Unsupported expense recognition method' using errcode='23514'; end if;
    if coalesce((recognition->>'annual_amount_per_unit')::numeric,0)<0 then raise exception 'Annual amount per unit cannot be negative' using errcode='23514'; end if;
    if method='MONTHLY_PRORATA' and coalesce((recognition->>'months')::integer,12)<>12 then raise exception 'MONTHLY_PRORATA must use 12 months' using errcode='23514'; end if;
    if method='DESIGNATED_MONTH' and coalesce((recognition->>'designated_month')::integer,0) not between 1 and 12 then raise exception 'DESIGNATED_MONTH requires month 1-12' using errcode='23514'; end if;
    if nullif(recognition->>'approved_charge_month','') is not null and (recognition->>'approved_charge_month')::date<>date_trunc('month',(recognition->>'approved_charge_month')::date)::date then raise exception 'approved_charge_month must be the first day of a month' using errcode='23514'; end if;
  end if;
  if new.handler_code='PAYROLL_OCCUPANCY_ANALYTICAL_V1' then
    if new.definition->>'role_code' is null or new.definition->>'occupancy_source'<>'MONTHLY_ENROLLMENT' or coalesce((new.definition->>'analytical_only')::boolean,false) is not true or new.definition->>'rounding_method'<>'LARGEST_REMAINDER_CENTS' then raise exception 'Invalid payroll occupancy analytical rule contract' using errcode='23514'; end if;
    if jsonb_typeof(new.definition->'eligible_daycare_codes')<>'array' or jsonb_array_length(new.definition->'eligible_daycare_codes')=0 then raise exception 'Eligible daycare codes are required' using errcode='23514'; end if;
    select count(*),count(distinct value) into eligible_count,eligible_distinct from jsonb_array_elements_text(new.definition->'eligible_daycare_codes');
    if eligible_count<>eligible_distinct then raise exception 'Eligible daycare codes must be unique' using errcode='23514'; end if;
    if exists(select 1 from jsonb_array_elements_text(coalesce(new.definition->'excluded_daycare_codes','[]'::jsonb)) x where x.value in(select value from jsonb_array_elements_text(new.definition->'eligible_daycare_codes'))) then raise exception 'Eligible and excluded daycare codes must be disjoint' using errcode='23514'; end if;
  end if;
  return new;
end $$;

drop trigger if exists trg_validate_monthly_expense_recognition on public.calculation_rules;
create trigger trg_validate_monthly_expense_recognition before insert or update on public.calculation_rules for each row execute function private.validate_monthly_expense_recognition_rule();

-- Repair the governed rule commit path so replacements preserve rule_number,
-- legacy APPROVED rules can be versioned, and CREATE requires an explicit
-- collision-free rule number.
create or replace function public.portal_mcp_commit_calculation_rule(p_batch_id uuid,p_approval_id uuid,p_expected_batch_version integer)
returns jsonb language plpgsql security definer set search_path=public,private,extensions,pg_temp as $$
declare b public.calculation_rule_change_batches; r jsonb; item jsonb; old_rule public.calculation_rules; new_rule public.calculation_rules; approval_payload jsonb; conflicts jsonb; new_key uuid; new_version int; new_rule_number bigint; handler public.calculation_rule_handlers;
begin
  if not private.portal_is_authorized(auth.uid(),'RULES.WRITE') then raise exception 'Not authorized' using errcode='42501'; end if;
  select * into b from public.calculation_rule_change_batches where batch_id=p_batch_id and actor_user_id=auth.uid() for update;
  if b.batch_id is null then raise exception 'Batch not found' using errcode='P0002'; end if;
  if b.status='COMMITTED' and b.approval_id=p_approval_id then return public.portal_mcp_get_calculation_rule_batch(b.batch_id); end if;
  if b.status<>'APPROVED' or b.approval_id<>p_approval_id or b.row_version<>p_expected_batch_version then raise exception 'Stale, unapproved or mismatched batch' using errcode='P0001'; end if;
  approval_payload:=jsonb_build_object('batch_id',b.batch_id,'payload_digest',b.payload_digest,'operation',b.operation,'expected_version',b.expected_version,'row_version',b.row_version-1);
  perform private.portal_consume_approval(p_approval_id,'RULES.WRITE','CALCULATION_RULE_BATCH',b.batch_id,approval_payload);
  r:=b.payload->'rule'; perform pg_advisory_xact_lock(hashtextextended(r->>'rule_type'||':'||coalesce(r->>'handler_code','STORED_ONLY'),0));
  conflicts:=private.calculation_rule_conflicts(b.payload); if jsonb_array_length(conflicts)>0 then raise exception 'Applicable rule conflict detected' using errcode='23P01'; end if;
  if b.operation='REPLACE' then
    select * into old_rule from public.calculation_rules where rule_key=(r->>'rule_key')::uuid and lifecycle_status in ('ACTIVE','APPROVED') order by version desc limit 1 for update;
    if old_rule.calculation_rule_id is null or old_rule.version<>b.expected_version then raise exception 'Rule version changed' using errcode='P0001'; end if;
    new_key:=old_rule.rule_key; new_version:=old_rule.version+1; new_rule_number:=old_rule.rule_number;
  else
    new_key:=coalesce((r->>'rule_key')::uuid,gen_random_uuid()); new_version:=1; new_rule_number:=(r->>'rule_number')::bigint;
    if new_rule_number is null or exists(select 1 from public.calculation_rules where rule_number=new_rule_number and rule_key<>new_key) then raise exception 'CREATE requires an unused rule_number' using errcode='23505'; end if;
  end if;
  if nullif(r->>'handler_code','') is not null then select * into handler from public.calculation_rule_handlers where handler_code=r->>'handler_code' and implementation_status='IMPLEMENTED'; end if;
  insert into public.calculation_rules(rule_key,rule_number,rule_type,display_name,instruction,definition,effective_from,effective_to,rule_priority,lifecycle_status,source_evidence,approval_evidence,supersedes_rule_id,previous_version_id,version,created_by_user_id,updated_by_user_id,handler_code,implementation_status,enforcement_status,approval_id,approved_at,change_reason,change_summary,structured_diff,preview_reference,approval_reference,commit_reference,approved_by_user_id)
  values(new_key,new_rule_number,r->>'rule_type',r->>'display_name',r->>'instruction',r->'definition',(r->>'effective_from')::date,nullif(r->>'effective_to','')::date,coalesce((r->>'rule_priority')::smallint,100),'DRAFT',r->'source_evidence',jsonb_build_object('approval_id',p_approval_id,'payload_digest',b.payload_digest,'batch_id',b.batch_id),old_rule.calculation_rule_id,old_rule.calculation_rule_id,new_version,auth.uid(),auth.uid(),handler.handler_code,case when handler.handler_code is null then 'STORED_ONLY' else 'IMPLEMENTED' end,case when handler.enforcement_status='ENFORCED' then 'ENFORCED' else 'NOT_ENFORCED' end,p_approval_id,now(),b.payload#>>'{amendment,change_reason}',b.payload#>>'{amendment,change_summary}',coalesce(b.payload#>'{amendment,structured_diff}','{}'::jsonb),b.batch_id,p_approval_id,b.batch_id,auth.uid()) returning * into new_rule;
  for item in select * from jsonb_array_elements(b.payload->'applicability') loop
    insert into public.calculation_rule_contexts(calculation_rule_id,applicability_group,context_kind,school_year_id,calendar_year_id,daycare_id,classroom_id,age_group_id,budget_category_id,allocation_unit_id,context_code,created_by_user_id)
    values(new_rule.calculation_rule_id,(item->>'applicability_group')::int,item->>'context_kind',case when item->>'context_kind'='SCHOOL_YEAR' then (item->>'context_id')::uuid end,case when item->>'context_kind'='CALENDAR_YEAR' then (item->>'context_id')::uuid end,case when item->>'context_kind'='DAYCARE' then (item->>'context_id')::uuid end,case when item->>'context_kind'='CLASSROOM' then (item->>'context_id')::uuid end,case when item->>'context_kind'='AGE_GROUP' then (item->>'context_id')::uuid end,case when item->>'context_kind'='BUDGET_CATEGORY' then (item->>'context_id')::uuid end,case when item->>'context_kind'='ALLOCATION_UNIT' then (item->>'context_id')::uuid end,case when item->>'context_kind'='FRAMEWORK_TYPE' then item->>'context_code' end,auth.uid());
  end loop;
  update public.calculation_rules set lifecycle_status='ACTIVE',updated_at=now(),row_version=row_version+1 where calculation_rule_id=new_rule.calculation_rule_id returning * into new_rule;
  if old_rule.calculation_rule_id is not null then
    update public.calculation_rule_applicability_sets set lifecycle_status='REPLACED' where calculation_rule_id=old_rule.calculation_rule_id and lifecycle_status='ACTIVE';
    update public.calculation_rules set lifecycle_status='REPLACED',updated_at=now(),updated_by_user_id=auth.uid(),row_version=row_version+1 where calculation_rule_id=old_rule.calculation_rule_id;
  end if;
  update public.calculation_rule_change_batches set status='COMMITTED',committed_rule_id=new_rule.calculation_rule_id,committed_at=now(),row_version=row_version+1 where batch_id=b.batch_id;
  insert into public.portal_authorization_audit(actor_user_id,channel,action_code,resource_type,resource_id,decision,approval_id,detail) values(auth.uid(),'MCP','RULES.WRITE','CALCULATION_RULE',new_rule.calculation_rule_id,'SUCCESS',p_approval_id,jsonb_build_object('batch_id',b.batch_id,'payload_digest',b.payload_digest,'rule_key',new_rule.rule_key,'version',new_rule.version,'rule_number',new_rule.rule_number));
  return public.portal_mcp_get_calculation_rule_batch(b.batch_id);
end $$;

alter function public.portal_mcp_budget_actuals_resolved_v1(date,date) rename to portal_mcp_budget_actuals_generic_expense_v1;

create or replace function public.portal_mcp_budget_actuals_resolved_v1(p_from_month date,p_to_month date)
returns jsonb language plpgsql security definer set search_path=public,private,pg_temp as $$
declare base jsonb; shared_rows jsonb:='[]'::jsonb; shared_issues jsonb:='[]'::jsonb; shared_source_total numeric:=0; shared_total numeric:=0; shared_source_count integer:=0; shared_row_count integer:=0;
begin
  base:=public.portal_mcp_budget_actuals_generic_expense_v1(p_from_month,p_to_month);
  with rule_defs as (
    select distinct on(rule_key) calculation_rule_id,rule_key,rule_number,effective_from,effective_to,definition,
      definition->>'role_code' role_code,definition->>'target_budget_category_code' target_category_code
    from public.calculation_rules where handler_code='PAYROLL_OCCUPANCY_ANALYTICAL_V1' and lifecycle_status in ('ACTIVE','APPROVED') order by rule_key,version desc
  ), payroll_sources as (
    select pr.payroll_record_id,coalesce(pr.employee_id,em0.employee_id) employee_id,pr.payroll_month,pr.employer_cost
    from public.payroll_records pr left join public.employments em0 on em0.employment_id=pr.employment_id
    where pr.payroll_month between p_from_month and p_to_month and (pr.row_kind='SPLIT' or not exists(select 1 from public.payroll_records c where c.parent_payroll_record_id=pr.payroll_record_id))
  ), role_resolution as (
    select p.*,
      case when count(er.*) filter(where er.is_primary)=1 then (array_agg(er.role_code order by er.is_primary desc,er.effective_from desc,er.employee_role_id) filter(where er.is_primary))[1]
           when count(er.*) filter(where er.is_primary)>1 then null
           when count(er.*)=1 then (array_agg(er.role_code))[1] else null end role_code,
      case when count(er.*) filter(where er.is_primary)>1 or count(er.*)>1 and count(er.*) filter(where er.is_primary)=0 then 'AMBIGUOUS' when count(er.*)=0 then 'UNRESOLVED' else 'RESOLVED' end role_status
    from payroll_sources p left join public.employments em on em.employee_id=p.employee_id and p.payroll_month between date_trunc('month',em.employment_start_date)::date and coalesce(em.employment_end_date,'infinity'::date)
    left join public.employee_roles er on er.employment_id=em.employment_id and p.payroll_month between date_trunc('month',er.effective_from)::date and coalesce(er.effective_to,'infinity'::date)
    group by p.payroll_record_id,p.employee_id,p.payroll_month,p.employer_cost
  ), matched as (
    select rr.*,r.*,count(*) over(partition by rr.payroll_record_id) rule_match_count
    from role_resolution rr join rule_defs r on r.role_code=rr.role_code and rr.payroll_month between date_trunc('month',r.effective_from)::date and coalesce(r.effective_to,'infinity'::date) where rr.role_status='RESOLVED'
  ), targets as (
    select m.*,codes.daycare_code,codes.ordinality,d.daycare_id,d.allocation_unit_id,o.children_count
    from matched m cross join lateral jsonb_array_elements_text(m.definition->'eligible_daycare_codes') with ordinality codes(daycare_code,ordinality)
    left join public.daycares d on d.daycare_code=codes.daycare_code and d.lifecycle_status='ACTIVE'
    left join lateral(select sum(me.children_count)::numeric children_count from public.monthly_enrollment me join public.classrooms c on c.classroom_id=me.classroom_id where c.daycare_id=d.daycare_id and me.reporting_month=m.payroll_month) o on true
    where m.rule_match_count=1 and not exists(select 1 from jsonb_array_elements_text(coalesce(m.definition->'excluded_daycare_codes','[]'::jsonb)) x where x.value=codes.daycare_code)
  ), validity as (
    select payroll_record_id,count(*) target_count,count(*) filter(where daycare_id is not null and allocation_unit_id is not null and children_count is not null) evidence_count,sum(children_count) total_occupancy
    from targets group by payroll_record_id
  ), raw_shares as (
    select t.*,v.total_occupancy,round(t.employer_cost*100)::bigint total_cents,floor(round(t.employer_cost*100)*t.children_count/v.total_occupancy)::bigint base_cents,
      (round(t.employer_cost*100)*t.children_count/v.total_occupancy-floor(round(t.employer_cost*100)*t.children_count/v.total_occupancy)) fraction
    from targets t join validity v using(payroll_record_id) where v.target_count=v.evidence_count and v.total_occupancy>0
  ), ranked as (
    select r.*,row_number() over(partition by payroll_record_id order by fraction desc,daycare_code) remainder_rank,
      total_cents-sum(base_cents) over(partition by payroll_record_id) remainder_cents
    from raw_shares r
  ), final_shares as (
    select *,base_cents+case when remainder_rank<=remainder_cents then 1 else 0 end allocated_cents from ranked
  ), issue_rows as (
    select jsonb_build_object('payroll_record_id',rr.payroll_record_id,'reporting_month',rr.payroll_month,'status',case when rr.role_status<>'RESOLVED' then rr.role_status||'_ROLE' when m.rule_match_count>1 then 'AMBIGUOUS_ALLOCATION_RULE' when v.target_count<>v.evidence_count or coalesce(v.total_occupancy,0)<=0 then 'MISSING_OR_AMBIGUOUS_OCCUPANCY' end) issue
    from role_resolution rr left join matched m using(payroll_record_id) left join validity v using(payroll_record_id)
    where rr.role_status<>'RESOLVED' or coalesce(m.rule_match_count,0)>1 or (m.payroll_record_id is not null and (v.target_count<>v.evidence_count or coalesce(v.total_occupancy,0)<=0))
  )
  select coalesce((select jsonb_agg(jsonb_build_object('source_type_code','PAYROLL','source_record_id',payroll_record_id::text||':ROLE_OCCUPANCY:'||rule_key::text||':'||daycare_id::text,'parent_source_record_id',payroll_record_id::text,'reporting_month',payroll_month,'allocation_unit_id',allocation_unit_id,'daycare_id',daycare_id,'budget_category_id',bc.budget_category_id,'economic_event_type','ACTUAL_EXPENSE','amount',allocated_cents/100.0,'analytical_only',true,'classification_status','RESOLVED','attribution_status','ROLE_OCCUPANCY_ANALYTICAL','department_expense_policy_id',null,'assignment_candidate_count',0,'reporting_rule_number',rule_number,'role_code',role_code,'occupancy_children',children_count,'eligible_occupancy_total',total_occupancy) order by payroll_month,payroll_record_id,ordinality) from final_shares f left join public.budget_categories bc on bc.budget_category_code=f.target_category_code),'[]'::jsonb),
    coalesce((select jsonb_agg(issue) from issue_rows),'[]'::jsonb),coalesce((select sum(distinct employer_cost) from matched where rule_match_count=1),0),coalesce((select sum(allocated_cents)/100.0 from final_shares),0),coalesce((select count(distinct payroll_record_id) from final_shares),0),coalesce((select count(*) from final_shares),0)
  into shared_rows,shared_issues,shared_source_total,shared_total,shared_source_count,shared_row_count;
  return base||jsonb_build_object('rows',coalesce(base->'rows','[]'::jsonb)||shared_rows,'shared_role_payroll_allocations',shared_rows,'shared_role_payroll_issues',shared_issues,'shared_role_payroll_source_total',shared_source_total,'shared_role_payroll_analytical_total',shared_total,'shared_role_payroll_source_count',shared_source_count,'shared_role_payroll_allocation_count',shared_row_count,'shared_role_payroll_reconciles',shared_source_total=shared_total,'organization_total_includes_shared_role_analytical',false,'analytical_total',coalesce((base->>'analytical_rule_42_total')::numeric,0)+shared_total);
end $$;

create or replace function public.portal_mcp_monthly_expense_report(p_from_month date,p_to_month date,p_allocation_unit_id uuid default null)
returns jsonb language plpgsql security definer set search_path=public,private,pg_temp as $$
declare actuals jsonb; result jsonb;
begin
  perform private.portal_require_action('DATA.READ');
  if p_from_month is null or p_to_month is null or p_from_month<>date_trunc('month',p_from_month)::date or p_to_month<>date_trunc('month',p_to_month)::date or p_to_month<p_from_month then raise exception 'Invalid month range' using errcode='22023'; end if;
  actuals:=public.portal_mcp_budget_actuals_resolved_v1(p_from_month,p_to_month);
  with rules as (
    select distinct on(cr.rule_key) cr.rule_key,cr.rule_number,cr.version,cr.effective_from,cr.effective_to,cr.definition,cr.definition->'expense_recognition' recognition,bc.budget_category_id,bc.budget_category_code
    from public.calculation_rules cr join public.budget_categories bc on bc.budget_category_code=cr.definition->>'budget_category_code'
    where cr.lifecycle_status in ('ACTIVE','APPROVED') and cr.definition ? 'expense_recognition' order by cr.rule_key,cr.version desc
  ), months as (select generate_series(p_from_month,p_to_month,'1 month'::interval)::date reporting_month), units as (
    select d.daycare_id,d.allocation_unit_id,d.daycare_code,d.display_name from public.daycares d where d.lifecycle_status='ACTIVE' and (p_allocation_unit_id is null or d.allocation_unit_id=p_allocation_unit_id)
  ), classroom_qty as (
    select m.reporting_month,u.daycare_id,count(distinct c.classroom_id) filter(where me.children_count>0)::numeric quantity
    from months m cross join units u left join public.classrooms c on c.daycare_id=u.daycare_id and c.lifecycle_status='ACTIVE' left join public.monthly_enrollment me on me.classroom_id=c.classroom_id and me.reporting_month=m.reporting_month group by m.reporting_month,u.daycare_id
  ), child_qty as (
    select r.rule_key,u.daycare_id,count(distinct ce.child_id)::numeric quantity from rules r cross join units u left join public.child_enrollments ce on ce.daycare_id=u.daycare_id and ce.status='ACTIVE' and daterange(ce.effective_from,coalesce(ce.effective_to,'infinity'::date),'[]') && daterange(r.effective_from,coalesce(r.effective_to,'infinity'::date),'[]') group by r.rule_key,u.daycare_id
  ), candidates as (
    select r.*,m.reporting_month,u.daycare_id,u.allocation_unit_id,u.daycare_code,u.display_name,
      case when r.recognition->>'quantity_source'='ACTIVE_CLASSROOMS_MONTHLY' then cq.quantity when r.recognition->>'quantity_source'='DISTINCT_ENROLLED_CHILDREN_SCHOOL_YEAR' then ch.quantity else null end quantity
    from rules r cross join months m cross join units u left join classroom_qty cq on cq.reporting_month=m.reporting_month and cq.daycare_id=u.daycare_id left join child_qty ch on ch.rule_key=r.rule_key and ch.daycare_id=u.daycare_id
    where m.reporting_month between date_trunc('month',r.effective_from)::date and coalesce(r.effective_to,'infinity'::date)
  ), charge_months as (
    select c.rule_key,c.allocation_unit_id,count(distinct f.reporting_month) charge_month_count,min(f.reporting_month) actual_charge_month
    from candidates c left join public.budget_actual_facts f on f.allocation_unit_id=c.allocation_unit_id and f.budget_category_id=c.budget_category_id and f.lifecycle_status='APPROVED' and f.economic_event_type='ACTUAL_EXPENSE' and f.source_type_code in(select value from jsonb_array_elements_text(coalesce(c.recognition->'actual_charge_source_type_codes','[]'::jsonb))) group by c.rule_key,c.allocation_unit_id
  ), rows as (
    select c.*,round(coalesce(c.quantity,0)*(c.recognition->>'annual_amount_per_unit')::numeric,2) annual_budget_amount,
      case when c.recognition->>'method'='MONTHLY_PRORATA' then round((floor(round(coalesce(c.quantity,0)*(c.recognition->>'annual_amount_per_unit')::numeric*100)/12)+case when ((extract(year from c.reporting_month)-extract(year from date_trunc('month',c.effective_from)))*12+extract(month from c.reporting_month)-extract(month from c.effective_from)) < mod(round(coalesce(c.quantity,0)*(c.recognition->>'annual_amount_per_unit')::numeric*100)::bigint,12) then 1 else 0 end)/100,2)
           when c.recognition->>'method'='DESIGNATED_MONTH' and extract(month from c.reporting_month)=(c.recognition->>'designated_month')::int then round(coalesce(c.quantity,0)*(c.recognition->>'annual_amount_per_unit')::numeric,2)
           when c.recognition->>'method'='ACTUAL_OR_APPROVED_CHARGE_MONTH' and c.reporting_month=coalesce(case when cm.charge_month_count=1 then cm.actual_charge_month end,nullif(c.recognition->>'approved_charge_month','')::date) then round(coalesce(c.quantity,0)*(c.recognition->>'annual_amount_per_unit')::numeric,2) else 0 end managerial_recognized_expense,
      case when c.quantity is null then 'BLOCKED_MISSING_QUANTITY' when c.recognition->>'method'='ACTUAL_OR_APPROVED_CHARGE_MONTH' and cm.charge_month_count>1 then 'BLOCKED_AMBIGUOUS_CHARGE_MONTH' when c.recognition->>'method'='ACTUAL_OR_APPROVED_CHARGE_MONTH' and cm.actual_charge_month is null and nullif(c.recognition->>'approved_charge_month','') is null then 'ANNUAL_BUDGET_PENDING_RECOGNITION' when c.recognition->>'method'='ANNUAL_INFORMATION_ONLY' then 'ANNUAL_INFORMATION_ONLY' else 'SCHEDULED' end recognition_status,
      coalesce((select sum(abs(ba.allocation_amount)) from public.bank_allocations ba where ba.allocation_unit_id=c.allocation_unit_id and ba.budget_category_id=c.budget_category_id and ba.budget_month=c.reporting_month and ba.movement_type='EXPENSE'),0) actual_bank_payment
    from candidates c left join charge_months cm on cm.rule_key=c.rule_key and cm.allocation_unit_id=c.allocation_unit_id
  )
  select jsonb_build_object('rows',coalesce(jsonb_agg(jsonb_build_object('rule_key',rule_key,'rule_number',rule_number,'rule_version',version,'reporting_month',reporting_month,'allocation_unit_id',allocation_unit_id,'daycare_id',daycare_id,'daycare_code',daycare_code,'daycare_name',display_name,'budget_category_id',budget_category_id,'budget_category_code',budget_category_code,'recognition_method',recognition->>'method','quantity',quantity,'annual_amount_per_unit',(recognition->>'annual_amount_per_unit')::numeric,'annual_budget_amount',annual_budget_amount,'managerial_recognized_expense',managerial_recognized_expense,'actual_bank_payment',actual_bank_payment,'recognition_status',recognition_status) order by reporting_month,daycare_code,rule_number),'[]'::jsonb),
    'managerial_recognized_expense_total',coalesce(sum(managerial_recognized_expense),0),'actual_bank_payment_total',coalesce(sum(actual_bank_payment),0),
    'annual_budget_snapshot_total',coalesce(sum(annual_budget_amount) filter(where reporting_month=p_to_month),0),'pending_recognition_count',count(*) filter(where recognition_status like '%PENDING%' or recognition_status like 'BLOCKED%'),
    'canonical_actual_expense_total',(actuals->>'organization_actual_expense_total')::numeric,'canonical_payment_total',(actuals->>'payment_total')::numeric,'shared_role_payroll_analytical_total',(actuals->>'shared_role_payroll_analytical_total')::numeric,
    'shared_role_payroll_allocations',actuals->'shared_role_payroll_allocations','rule_42_analytical_total',(actuals->>'analytical_rule_42_total')::numeric,
    'annual_budget_managerial_expense_and_payment_are_distinct',true,'recognized_expense_is_analytical',true,'organization_total_unchanged',true,'payment_timing_changes_recognition',false) into result from rows;
  return result;
end $$;

create or replace function public.portal_mcp_budget_actuals(p_from_month date,p_to_month date)
returns jsonb language sql security definer set search_path=public,private,pg_temp as $$ select public.portal_mcp_budget_actuals_resolved_v1(p_from_month,p_to_month) $$;

revoke all on function public.portal_mcp_budget_actuals_generic_expense_v1(date,date),public.portal_mcp_budget_actuals_resolved_v1(date,date),public.portal_mcp_monthly_expense_report(date,date,uuid),public.portal_mcp_budget_actuals(date,date) from public,anon;
grant execute on function public.portal_mcp_budget_actuals(date,date),public.portal_mcp_monthly_expense_report(date,date,uuid) to authenticated;
