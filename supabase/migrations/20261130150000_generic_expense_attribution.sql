-- CHAMAH-GENERIC-EXPENSE-ATTRIBUTION

create table public.department_expense_attribution_policies (
  department_expense_policy_id uuid primary key default gen_random_uuid(),
  allocation_unit_id uuid not null references public.allocation_units(allocation_unit_id) on delete restrict,
  source_type_code text references public.budget_actual_source_types(source_type_code),
  expense_treatment text not null check (expense_treatment in ('INTENTIONALLY_NON_BUDGETED')),
  effective_from date,
  effective_to date,
  lifecycle_status text not null default 'ACTIVE' check (lifecycle_status in ('ACTIVE','INACTIVE','ARCHIVED')),
  source_provenance jsonb not null,
  approval_id uuid not null references public.portal_action_approvals(approval_id) on delete restrict,
  notes text,
  created_at timestamptz not null default now(),
  created_by_user_id uuid references auth.users(id),
  updated_at timestamptz not null default now(),
  updated_by_user_id uuid references auth.users(id),
  row_version integer not null default 1 check (row_version>0),
  check(effective_to is null or effective_from is null or effective_to>=effective_from)
);
create index department_expense_policies_resolution_idx on public.department_expense_attribution_policies(allocation_unit_id,source_type_code,effective_from,effective_to) where lifecycle_status='ACTIVE';

create or replace function private.validate_department_expense_policy()
returns trigger language plpgsql security invoker set search_path=public,private,pg_temp as $$
begin
  if new.lifecycle_status='ACTIVE' and exists(
    select 1 from public.department_expense_attribution_policies p
    where p.department_expense_policy_id<>coalesce(new.department_expense_policy_id,'00000000-0000-0000-0000-000000000000'::uuid)
      and p.lifecycle_status='ACTIVE' and p.allocation_unit_id=new.allocation_unit_id
      and p.source_type_code is not distinct from new.source_type_code
      and daterange(coalesce(p.effective_from,'-infinity'::date),coalesce(p.effective_to,'infinity'::date),'[]') && daterange(coalesce(new.effective_from,'-infinity'::date),coalesce(new.effective_to,'infinity'::date),'[]')
  ) then raise exception 'Overlapping active department expense policy' using errcode='23514'; end if;
  return new;
end $$;
create trigger validate_department_expense_policy before insert or update on public.department_expense_attribution_policies for each row execute function private.validate_department_expense_policy();
create trigger department_expense_policy_updated before update on public.department_expense_attribution_policies for each row execute function public.set_updated_at();

create table public.department_expense_policy_batches (
  batch_id uuid primary key default gen_random_uuid(),
  actor_user_id uuid not null references auth.users(id),
  idempotency_key text not null,
  payload jsonb not null,
  preview_digest text not null,
  source_provenance jsonb not null,
  status text not null default 'READY' check(status in ('READY','COMMITTED')),
  approval_id uuid references public.portal_action_approvals(approval_id) on delete restrict,
  approval_row_version integer,
  committed_policy_ids uuid[] not null default '{}',
  commit_result jsonb,
  created_at timestamptz not null default now(),
  committed_at timestamptz,
  row_version integer not null default 1 check(row_version>0),
  unique(actor_user_id,idempotency_key)
);

alter table public.department_expense_attribution_policies enable row level security;
alter table public.department_expense_policy_batches enable row level security;
revoke all on public.department_expense_attribution_policies,public.department_expense_policy_batches from public,anon,authenticated;

