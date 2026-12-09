-- CHAMAH-MULTI-SOURCE-BUDGET-ACTUALS-CLOSURE
-- Complete source coverage, explicit unclassified reporting, payment/expense
-- separation, and a digest-bound Director approval workflow for employee rules.

create table public.employee_budget_allocation_batches (
  batch_id uuid primary key default gen_random_uuid(),
  actor_user_id uuid not null references auth.users(id),
  idempotency_key text not null,
  payload jsonb not null,
  preview_digest text not null,
  source_provenance jsonb not null,
  status text not null default 'READY' check (status in ('READY','COMMITTED')),
  approval_id uuid references public.portal_action_approvals(approval_id) on delete restrict,
  approval_row_version integer,
  committed_allocation_id uuid references public.employee_budget_category_allocations(employee_budget_allocation_id) on delete restrict,
  commit_result jsonb,
  created_at timestamptz not null default now(),
  committed_at timestamptz,
  row_version integer not null default 1 check (row_version>0),
  unique(actor_user_id,idempotency_key)
);

alter table public.employee_budget_allocation_batches enable row level security;
revoke all on public.employee_budget_allocation_batches from public,anon,authenticated;

create or replace function public.portal_mcp_preview_employee_budget_allocation(
  p_employee_id uuid,p_allocation_unit_id uuid,p_budget_category_id uuid,p_percent numeric,
  p_effective_from date,p_effective_to date default null,
  p_source_provenance jsonb default '{}'::jsonb,p_idempotency_key text default null
) returns jsonb language plpgsql security definer set search_path=public,private,extensions,pg_temp as $$
declare b public.employee_budget_allocation_batches; canonical jsonb; digest_value text; overlap_percent numeric; impact jsonb;
begin
  perform private.portal_require_action('DATA.READ');
  if p_percent<=0 or p_percent>100 or p_effective_from<>date_trunc('month',p_effective_from)::date
     or (p_effective_to is not null and (p_effective_to<p_effective_from or p_effective_to<>date_trunc('month',p_effective_to)::date)) then
    raise exception 'Invalid allocation preview' using errcode='22023';
  end if;
  if jsonb_typeof(p_source_provenance)<>'object' or p_source_provenance='{}'::jsonb then raise exception 'Source provenance is required' using errcode='22023'; end if;
  if length(trim(coalesce(p_idempotency_key,''))) not between 8 and 200 then raise exception 'Idempotency key is required' using errcode='22023'; end if;
  if not exists(select 1 from public.employees where employee_id=p_employee_id) or not exists(select 1 from public.allocation_units where allocation_unit_id=p_allocation_unit_id and lifecycle_status='ACTIVE') or not exists(select 1 from public.budget_categories where budget_category_id=p_budget_category_id and lifecycle_status='ACTIVE') then raise exception 'Employee, allocation unit, or budget category not found' using errcode='22023'; end if;
  select coalesce(sum(a.allocation_percent),0) into overlap_percent from public.employee_budget_category_allocations a
   where a.employee_id=p_employee_id and a.lifecycle_status='ACTIVE'
     and daterange(a.effective_from,coalesce(a.effective_to,'infinity'::date),'[]') && daterange(p_effective_from,coalesce(p_effective_to,'infinity'::date),'[]');
  if overlap_percent+p_percent>100 then raise exception 'Employee budget allocation exceeds 100 percent for an overlapping effective period' using errcode='23514'; end if;
  canonical:=jsonb_build_object('employee_id',p_employee_id,'allocation_unit_id',p_allocation_unit_id,'budget_category_id',p_budget_category_id,'allocation_percent',p_percent,'effective_from',p_effective_from,'effective_to',p_effective_to,'recurrence','MONTHLY');
  digest_value:=encode(extensions.digest(canonical::text,'sha256'),'hex');
  insert into public.employee_budget_allocation_batches(actor_user_id,idempotency_key,payload,preview_digest,source_provenance)
  values(auth.uid(),trim(p_idempotency_key),canonical,digest_value,p_source_provenance)
  on conflict(actor_user_id,idempotency_key) do update set idempotency_key=excluded.idempotency_key
  returning * into b;
  if b.preview_digest<>digest_value or b.payload<>canonical or b.source_provenance<>p_source_provenance then raise exception 'Idempotency key payload conflict' using errcode='22023'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('payroll_record_id',pr.payroll_record_id,'reporting_month',pr.payroll_month,'employer_cost',pr.employer_cost,'actual_expense_amount',round(pr.employer_cost*p_percent/100,2)) order by pr.payroll_month,pr.payroll_record_id),'[]'::jsonb) into impact
    from public.payroll_records pr where coalesce(pr.employee_id,(select e.employee_id from public.employments e where e.employment_id=pr.employment_id))=p_employee_id
      and pr.payroll_month between p_effective_from and coalesce(p_effective_to,'infinity'::date)
      and (pr.row_kind is distinct from 'PARENT' or not exists(select 1 from public.payroll_records c where c.parent_payroll_record_id=pr.payroll_record_id));
  return jsonb_build_object('status',b.status,'batch_id',b.batch_id,'row_version',b.row_version,'preview_digest',b.preview_digest,'payload',b.payload,'source_provenance',b.source_provenance,'monthly_impacts',impact,'canonical_rows_created',case when b.status='COMMITTED' then 1 else 0 end,'payments_created',0,'requires_director_approval',b.status<>'COMMITTED');
