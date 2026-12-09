-- CHAMAH-MULTI-SOURCE-BUDGET-ACTUALS
-- Generic source registry, effective-dated employee allocations, canonical
-- supplemental facts, and read-only resolved actuals. Bank/payroll remain in
-- their canonical source tables and are projected here to avoid duplication.

create table public.budget_actual_source_types (
  source_type_code text primary key,
  display_name text not null,
  source_class text not null check (source_class in ('BANK','PAYROLL','DIRECTOR_ADJUSTMENT','BUSINESS_RULE','FUTURE')),
  counts_as_actual_expense boolean not null default true,
  counts_as_payment boolean not null default false,
  lifecycle_status text not null default 'ACTIVE' check (lifecycle_status in ('ACTIVE','INACTIVE','ARCHIVED')),
  configuration jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  row_version integer not null default 1 check (row_version > 0)
);

insert into public.budget_actual_source_types(source_type_code,display_name,source_class,counts_as_actual_expense,counts_as_payment,configuration) values
 ('BANK','Bank allocations','BANK',true,true,'{"canonical_table":"bank_allocations","identity":"bank_allocation_id"}'),
 ('PAYROLL','Payroll employer cost','PAYROLL',true,false,'{"canonical_table":"payroll_records","identity":"payroll_record_id"}'),
 ('DIRECTOR_ADJUSTMENT','Director-approved adjustment','DIRECTOR_ADJUSTMENT',true,false,'{"approval_required":true}'),
 ('BUSINESS_RULE','Governed business rule','BUSINESS_RULE',true,false,'{"approval_required":true}'),
 ('FUTURE','Future configured source','FUTURE',true,false,'{"approval_required":true}')
on conflict (source_type_code) do nothing;

create table public.employee_budget_category_allocations (
  employee_budget_allocation_id uuid primary key default gen_random_uuid(),
  employee_id uuid not null references public.employees(employee_id) on delete restrict,
  allocation_unit_id uuid not null references public.allocation_units(allocation_unit_id) on delete restrict,
  daycare_id uuid references public.daycares(daycare_id) on delete restrict,
  budget_category_id uuid not null references public.budget_categories(budget_category_id) on delete restrict,
  allocation_percent numeric(7,4) not null check (allocation_percent > 0 and allocation_percent <= 100),
  effective_from date not null check (effective_from=date_trunc('month',effective_from)::date),
  effective_to date check (effective_to is null or (effective_to=date_trunc('month',effective_to)::date and effective_to>=effective_from)),
  recurrence text not null default 'MONTHLY' check (recurrence='MONTHLY'),
  lifecycle_status text not null default 'ACTIVE' check (lifecycle_status in ('ACTIVE','INACTIVE','ARCHIVED')),
  source_provenance jsonb not null,
  approval_id uuid,
  notes text,
  created_at timestamptz not null default now(),
  created_by_user_id uuid,
  updated_at timestamptz not null default now(),
  updated_by_user_id uuid,
  row_version integer not null default 1 check (row_version > 0),
  unique(employee_id,allocation_unit_id,budget_category_id,effective_from)
);

create index employee_budget_allocations_employee_dates_idx on public.employee_budget_category_allocations(employee_id,effective_from,effective_to);
create index employee_budget_allocations_category_idx on public.employee_budget_category_allocations(budget_category_id);

create or replace function private.validate_employee_budget_category_allocation()
returns trigger language plpgsql security invoker set search_path=public,private,pg_temp as $$
declare peak numeric;
begin
  select coalesce(max(total_percent),0) into peak from (
    select sum(a.allocation_percent) total_percent
    from public.employee_budget_category_allocations a
    where a.employee_id=new.employee_id and a.lifecycle_status='ACTIVE'
      and a.employee_budget_allocation_id<>coalesce(new.employee_budget_allocation_id,'00000000-0000-0000-0000-000000000000'::uuid)
      and daterange(a.effective_from,coalesce(a.effective_to,'infinity'::date),'[]') && daterange(new.effective_from,coalesce(new.effective_to,'infinity'::date),'[]')
    group by greatest(a.effective_from,new.effective_from)
  ) x;
  if new.lifecycle_status='ACTIVE' and peak+new.allocation_percent>100 then
    raise exception 'Employee budget allocation exceeds 100 percent for an overlapping effective period' using errcode='23514';
  end if;
  return new;