create or replace function public.portal_mcp_preview_department_expense_policies(p_policies jsonb,p_source_provenance jsonb,p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path=public,private,extensions,pg_temp as $$
declare item jsonb; canonical jsonb:='[]'::jsonb; digest_value text; b public.department_expense_policy_batches; impacts jsonb;
begin
  perform private.portal_require_action('DATA.READ');
  if jsonb_typeof(p_policies)<>'array' or jsonb_array_length(p_policies) not between 1 and 100 then raise exception 'Policies must be an array of 1-100 rows' using errcode='22023'; end if;
  if jsonb_typeof(p_source_provenance)<>'object' or p_source_provenance='{}'::jsonb then raise exception 'Source provenance is required' using errcode='22023'; end if;
  if length(trim(coalesce(p_idempotency_key,''))) not between 8 and 200 then raise exception 'Idempotency key is required' using errcode='22023'; end if;
  for item in select value from jsonb_array_elements(p_policies) loop
    if not exists(select 1 from public.allocation_units u where u.allocation_unit_id=(item->>'allocation_unit_id')::uuid and u.lifecycle_status='ACTIVE') then raise exception 'Active allocation unit not found' using errcode='22023'; end if;
    if coalesce(item->>'expense_treatment','')<>'INTENTIONALLY_NON_BUDGETED' then raise exception 'Invalid expense treatment' using errcode='22023'; end if;
    if nullif(item->>'source_type_code','') is not null and not exists(select 1 from public.budget_actual_source_types s where s.source_type_code=item->>'source_type_code' and s.lifecycle_status='ACTIVE') then raise exception 'Active source type not found' using errcode='22023'; end if;
    if nullif(item->>'effective_to','')::date is not null and nullif(item->>'effective_from','')::date is not null and (item->>'effective_to')::date<(item->>'effective_from')::date then raise exception 'Invalid effective range' using errcode='22023'; end if;
    canonical:=canonical||jsonb_build_array(jsonb_build_object('allocation_unit_id',(item->>'allocation_unit_id')::uuid,'source_type_code',nullif(item->>'source_type_code',''),'expense_treatment','INTENTIONALLY_NON_BUDGETED','effective_from',nullif(item->>'effective_from','')::date,'effective_to',nullif(item->>'effective_to','')::date,'notes',nullif(item->>'notes','')));
  end loop;
  if (select count(*) from jsonb_array_elements(canonical))<>(select count(distinct (x->>'allocation_unit_id',coalesce(x->>'source_type_code',''),coalesce(x->>'effective_from',''),coalesce(x->>'effective_to',''))) from jsonb_array_elements(canonical)x) then raise exception 'Duplicate policy rows' using errcode='22023'; end if;
  digest_value:=encode(extensions.digest(canonical::text,'sha256'),'hex');
  insert into public.department_expense_policy_batches(actor_user_id,idempotency_key,payload,preview_digest,source_provenance)
  values(auth.uid(),trim(p_idempotency_key),canonical,digest_value,p_source_provenance)
  on conflict(actor_user_id,idempotency_key) do update set idempotency_key=excluded.idempotency_key returning * into b;
  if b.payload<>canonical or b.preview_digest<>digest_value or b.source_provenance<>p_source_provenance then raise exception 'Idempotency key payload conflict' using errcode='22023'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('allocation_unit_id',p.allocation_unit_id,'source_type_code',p.source_type_code,'expense_treatment',p.expense_treatment,'matching_rows',coalesce(i.rows,0),'matching_amount',coalesce(i.amount,0)) order by p.allocation_unit_id),'[]'::jsonb) into impacts
  from jsonb_to_recordset(canonical) p(allocation_unit_id uuid,source_type_code text,expense_treatment text,effective_from date,effective_to date)
  left join lateral (select count(*) rows,round(coalesce(sum(abs(ba.allocation_amount)),0),2) amount from public.bank_allocations ba where (p.source_type_code='BANK' or p.source_type_code is null) and ba.allocation_unit_id=p.allocation_unit_id and ba.movement_type='EXPENSE' and ba.budget_category_id is null and ba.budget_month between coalesce(p.effective_from,'-infinity'::date) and coalesce(p.effective_to,'infinity'::date))i on true;
  return jsonb_build_object('status',b.status,'batch_id',b.batch_id,'row_version',b.row_version,'preview_digest',b.preview_digest,'payload',b.payload,'source_provenance',b.source_provenance,'reconciliation',impacts,'canonical_rows_created',case when b.status='COMMITTED' then cardinality(b.committed_policy_ids) else 0 end,'requires_director_approval',b.status<>'COMMITTED');