end $$;

create or replace function public.portal_mcp_request_employee_budget_allocation_approval(p_batch_id uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path=public,private,extensions,pg_temp as $$
declare b public.employee_budget_allocation_batches; aid uuid; expiry timestamptz:=now()+interval '10 minutes';
begin
  if not private.portal_is_authorized(auth.uid(),'OPERATIONS.WRITE') then raise exception 'Not authorized' using errcode='42501'; end if;
  if length(trim(coalesce(p_reason,''))) not between 3 and 500 then raise exception 'Approval reason required' using errcode='22023'; end if;
  select * into b from public.employee_budget_allocation_batches where batch_id=p_batch_id and actor_user_id=auth.uid() for update;
  if b.batch_id is null or b.status<>'READY' or b.preview_digest<>encode(extensions.digest(b.payload::text,'sha256'),'hex') then raise exception 'Batch missing, changed, or not ready' using errcode='22023'; end if;
  insert into public.portal_action_approvals(actor_user_id,action_code,resource_type,resource_id,payload_digest,reason,expires_at)
  values(auth.uid(),'OPERATIONS.WRITE','EMPLOYEE_BUDGET_ALLOCATION',b.batch_id,b.preview_digest,trim(p_reason),expiry) returning approval_id into aid;
  update public.employee_budget_allocation_batches set approval_id=aid,approval_row_version=row_version where batch_id=b.batch_id;
  insert into public.portal_authorization_audit(actor_user_id,channel,action_code,resource_type,resource_id,decision,approval_id,detail)
  values(auth.uid(),'MCP','OPERATIONS.WRITE','EMPLOYEE_BUDGET_ALLOCATION',b.batch_id,'APPROVAL_CREATED',aid,jsonb_build_object('preview_digest',b.preview_digest,'row_version',b.row_version));
  return jsonb_build_object('batch_id',b.batch_id,'approval_id',aid,'expires_at',expiry,'payload_digest',b.preview_digest,'row_version',b.row_version);
end $$;

create or replace function public.portal_mcp_commit_employee_budget_allocation(p_batch_id uuid,p_approval_id uuid,p_expected_row_version integer)
returns jsonb language plpgsql security definer set search_path=public,private,extensions,pg_temp as $$
declare b public.employee_budget_allocation_batches; allocation_id uuid; result jsonb;
begin
  if not private.portal_is_authorized(auth.uid(),'OPERATIONS.WRITE') then raise exception 'Not authorized' using errcode='42501'; end if;
  select * into b from public.employee_budget_allocation_batches where batch_id=p_batch_id and actor_user_id=auth.uid() for update;
  if b.status='COMMITTED' then return b.commit_result||jsonb_build_object('idempotent_replay',true); end if;
  if b.batch_id is null or b.status<>'READY' or b.row_version<>p_expected_row_version or b.approval_id is distinct from p_approval_id or b.approval_row_version is distinct from b.row_version or b.preview_digest<>encode(extensions.digest(b.payload::text,'sha256'),'hex') then raise exception 'Batch approval or concurrency mismatch' using errcode='22023'; end if;
  perform private.portal_consume_approval_digest(p_approval_id,'OPERATIONS.WRITE','EMPLOYEE_BUDGET_ALLOCATION',b.batch_id,b.preview_digest);
  insert into public.employee_budget_category_allocations(employee_id,allocation_unit_id,budget_category_id,allocation_percent,effective_from,effective_to,source_provenance,approval_id,notes,created_by_user_id,updated_by_user_id)
  values((b.payload->>'employee_id')::uuid,(b.payload->>'allocation_unit_id')::uuid,(b.payload->>'budget_category_id')::uuid,(b.payload->>'allocation_percent')::numeric,(b.payload->>'effective_from')::date,nullif(b.payload->>'effective_to','')::date,b.source_provenance,p_approval_id,'Director-approved recurring employer-cost allocation',auth.uid(),auth.uid()) returning employee_budget_allocation_id into allocation_id;
  result:=jsonb_build_object('batch_id',b.batch_id,'status','COMMITTED','employee_budget_allocation_id',allocation_id,'approval_id',p_approval_id,'preview_digest',b.preview_digest,'verified',true,'payload',b.payload,'source_provenance',b.source_provenance);
  update public.employee_budget_allocation_batches set status='COMMITTED',committed_allocation_id=allocation_id,committed_at=now(),commit_result=result,row_version=row_version+1 where batch_id=b.batch_id;
  insert into public.audit_events(entity_type,entity_id,operation,actor_user_id,new_values,source_type,occurred_at)
  values('EMPLOYEE_BUDGET_CATEGORY_ALLOCATION',allocation_id,'MCP_CREATE',auth.uid(),b.payload||jsonb_build_object('_mcp_batch_id',b.batch_id,'approval_id',p_approval_id,'preview_digest',b.preview_digest),'MCP',now());
  insert into public.portal_authorization_audit(actor_user_id,channel,action_code,resource_type,resource_id,decision,approval_id,detail)
  values(auth.uid(),'MCP','OPERATIONS.WRITE','EMPLOYEE_BUDGET_ALLOCATION',b.batch_id,'SUCCESS',p_approval_id,jsonb_build_object('employee_budget_allocation_id',allocation_id,'preview_digest',b.preview_digest));
  return result;
end $$;

create or replace function public.portal_mcp_get_employee_budget_allocation_batch(p_batch_id uuid)
returns jsonb language plpgsql security definer set search_path=public,private,pg_temp as $$
declare result jsonb;
begin
  perform private.portal_require_action('DATA.READ');
  select to_jsonb(b)||jsonb_build_object('allocation',to_jsonb(a),'approval',to_jsonb(ap)) into result
  from public.employee_budget_allocation_batches b left join public.employee_budget_category_allocations a on a.employee_budget_allocation_id=b.committed_allocation_id left join public.portal_action_approvals ap on ap.approval_id=b.approval_id
  where b.batch_id=p_batch_id and b.actor_user_id=auth.uid();
  if result is null then raise exception 'Batch not found' using errcode='P0002'; end if;
  return result;
end $$;

create or replace function public.portal_mcp_budget_actuals(p_from_month date,p_to_month date)
returns jsonb language plpgsql security definer set search_path=public,private,pg_temp as $$
declare result jsonb;
begin
  perform private.portal_require_action('DATA.READ');
  if p_from_month is null or p_to_month is null or p_from_month<>date_trunc('month',p_from_month)::date or p_to_month<>date_trunc('month',p_to_month)::date or p_to_month<p_from_month then raise exception 'Invalid month range' using errcode='22023'; end if;
  with payroll_sources as (
    select pr.*,coalesce(pr.employee_id,e.employee_id) resolved_employee_id
    from public.payroll_records pr left join public.employments e using(employment_id)
    where pr.payroll_month between p_from_month and p_to_month
      and (pr.row_kind='SPLIT' or not exists(select 1 from public.payroll_records c where c.parent_payroll_record_id=pr.payroll_record_id))
  ), payroll_base as (
    select pr.*,coalesce(pr.actual_allocation_unit_id,pr.allocation_unit_id,ea.allocation_unit_id) default_unit_id,
      coalesce(pr.actual_daycare_id,pr.daycare_id,ea.daycare_id) default_daycare_id,coalesce(pr.role_id,ea.role_id) default_role_id
    from payroll_sources pr left join lateral (
      select a.allocation_unit_id,a.daycare_id,a.role_id from public.employee_assignments a
      where a.employment_id=pr.employment_id and pr.payroll_month between date_trunc('month',a.effective_from)::date and coalesce(a.effective_to,'infinity'::date)
      order by a.is_primary desc,a.effective_from desc,a.assignment_id limit 1
    ) ea on true
  ), explicit_totals as (select payroll_record_id,coalesce(sum(allocation_amount),0) allocated from public.payroll_allocations group by payroll_record_id),
  recurring_totals as (select pr.payroll_record_id,coalesce(sum(a.allocation_percent),0) allocated_percent from payroll_base pr join public.employee_budget_category_allocations a on a.employee_id=pr.resolved_employee_id and a.lifecycle_status='ACTIVE' and pr.payroll_month between a.effective_from and coalesce(a.effective_to,'infinity'::date) where not exists(select 1 from public.payroll_allocations pa where pa.payroll_record_id=pr.payroll_record_id) group by pr.payroll_record_id),
  bank_rows as (
    select 'BANK'::text source_type_code,ba.bank_allocation_id::text source_record_id,bt.bank_transaction_id::text parent_source_record_id,ba.budget_month reporting_month,ba.allocation_unit_id,ba.daycare_id,ba.budget_category_id,
      case when c.budget_category_code in ('CAT-PAYROLL-STAFF','CAT-PAYROLL-NONSTAFF') then 'PAYMENT' else 'ACTUAL_EXPENSE' end economic_event_type,abs(ba.allocation_amount)::numeric amount,false analytical_only,
      case when ba.budget_category_id is null then 'UNCLASSIFIED_BUDGET_CATEGORY' when c.budget_category_code in ('CAT-PAYROLL-STAFF','CAT-PAYROLL-NONSTAFF') then 'BANK_SETTLEMENT_PAYMENT' else 'CLASSIFIED' end attribution_status
    from public.bank_allocations ba join public.bank_transactions bt using(bank_transaction_id) left join public.budget_categories c using(budget_category_id)
    where ba.budget_month between p_from_month and p_to_month and ba.movement_type='EXPENSE' and (c.budget_category_id is null or c.category_type='EXPENSE')
  ), explicit_payroll as (
    select 'PAYROLL'::text,pa.payroll_allocation_id::text,pr.payroll_record_id::text,pr.payroll_month,pa.allocation_unit_id,pa.daycare_id,pa.budget_category_id,'ACTUAL_EXPENSE'::text,pa.allocation_amount::numeric,false,'EXPLICIT_OVERRIDE'::text
    from public.payroll_allocations pa join payroll_base pr using(payroll_record_id)
  ), explicit_residual as (
    select 'PAYROLL',pr.payroll_record_id::text||':EXPLICIT-RESIDUAL',pr.payroll_record_id::text,pr.payroll_month,pr.default_unit_id,pr.default_daycare_id,null::uuid,'ACTUAL_EXPENSE',greatest(pr.employer_cost-et.allocated,0)::numeric,false,'UNCLASSIFIED_PARTIAL_EXPLICIT'
    from payroll_base pr join explicit_totals et using(payroll_record_id) where et.allocated<pr.employer_cost
  ), recurring_payroll as (
    select 'PAYROLL',pr.payroll_record_id::text||':'||a.employee_budget_allocation_id::text,pr.payroll_record_id::text,pr.payroll_month,a.allocation_unit_id,a.daycare_id,a.budget_category_id,'ACTUAL_EXPENSE',round(pr.employer_cost*a.allocation_percent/100,2)::numeric,false,'RECURRING_OVERRIDE'
    from payroll_base pr join public.employee_budget_category_allocations a on a.employee_id=pr.resolved_employee_id and a.lifecycle_status='ACTIVE' and pr.payroll_month between a.effective_from and coalesce(a.effective_to,'infinity'::date)
    where not exists(select 1 from explicit_totals et where et.payroll_record_id=pr.payroll_record_id)
  ), recurring_residual as (
    select 'PAYROLL',pr.payroll_record_id::text||':RECURRING-RESIDUAL',pr.payroll_record_id::text,pr.payroll_month,pr.default_unit_id,pr.default_daycare_id,null::uuid,'ACTUAL_EXPENSE',round(pr.employer_cost*(100-rt.allocated_percent)/100,2)::numeric,false,'UNCLASSIFIED_PARTIAL_RECURRING'
    from payroll_base pr join recurring_totals rt using(payroll_record_id) where rt.allocated_percent<100
  ), default_payroll as (
    select 'PAYROLL',pr.payroll_record_id::text,pr.payroll_record_id::text,pr.payroll_month,pr.default_unit_id,pr.default_daycare_id,bc.budget_category_id,'ACTUAL_EXPENSE',pr.employer_cost::numeric,false,
      case when pr.default_unit_id is null then 'UNCLASSIFIED_ALLOCATION_UNIT' when bc.budget_category_id is null then 'UNCLASSIFIED_BUDGET_CATEGORY' else 'DEFAULT_EXISTING_ATTRIBUTION' end
    from payroll_base pr left join public.roles r on r.role_id=pr.default_role_id left join public.budget_categories bc on bc.budget_category_code=case when r.role_code='ROLE-CAREGIVER' then 'CAT-PAYROLL-STAFF' else 'CAT-PAYROLL-NONSTAFF' end
    where not exists(select 1 from explicit_totals et where et.payroll_record_id=pr.payroll_record_id) and not exists(select 1 from recurring_totals rt where rt.payroll_record_id=pr.payroll_record_id)
  ), supplemental as (
    select f.source_type_code,f.budget_actual_fact_id::text,f.source_record_id,f.reporting_month,f.allocation_unit_id,f.daycare_id,f.budget_category_id,f.economic_event_type,f.amount,false,'CLASSIFIED'
    from public.budget_actual_facts f where f.reporting_month between p_from_month and p_to_month and f.lifecycle_status='APPROVED'
  ), canonical as (select * from bank_rows union all select * from explicit_payroll union all select * from explicit_residual union all select * from recurring_payroll union all select * from recurring_residual union all select * from default_payroll union all select * from supplemental),
  analytical as (
    select c.source_type_code,c.source_record_id||':RULE42:'||r.budget_expense_reporting_rule_id::text,c.parent_source_record_id,c.reporting_month,r.target_allocation_unit_id,null::uuid,c.budget_category_id,c.economic_event_type,round(c.amount*r.allocation_percent/100,2),true,'RULE42_ANALYTICAL'
    from canonical c join public.budget_expense_reporting_rules r on r.owner_allocation_unit_id=c.allocation_unit_id and r.lifecycle_status='ACTIVE' and (r.source_type_code is null or r.source_type_code=c.source_type_code) and (r.budget_category_id is null or r.budget_category_id=c.budget_category_id) and c.reporting_month between r.effective_from and coalesce(r.effective_to,'infinity'::date)
    where c.economic_event_type='ACTUAL_EXPENSE' and c.budget_category_id is not null
  ), all_rows as (select * from canonical union all select * from analytical)
  select jsonb_build_object('rows',coalesce(jsonb_agg(to_jsonb(all_rows) order by reporting_month,source_type_code,source_record_id),'[]'::jsonb),
    'organization_actual_expense_total',coalesce(sum(amount) filter(where economic_event_type='ACTUAL_EXPENSE' and not analytical_only),0),
    'canonical_actual_expense_total',coalesce(sum(amount) filter(where economic_event_type='ACTUAL_EXPENSE' and not analytical_only),0),
    'categorized_actual_expense_total',coalesce(sum(amount) filter(where economic_event_type='ACTUAL_EXPENSE' and not analytical_only and budget_category_id is not null),0),
    'unclassified_actual_expense_total',coalesce(sum(amount) filter(where economic_event_type='ACTUAL_EXPENSE' and not analytical_only and (budget_category_id is null or allocation_unit_id is null)),0),
    'payment_total',coalesce(sum(amount) filter(where economic_event_type='PAYMENT' and not analytical_only),0),
    'analytical_rule_42_total',coalesce(sum(amount) filter(where analytical_only),0),
    'canonical_row_count',count(*) filter(where not analytical_only),'unclassified_row_count',count(*) filter(where not analytical_only and (budget_category_id is null or allocation_unit_id is null)),
    'source_totals',coalesce((select jsonb_object_agg(source_type_code,total) from (select source_type_code,sum(amount) total from canonical where economic_event_type='ACTUAL_EXPENSE' group by source_type_code)s),'{}'::jsonb),
    'organization_total_includes_analytical',false,'bank_settlements_count_as_actual_expense',false,'rule_42_version',4,'rule_43_rate_ils_per_child',20) into result from all_rows;
  return result;
end $$;

revoke all on function public.portal_mcp_preview_employee_budget_allocation(uuid,uuid,uuid,numeric,date,date,jsonb,text),public.portal_mcp_request_employee_budget_allocation_approval(uuid,text),public.portal_mcp_commit_employee_budget_allocation(uuid,uuid,integer),public.portal_mcp_get_employee_budget_allocation_batch(uuid),public.portal_mcp_budget_actuals(date,date) from public,anon;
grant execute on function public.portal_mcp_preview_employee_budget_allocation(uuid,uuid,uuid,numeric,date,date,jsonb,text),public.portal_mcp_request_employee_budget_allocation_approval(uuid,text),public.portal_mcp_commit_employee_budget_allocation(uuid,uuid,integer),public.portal_mcp_get_employee_budget_allocation_batch(uuid),public.portal_mcp_budget_actuals(date,date) to authenticated;