end $$;

create trigger validate_employee_budget_category_allocation before insert or update on public.employee_budget_category_allocations
for each row execute function private.validate_employee_budget_category_allocation();

create table public.budget_actual_facts (
  budget_actual_fact_id uuid primary key default gen_random_uuid(),
  source_type_code text not null references public.budget_actual_source_types(source_type_code),
  source_record_id text not null,
  source_version text not null default '1',
  reporting_month date not null check (reporting_month=date_trunc('month',reporting_month)::date),
  allocation_unit_id uuid not null references public.allocation_units(allocation_unit_id) on delete restrict,
  daycare_id uuid references public.daycares(daycare_id) on delete restrict,
  budget_category_id uuid not null references public.budget_categories(budget_category_id) on delete restrict,
  economic_event_type text not null check (economic_event_type in ('ACTUAL_EXPENSE','PAYMENT')),
  amount numeric(14,2) not null check (amount>=0),
  lifecycle_status text not null default 'APPROVED' check (lifecycle_status in ('DRAFT','APPROVED','SUPERSEDED','ARCHIVED')),
  approval_id uuid,
  source_provenance jsonb not null,
  created_at timestamptz not null default now(),
  created_by_user_id uuid,
  updated_at timestamptz not null default now(),
  updated_by_user_id uuid,
  row_version integer not null default 1 check (row_version>0),
  unique(source_type_code,source_record_id,source_version,economic_event_type)
);

create index budget_actual_facts_month_unit_category_idx on public.budget_actual_facts(reporting_month,allocation_unit_id,budget_category_id);

-- Configures Rule 42 analytical reporting. It never creates an expense,
-- payment, bank movement, or internal transfer and therefore never changes
-- organization-wide totals.
create table public.budget_expense_reporting_rules (
  budget_expense_reporting_rule_id uuid primary key default gen_random_uuid(),
  source_type_code text references public.budget_actual_source_types(source_type_code),
  budget_category_id uuid references public.budget_categories(budget_category_id),
  owner_allocation_unit_id uuid not null references public.allocation_units(allocation_unit_id),
  target_allocation_unit_id uuid not null references public.allocation_units(allocation_unit_id),
  allocation_percent numeric(7,4) not null check (allocation_percent>0 and allocation_percent<=100),
  effective_from date not null,
  effective_to date,
  lifecycle_status text not null default 'ACTIVE' check (lifecycle_status in ('ACTIVE','INACTIVE','ARCHIVED')),
  rule_number integer not null default 42 check (rule_number=42),
  source_provenance jsonb not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  row_version integer not null default 1 check (row_version>0),
  check(effective_to is null or effective_to>=effective_from)
);