end $$;

create or replace function public.portal_mcp_request_department_expense_policy_approval(p_batch_id uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path=public,private,extensions,pg_temp as $$
declare b public.department_expense_policy_batches; aid uuid; expiry timestamptz:=now()+interval '10 minutes';
begin
  if not private.portal_is_authorized(auth.uid(),'OPERATIONS.WRITE') then raise exception 'Not authorized' using errcode='42501'; end if;
  if length(trim(coalesce(p_reason,''))) not between 3 and 500 then raise exception 'Approval reason required' using errcode='22023'; end if;
  select * into b from public.department_expense_policy_batches where batch_id=p_batch_id and actor_user_id=auth.uid() for update;
  if b.batch_id is null or b.status<>'READY' or b.preview_digest<>encode(extensions.digest(b.payload::text,'sha256'),'hex') then raise exception 'Batch missing, changed, or not ready' using errcode='22023'; end if;
  insert into public.portal_action_approvals(actor_user_id,action_code,resource_type,resource_id,payload_digest,reason,expires_at)
  values(auth.uid(),'OPERATIONS.WRITE','DEPARTMENT_EXPENSE_POLICY',b.batch_id,b.preview_digest,trim(p_reason),expiry) returning approval_id into aid;
  update public.department_expense_policy_batches set approval_id=aid,approval_row_version=row_version where batch_id=b.batch_id;
  insert into public.portal_authorization_audit(actor_user_id,channel,action_code,resource_type,resource_id,decision,approval_id,detail) values(auth.uid(),'MCP','OPERATIONS.WRITE','DEPARTMENT_EXPENSE_POLICY',b.batch_id,'APPROVAL_CREATED',aid,jsonb_build_object('preview_digest',b.preview_digest,'row_version',b.row_version));
  return jsonb_build_object('batch_id',b.batch_id,'approval_id',aid,'expires_at',expiry,'payload_digest',b.preview_digest,'row_version',b.row_version);
end $$;

create or replace function public.portal_mcp_commit_department_expense_policies(p_batch_id uuid,p_approval_id uuid,p_expected_row_version integer)
returns jsonb language plpgsql security definer set search_path=public,private,extensions,pg_temp as $$
declare b public.department_expense_policy_batches; item jsonb; pid uuid; ids uuid[]:='{}'; result jsonb;
begin
  if not private.portal_is_authorized(auth.uid(),'OPERATIONS.WRITE') then raise exception 'Not authorized' using errcode='42501'; end if;
  select * into b from public.department_expense_policy_batches where batch_id=p_batch_id and actor_user_id=auth.uid() for update;
  if b.status='COMMITTED' then return b.commit_result||jsonb_build_object('idempotent_replay',true); end if;
  if b.batch_id is null or b.status<>'READY' or b.row_version<>p_expected_row_version or b.approval_id is distinct from p_approval_id or b.approval_row_version is distinct from b.row_version or b.preview_digest<>encode(extensions.digest(b.payload::text,'sha256'),'hex') then raise exception 'Batch approval or concurrency mismatch' using errcode='22023'; end if;
  perform private.portal_consume_approval_digest(p_approval_id,'OPERATIONS.WRITE','DEPARTMENT_EXPENSE_POLICY',b.batch_id,b.preview_digest);
  for item in select value from jsonb_array_elements(b.payload) loop
    insert into public.department_expense_attribution_policies(allocation_unit_id,source_type_code,expense_treatment,effective_from,effective_to,source_provenance,approval_id,notes,created_by_user_id,updated_by_user_id)
    values((item->>'allocation_unit_id')::uuid,nullif(item->>'source_type_code',''),item->>'expense_treatment',nullif(item->>'effective_from','')::date,nullif(item->>'effective_to','')::date,b.source_provenance,p_approval_id,nullif(item->>'notes',''),auth.uid(),auth.uid()) returning department_expense_policy_id into pid;
    ids:=array_append(ids,pid);
    insert into public.audit_events(entity_type,entity_id,operation,actor_user_id,new_values,source_type,occurred_at) values('DEPARTMENT_EXPENSE_ATTRIBUTION_POLICY',pid,'MCP_CREATE',auth.uid(),item||jsonb_build_object('_mcp_batch_id',b.batch_id,'approval_id',p_approval_id,'preview_digest',b.preview_digest),'MCP',now());
  end loop;
  result:=jsonb_build_object('batch_id',b.batch_id,'status','COMMITTED','department_expense_policy_ids',ids,'approval_id',p_approval_id,'preview_digest',b.preview_digest,'verified',true,'payload',b.payload,'source_provenance',b.source_provenance);
  update public.department_expense_policy_batches set status='COMMITTED',committed_policy_ids=ids,committed_at=now(),commit_result=result,row_version=row_version+1 where batch_id=b.batch_id;
  insert into public.portal_authorization_audit(actor_user_id,channel,action_code,resource_type,resource_id,decision,approval_id,detail) values(auth.uid(),'MCP','OPERATIONS.WRITE','DEPARTMENT_EXPENSE_POLICY',b.batch_id,'SUCCESS',p_approval_id,jsonb_build_object('policy_count',cardinality(ids),'preview_digest',b.preview_digest));
  return result;
end $$;

create or replace function public.portal_mcp_get_department_expense_policy_batch(p_batch_id uuid)
returns jsonb language plpgsql security definer set search_path=public,private,pg_temp as $$
declare result jsonb;
begin
  perform private.portal_require_action('DATA.READ');
  select to_jsonb(b)||jsonb_build_object('policies',coalesce((select jsonb_agg(to_jsonb(p) order by p.created_at) from public.department_expense_attribution_policies p where p.department_expense_policy_id=any(b.committed_policy_ids)),'[]'::jsonb),'approval',to_jsonb(a)) into result
  from public.department_expense_policy_batches b left join public.portal_action_approvals a on a.approval_id=b.approval_id where b.batch_id=p_batch_id and b.actor_user_id=auth.uid();
  if result is null then raise exception 'Batch not found' using errcode='P0002'; end if;
  return result;
end $$;

create or replace function public.portal_mcp_budget_actuals_resolved_v1(p_from_month date,p_to_month date)
returns jsonb language plpgsql security definer set search_path=public,private,pg_temp as $$
declare result jsonb;
begin
  perform private.portal_require_action('DATA.READ');
  if p_from_month is null or p_to_month is null or p_from_month<>date_trunc('month',p_from_month)::date or p_to_month<>date_trunc('month',p_to_month)::date or p_to_month<p_from_month then raise exception 'Invalid month range' using errcode='22023'; end if;
  with payroll_sources as (
    select pr.*,coalesce(pr.employee_id,e.employee_id) resolved_employee_id from public.payroll_records pr left join public.employments e using(employment_id)
    where pr.payroll_month between p_from_month and p_to_month and (pr.row_kind='SPLIT' or not exists(select 1 from public.payroll_records c where c.parent_payroll_record_id=pr.payroll_record_id))
  ), payroll_base as (
    select pr.*,coalesce(pr.actual_allocation_unit_id,pr.allocation_unit_id,case when ar.resolution='RESOLVED' then ar.allocation_unit_id end) default_unit_id,
      coalesce(pr.actual_daycare_id,pr.daycare_id,case when ar.resolution='RESOLVED' then ar.daycare_id end) default_daycare_id,
      coalesce(pr.role_id,case when ar.resolution='RESOLVED' then ar.role_id end) default_role_id,
      case when coalesce(pr.actual_allocation_unit_id,pr.allocation_unit_id) is not null then 'RESOLVED' else ar.resolution end assignment_resolution,
      ar.candidate_count,ar.primary_count
    from payroll_sources pr left join lateral (
      select case when count(*) filter(where a.is_primary)=1 then 'RESOLVED' when count(*) filter(where a.is_primary)>1 then 'AMBIGUOUS' when count(*)=1 then 'RESOLVED' when count(*)>1 then 'AMBIGUOUS' else 'UNRESOLVED' end resolution,
        (array_agg(a.allocation_unit_id order by a.is_primary desc,a.effective_from desc,a.assignment_id))[1] allocation_unit_id,
        (array_agg(a.daycare_id order by a.is_primary desc,a.effective_from desc,a.assignment_id))[1] daycare_id,
        (array_agg(a.role_id order by a.is_primary desc,a.effective_from desc,a.assignment_id))[1] role_id,count(*) candidate_count,count(*) filter(where a.is_primary) primary_count
      from public.employments em join public.employee_assignments a using(employment_id)
      where em.employee_id=pr.resolved_employee_id and pr.payroll_month between date_trunc('month',em.employment_start_date)::date and coalesce(em.employment_end_date,'infinity'::date) and pr.payroll_month between date_trunc('month',a.effective_from)::date and coalesce(a.effective_to,'infinity'::date)
    ) ar on true
  ), explicit_totals as (select payroll_record_id,coalesce(sum(allocation_amount),0) allocated from public.payroll_allocations group by payroll_record_id),
  recurring_totals as (select pr.payroll_record_id,coalesce(sum(a.allocation_percent),0) allocated_percent from payroll_base pr join public.employee_budget_category_allocations a on a.employee_id=pr.resolved_employee_id and a.lifecycle_status='ACTIVE' and pr.payroll_month between a.effective_from and coalesce(a.effective_to,'infinity'::date) where not exists(select 1 from public.payroll_allocations pa where pa.payroll_record_id=pr.payroll_record_id) group by pr.payroll_record_id),
  bank_rows as (
    select 'BANK'::text source_type_code,ba.bank_allocation_id::text source_record_id,bt.bank_transaction_id::text parent_source_record_id,ba.budget_month reporting_month,ba.allocation_unit_id,ba.daycare_id,ba.budget_category_id,
      case when c.budget_category_code in ('CAT-PAYROLL-STAFF','CAT-PAYROLL-NONSTAFF') then 'PAYMENT' else 'ACTUAL_EXPENSE' end economic_event_type,abs(ba.allocation_amount)::numeric amount,false analytical_only,
      case when ba.allocation_unit_id is null then 'UNRESOLVED' when ba.budget_category_id is not null then 'RESOLVED' when pol.top_count>1 then 'AMBIGUOUS' when pol.expense_treatment='INTENTIONALLY_NON_BUDGETED' then 'INTENTIONALLY_NON_BUDGETED' else 'UNRESOLVED' end classification_status,
      case when c.budget_category_code in ('CAT-PAYROLL-STAFF','CAT-PAYROLL-NONSTAFF') then 'BANK_SETTLEMENT_PAYMENT' when ba.budget_category_id is not null then 'CLASSIFIED' when pol.expense_treatment='INTENTIONALLY_NON_BUDGETED' and pol.top_count=1 then 'DEPARTMENT_POLICY' when pol.top_count>1 then 'AMBIGUOUS_DEPARTMENT_POLICY' else 'UNRESOLVED_BUDGET_CATEGORY' end attribution_status,
      pol.department_expense_policy_id,0::integer assignment_candidate_count
    from public.bank_allocations ba join public.bank_transactions bt using(bank_transaction_id) left join public.budget_categories c using(budget_category_id)
    left join lateral (
      select count(*) top_count,(array_agg(p.expense_treatment order by (p.source_type_code is not null) desc,p.created_at desc))[1] expense_treatment,(array_agg(p.department_expense_policy_id order by (p.source_type_code is not null) desc,p.created_at desc))[1] department_expense_policy_id
      from public.department_expense_attribution_policies p where p.lifecycle_status='ACTIVE' and p.allocation_unit_id=ba.allocation_unit_id and (p.source_type_code='BANK' or p.source_type_code is null) and ba.budget_month between coalesce(p.effective_from,'-infinity'::date) and coalesce(p.effective_to,'infinity'::date)
        and (p.source_type_code is not null or not exists(select 1 from public.department_expense_attribution_policies sp where sp.lifecycle_status='ACTIVE' and sp.allocation_unit_id=ba.allocation_unit_id and sp.source_type_code='BANK' and ba.budget_month between coalesce(sp.effective_from,'-infinity'::date) and coalesce(sp.effective_to,'infinity'::date)))
    )pol on true
    where ba.budget_month between p_from_month and p_to_month and ba.movement_type='EXPENSE' and (c.budget_category_id is null or c.category_type='EXPENSE')
  ), explicit_payroll as (
    select 'PAYROLL'::text,pa.payroll_allocation_id::text,pr.payroll_record_id::text,pr.payroll_month,pa.allocation_unit_id,pa.daycare_id,pa.budget_category_id,'ACTUAL_EXPENSE'::text,pa.allocation_amount::numeric,false,
      case when pa.allocation_unit_id is not null and pa.budget_category_id is not null then 'RESOLVED' else 'UNRESOLVED' end,'EXPLICIT_OVERRIDE',null::uuid,0
    from public.payroll_allocations pa join payroll_base pr using(payroll_record_id)
  ), explicit_residual as (
    select 'PAYROLL',pr.payroll_record_id::text||':EXPLICIT-RESIDUAL',pr.payroll_record_id::text,pr.payroll_month,pr.default_unit_id,pr.default_daycare_id,null::uuid,'ACTUAL_EXPENSE',greatest(pr.employer_cost-et.allocated,0)::numeric,false,'UNRESOLVED','PARTIAL_EXPLICIT_RESIDUAL',null::uuid,pr.candidate_count::integer
    from payroll_base pr join explicit_totals et using(payroll_record_id) where et.allocated<pr.employer_cost
  ), recurring_payroll as (
    select 'PAYROLL',pr.payroll_record_id::text||':'||a.employee_budget_allocation_id::text,pr.payroll_record_id::text,pr.payroll_month,a.allocation_unit_id,a.daycare_id,a.budget_category_id,'ACTUAL_EXPENSE',round(pr.employer_cost*a.allocation_percent/100,2)::numeric,false,'RESOLVED','RECURRING_OVERRIDE',null::uuid,0
    from payroll_base pr join public.employee_budget_category_allocations a on a.employee_id=pr.resolved_employee_id and a.lifecycle_status='ACTIVE' and pr.payroll_month between a.effective_from and coalesce(a.effective_to,'infinity'::date) where not exists(select 1 from explicit_totals et where et.payroll_record_id=pr.payroll_record_id)
  ), recurring_residual as (
    select 'PAYROLL',pr.payroll_record_id::text||':RECURRING-RESIDUAL',pr.payroll_record_id::text,pr.payroll_month,pr.default_unit_id,pr.default_daycare_id,null::uuid,'ACTUAL_EXPENSE',round(pr.employer_cost*(100-rt.allocated_percent)/100,2)::numeric,false,'UNRESOLVED','PARTIAL_RECURRING_RESIDUAL',null::uuid,pr.candidate_count::integer
    from payroll_base pr join recurring_totals rt using(payroll_record_id) where rt.allocated_percent<100
  ), default_payroll as (
    select 'PAYROLL',pr.payroll_record_id::text,pr.payroll_record_id::text,pr.payroll_month,pr.default_unit_id,pr.default_daycare_id,case when pr.assignment_resolution='RESOLVED' then bc.budget_category_id end,'ACTUAL_EXPENSE',pr.employer_cost::numeric,false,
      case when pr.assignment_resolution='AMBIGUOUS' then 'AMBIGUOUS' when pr.default_unit_id is null or bc.budget_category_id is null then 'UNRESOLVED' else 'RESOLVED' end,
      case when pr.assignment_resolution='AMBIGUOUS' then 'AMBIGUOUS_MONTHLY_ASSIGNMENT' when pr.default_unit_id is null then 'UNRESOLVED_MONTHLY_ASSIGNMENT' when bc.budget_category_id is null then 'UNRESOLVED_BUDGET_CATEGORY' else 'CANONICAL_EMPLOYEE_MONTHLY_ASSIGNMENT' end,null::uuid,pr.candidate_count::integer
    from payroll_base pr left join public.roles r on r.role_id=pr.default_role_id left join public.budget_categories bc on bc.budget_category_code=case when r.role_code='ROLE-CAREGIVER' then 'CAT-PAYROLL-STAFF' else 'CAT-PAYROLL-NONSTAFF' end
    where not exists(select 1 from explicit_totals et where et.payroll_record_id=pr.payroll_record_id) and not exists(select 1 from recurring_totals rt where rt.payroll_record_id=pr.payroll_record_id)
  ), supplemental as (
    select f.source_type_code,f.budget_actual_fact_id::text,f.source_record_id,f.reporting_month,f.allocation_unit_id,f.daycare_id,f.budget_category_id,f.economic_event_type,f.amount,false,
      case when f.allocation_unit_id is not null and f.budget_category_id is not null then 'RESOLVED' else 'UNRESOLVED' end,'CLASSIFIED',null::uuid,0
    from public.budget_actual_facts f where f.reporting_month between p_from_month and p_to_month and f.lifecycle_status='APPROVED'
  ), canonical as (select * from bank_rows union all select * from explicit_payroll union all select * from explicit_residual union all select * from recurring_payroll union all select * from recurring_residual union all select * from default_payroll union all select * from supplemental),
  analytical as (
    select c.source_type_code,c.source_record_id||':RULE42:'||r.budget_expense_reporting_rule_id::text,c.parent_source_record_id,c.reporting_month,r.target_allocation_unit_id,null::uuid,c.budget_category_id,c.economic_event_type,round(c.amount*r.allocation_percent/100,2),true,'RESOLVED','RULE42_ANALYTICAL',null::uuid,0
    from canonical c join public.budget_expense_reporting_rules r on r.owner_allocation_unit_id=c.allocation_unit_id and r.lifecycle_status='ACTIVE' and (r.source_type_code is null or r.source_type_code=c.source_type_code) and (r.budget_category_id is null or r.budget_category_id=c.budget_category_id) and c.reporting_month between r.effective_from and coalesce(r.effective_to,'infinity'::date)
    where c.economic_event_type='ACTUAL_EXPENSE' and c.classification_status='RESOLVED' and c.budget_category_id is not null
  ), all_rows as (select * from canonical union all select * from analytical)
  select jsonb_build_object('rows',coalesce(jsonb_agg(to_jsonb(all_rows) order by reporting_month,source_type_code,source_record_id),'[]'::jsonb),
    'organization_actual_expense_total',coalesce(sum(amount) filter(where economic_event_type='ACTUAL_EXPENSE' and not analytical_only),0),'canonical_actual_expense_total',coalesce(sum(amount) filter(where economic_event_type='ACTUAL_EXPENSE' and not analytical_only),0),
    'resolved_actual_expense_total',coalesce(sum(amount) filter(where economic_event_type='ACTUAL_EXPENSE' and not analytical_only and classification_status='RESOLVED'),0),
    'intentionally_non_budgeted_actual_expense_total',coalesce(sum(amount) filter(where economic_event_type='ACTUAL_EXPENSE' and not analytical_only and classification_status='INTENTIONALLY_NON_BUDGETED'),0),
    'ambiguous_actual_expense_total',coalesce(sum(amount) filter(where economic_event_type='ACTUAL_EXPENSE' and not analytical_only and classification_status='AMBIGUOUS'),0),
    'unresolved_actual_expense_total',coalesce(sum(amount) filter(where economic_event_type='ACTUAL_EXPENSE' and not analytical_only and classification_status='UNRESOLVED'),0),
    'categorized_actual_expense_total',coalesce(sum(amount) filter(where economic_event_type='ACTUAL_EXPENSE' and not analytical_only and classification_status='RESOLVED' and budget_category_id is not null),0),
    'unclassified_actual_expense_total',coalesce(sum(amount) filter(where economic_event_type='ACTUAL_EXPENSE' and not analytical_only and classification_status in ('AMBIGUOUS','UNRESOLVED')),0),
    'payment_total',coalesce(sum(amount) filter(where economic_event_type='PAYMENT' and not analytical_only),0),'analytical_rule_42_total',coalesce(sum(amount) filter(where analytical_only),0),
    'canonical_row_count',count(*) filter(where not analytical_only),'resolved_row_count',count(*) filter(where not analytical_only and classification_status='RESOLVED'),'intentionally_non_budgeted_row_count',count(*) filter(where not analytical_only and classification_status='INTENTIONALLY_NON_BUDGETED'),'ambiguous_row_count',count(*) filter(where not analytical_only and classification_status='AMBIGUOUS'),'unresolved_row_count',count(*) filter(where not analytical_only and classification_status='UNRESOLVED'),'unclassified_row_count',count(*) filter(where not analytical_only and classification_status in ('AMBIGUOUS','UNRESOLVED')),
    'source_totals',coalesce((select jsonb_object_agg(source_type_code,total) from(select source_type_code,sum(amount) total from canonical where economic_event_type='ACTUAL_EXPENSE' group by source_type_code)s),'{}'::jsonb),
    'classification_buckets_reconcile',coalesce(sum(amount) filter(where economic_event_type='ACTUAL_EXPENSE' and not analytical_only),0)=coalesce(sum(amount) filter(where economic_event_type='ACTUAL_EXPENSE' and not analytical_only and classification_status in ('RESOLVED','INTENTIONALLY_NON_BUDGETED','AMBIGUOUS','UNRESOLVED')),0),
    'organization_total_includes_analytical',false,'bank_settlements_count_as_actual_expense',false,'rule_42_version',4,'rule_43_rate_ils_per_child',20) into result from all_rows;
  return result;
end $$;

create or replace function public.portal_mcp_budget_actuals(p_from_month date,p_to_month date)
returns jsonb language sql security definer set search_path=public,private,pg_temp as $$ select public.portal_mcp_budget_actuals_resolved_v1(p_from_month,p_to_month) $$;

revoke all on function public.portal_mcp_preview_department_expense_policies(jsonb,jsonb,text),public.portal_mcp_request_department_expense_policy_approval(uuid,text),public.portal_mcp_commit_department_expense_policies(uuid,uuid,integer),public.portal_mcp_get_department_expense_policy_batch(uuid),public.portal_mcp_budget_actuals_resolved_v1(date,date),public.portal_mcp_budget_actuals(date,date) from public,anon;
grant execute on function public.portal_mcp_preview_department_expense_policies(jsonb,jsonb,text),public.portal_mcp_request_department_expense_policy_approval(uuid,text),public.portal_mcp_commit_department_expense_policies(uuid,uuid,integer),public.portal_mcp_get_department_expense_policy_batch(uuid),public.portal_mcp_budget_actuals(date,date) to authenticated;