-- Resolve source rows exactly once. Explicit payroll allocations take
-- precedence; recurring employee rules are only used when no explicit rows
-- exist for the payroll record.
create or replace function public.portal_mcp_budget_actuals(p_from_month date,p_to_month date)
returns jsonb language plpgsql security definer set search_path=public,private,pg_temp as $$
declare result jsonb;
begin
  perform private.portal_require_action('OPERATIONAL.READ');
  if p_from_month is null or p_to_month is null or p_from_month<>date_trunc('month',p_from_month)::date or p_to_month<>date_trunc('month',p_to_month)::date or p_to_month<p_from_month then
    raise exception 'Invalid month range' using errcode='22023';
  end if;
  with bank_rows as (
    select 'BANK'::text source_type_code,ba.bank_allocation_id::text source_record_id,bt.bank_transaction_id::text parent_source_record_id,
      ba.budget_month reporting_month,ba.allocation_unit_id,ba.daycare_id,ba.budget_category_id,
      'ACTUAL_EXPENSE'::text economic_event_type,abs(ba.allocation_amount)::numeric amount,false analytical_only
    from public.bank_allocations ba join public.bank_transactions bt using(bank_transaction_id)
    join public.budget_categories c using(budget_category_id)
    where ba.budget_month between p_from_month and p_to_month and ba.movement_type='EXPENSE' and c.category_type='EXPENSE'
  ), explicit_payroll as (
    select 'PAYROLL'::text source_type_code,pa.payroll_allocation_id::text source_record_id,pr.payroll_record_id::text parent_source_record_id,
      pr.payroll_month reporting_month,pa.allocation_unit_id,pa.daycare_id,pa.budget_category_id,
      'ACTUAL_EXPENSE'::text economic_event_type,pa.allocation_amount::numeric amount,false analytical_only
    from public.payroll_allocations pa join public.payroll_records pr using(payroll_record_id)
    where pr.payroll_month between p_from_month and p_to_month and pa.budget_category_id is not null
  ), recurring_payroll as (
    select 'PAYROLL'::text source_type_code,(pr.payroll_record_id::text||':'||a.employee_budget_allocation_id::text) source_record_id,
      pr.payroll_record_id::text parent_source_record_id,pr.payroll_month reporting_month,a.allocation_unit_id,a.daycare_id,a.budget_category_id,
      'ACTUAL_EXPENSE'::text economic_event_type,round(pr.employer_cost*a.allocation_percent/100,2)::numeric amount,false analytical_only
    from public.payroll_records pr join public.employments e using(employment_id)
    join public.employee_budget_category_allocations a on a.employee_id=e.employee_id and a.lifecycle_status='ACTIVE'
      and pr.payroll_month between a.effective_from and coalesce(a.effective_to,'infinity'::date)
    where pr.payroll_month between p_from_month and p_to_month
      and not exists(select 1 from public.payroll_allocations pa where pa.payroll_record_id=pr.payroll_record_id)
  ), supplemental as (
    select f.source_type_code,f.budget_actual_fact_id::text source_record_id,f.source_record_id parent_source_record_id,
      f.reporting_month,f.allocation_unit_id,f.daycare_id,f.budget_category_id,f.economic_event_type,f.amount,false analytical_only
    from public.budget_actual_facts f join public.budget_actual_source_types s using(source_type_code)
    where f.reporting_month between p_from_month and p_to_month and f.lifecycle_status='APPROVED'
  ), canonical as (select * from bank_rows union all select * from explicit_payroll union all select * from recurring_payroll union all select * from supplemental),
  analytical as (
    select c.source_type_code,c.source_record_id||':RULE42:'||r.budget_expense_reporting_rule_id::text,c.parent_source_record_id,c.reporting_month,
      r.target_allocation_unit_id,null::uuid,c.budget_category_id,c.economic_event_type,round(c.amount*r.allocation_percent/100,2),true
    from canonical c join public.budget_expense_reporting_rules r on r.owner_allocation_unit_id=c.allocation_unit_id and r.lifecycle_status='ACTIVE'
      and (r.source_type_code is null or r.source_type_code=c.source_type_code)
      and (r.budget_category_id is null or r.budget_category_id=c.budget_category_id)
      and c.reporting_month between r.effective_from and coalesce(r.effective_to,'infinity'::date)
    where c.economic_event_type='ACTUAL_EXPENSE'
  ), all_rows as (select * from canonical union all select * from analytical)
  select jsonb_build_object(
    'rows',coalesce(jsonb_agg(to_jsonb(all_rows) order by reporting_month,source_type_code,source_record_id),'[]'::jsonb),
    'canonical_actual_expense_total',coalesce(sum(amount) filter(where economic_event_type='ACTUAL_EXPENSE' and not analytical_only),0),
    'payment_total',coalesce(sum(amount) filter(where economic_event_type='PAYMENT' and not analytical_only),0),
    'analytical_rule_42_total',coalesce(sum(amount) filter(where analytical_only),0),
    'organization_total_includes_analytical',false,
    'rule_42_version',4,'rule_43_rate_ils_per_child',20
  ) into result from all_rows;
  return result;
end $$;

-- Staging-only real-data preview for an employee allocation. No row is inserted.
create or replace function public.portal_mcp_preview_employee_budget_allocation(p_employee_id uuid,p_allocation_unit_id uuid,p_budget_category_id uuid,p_percent numeric,p_effective_from date,p_effective_to date default null)
returns jsonb language plpgsql security definer set search_path=public,private,pg_temp as $$
declare result jsonb;
begin
  perform private.portal_require_action('OPERATIONAL.READ');
  if p_percent<=0 or p_percent>100 or p_effective_from<>date_trunc('month',p_effective_from)::date or (p_effective_to is not null and (p_effective_to<p_effective_from or p_effective_to<>date_trunc('month',p_effective_to)::date)) then raise exception 'Invalid allocation preview'; end if;
  select jsonb_build_object('status','PREVIEW_ONLY','requires_director_approval',true,'employee_id',p_employee_id,'allocation_unit_id',p_allocation_unit_id,
    'budget_category_id',p_budget_category_id,'allocation_percent',p_percent,'effective_from',p_effective_from,'effective_to',p_effective_to,
    'monthly_impacts',coalesce(jsonb_agg(jsonb_build_object('payroll_record_id',pr.payroll_record_id,'reporting_month',pr.payroll_month,'employer_cost',pr.employer_cost,'actual_expense_amount',round(pr.employer_cost*p_percent/100,2)) order by pr.payroll_month) filter(where pr.payroll_record_id is not null),'[]'::jsonb),
    'canonical_rows_created',0,'payments_created',0)
  into result from public.payroll_records pr join public.employments e using(employment_id)
  where e.employee_id=p_employee_id and pr.payroll_month between p_effective_from and coalesce(p_effective_to,'infinity'::date);
  return result;
end $$;

-- Rule 43 v2 supersedes the legacy 12 ILS setting. Preserve the original value
-- in contract_notes while making the one active budget setting consistent.
update public.budget_rules
set parameter_1='20',updated_at=now(),row_version=row_version+1,
    contract_notes=case when jsonb_typeof(contract_notes)='object' then contract_notes else jsonb_build_object('legacy_contract_notes',contract_notes) end
      || jsonb_build_object('legacy_parameter_1','12','reconciled_to_rule_number',43,'reconciled_to_rule_version',2,'reconciled_at','2026-11-30')
where sheet_rule_id='BCS-009' and budget_category_id=(select budget_category_id from public.budget_categories where budget_category_code='CAT-ACCOUNTING')
  and calculation_method='PER_CHILD' and parameter_1='12' and lifecycle_status='ACTIVE';

alter table public.budget_actual_source_types enable row level security;
alter table public.employee_budget_category_allocations enable row level security;
alter table public.budget_actual_facts enable row level security;
alter table public.budget_expense_reporting_rules enable row level security;
revoke all on public.budget_actual_source_types,public.employee_budget_category_allocations,public.budget_actual_facts,public.budget_expense_reporting_rules from public,anon,authenticated;
revoke all on function public.portal_mcp_budget_actuals(date,date),public.portal_mcp_preview_employee_budget_allocation(uuid,uuid,uuid,numeric,date,date) from public,anon;
grant execute on function public.portal_mcp_budget_actuals(date,date),public.portal_mcp_preview_employee_budget_allocation(uuid,uuid,uuid,numeric,date,date) to authenticated;

create trigger budget_actual_source_types_updated before update on public.budget_actual_source_types for each row execute function public.set_updated_at();
create trigger employee_budget_category_allocations_updated before update on public.employee_budget_category_allocations for each row execute function public.set_updated_at();
create trigger budget_actual_facts_updated before update on public.budget_actual_facts for each row execute function public.set_updated_at();
create trigger budget_expense_reporting_rules_updated before update on public.budget_expense_reporting_rules for each row execute function public.set_updated_at();
