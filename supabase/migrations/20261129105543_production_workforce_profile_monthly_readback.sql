-- Additive read-only workforce profile contract. Employment state is derived
-- only from employment/leave evidence; absence of payroll is never treated as
-- evidence that employment ended.
create or replace function public.portal_mcp_employee_profile(p_employee_id uuid)
returns jsonb
language sql
stable
security definer
set search_path=public,private,pg_temp
as $$
with target as (
  select e.*
  from public.employees e
  where e.employee_id=p_employee_id
    and private.portal_is_authorized(auth.uid(),'OPERATIONS.READ')
), employee_employments as (
  select x.* from public.employments x join target e on e.employee_id=x.employee_id
), month_bounds as (
  select date_trunc('month',min(employment_start_date))::date first_month,
         greatest(date_trunc('month',current_date)::date,
                  date_trunc('month',coalesce(max(employment_end_date),current_date))::date) last_month
  from employee_employments
), months as (
  select gs::date reporting_month
  from month_bounds b
  cross join lateral generate_series(b.first_month,b.last_month,interval '1 month') gs
  where b.first_month is not null
), monthly_statuses as (
  select m.reporting_month,
    case
      when exists (
        select 1 from public.employee_leave_periods l join employee_employments x using(employment_id)
        where l.leave_type='MATERNITY' and l.starts_on < (m.reporting_month+interval '1 month')::date
          and coalesce(l.ends_on,'infinity'::date)>=m.reporting_month
      ) then 'MATERNITY_LEAVE'
      when exists (
        select 1 from public.employee_leave_periods l join employee_employments x using(employment_id)
        where l.leave_type='SICK_OR_ACCIDENT' and l.starts_on < (m.reporting_month+interval '1 month')::date
          and coalesce(l.ends_on,'infinity'::date)>=m.reporting_month
      ) then 'SICKNESS'
      when exists (
        select 1 from public.employee_leave_periods l join employee_employments x using(employment_id)
        where l.leave_type in ('UNPAID','OTHER') and l.starts_on < (m.reporting_month+interval '1 month')::date
          and coalesce(l.ends_on,'infinity'::date)>=m.reporting_month
      ) then 'ABSENCE'
      when exists (
        select 1 from employee_employments x
        where x.employment_start_date < (m.reporting_month+interval '1 month')::date
          and coalesce(x.employment_end_date,'infinity'::date)>=m.reporting_month
      ) then 'ACTIVE'
      when exists (select 1 from employee_employments x where x.employment_end_date<m.reporting_month)
        then 'INACTIVE'
      else 'UNCLASSIFIED'
    end status
  from months m
), monthly_allocations as (
  select p.payroll_month reporting_month,
         p.payroll_record_id,
         a.payroll_allocation_id,
         a.daycare_id,
         a.allocation_unit_id,
         a.role_id,
         a.allocated_hours hours,
         a.allocation_amount employer_cost,
         a.allocation_percent,
         a.row_version,
         p.import_batch_id,
         p.source_record_identifier
  from public.payroll_records p
  join employee_employments x on x.employment_id=p.employment_id
  join public.payroll_allocations a on a.payroll_record_id=p.payroll_record_id
)
select jsonb_build_object(
  'employee',to_jsonb(e),
  'employments',coalesce((select jsonb_agg(to_jsonb(x) order by x.employment_start_date) from employee_employments x),'[]'::jsonb),
  'assignments',coalesce((select jsonb_agg(to_jsonb(a) order by a.effective_from,a.assignment_id) from public.employee_assignments a join employee_employments x using(employment_id)),'[]'::jsonb),
  'pay_terms',coalesce((select jsonb_agg(to_jsonb(t) order by t.valid_from,t.employee_pay_term_id) from public.employee_pay_terms t where t.employee_id=e.employee_id),'[]'::jsonb),
  'certificates',coalesce((select jsonb_agg(to_jsonb(c) order by c.issued_on,c.employee_certificate_id) from public.employee_certificates c where c.employee_id=e.employee_id),'[]'::jsonb),
  'eligibility',coalesce((select jsonb_agg(to_jsonb(q) order by q.effective_from,q.employee_compensation_eligibility_id) from public.employee_compensation_eligibility q join employee_employments x using(employment_id)),'[]'::jsonb),
  'leave_periods',coalesce((select jsonb_agg(to_jsonb(l) order by l.starts_on,l.employee_leave_period_id) from public.employee_leave_periods l join employee_employments x using(employment_id)),'[]'::jsonb),
  'monthly_statuses',coalesce((select jsonb_agg(jsonb_build_object('reporting_month',reporting_month,'status',status) order by reporting_month) from monthly_statuses),'[]'::jsonb),
  'monthly_allocations',coalesce((select jsonb_agg(to_jsonb(a) order by reporting_month,payroll_record_id,payroll_allocation_id) from monthly_allocations a),'[]'::jsonb),
  'status_contract',jsonb_build_object(
    'values',jsonb_build_array('ACTIVE','INACTIVE','MATERNITY_LEAVE','SICKNESS','ABSENCE','UNCLASSIFIED'),
    'missing_payroll_implies_termination',false,
    'termination_evidence','employment_end_date'
  )
)
from target e;
$$;

revoke all on function public.portal_mcp_employee_profile(uuid) from public,anon;
grant execute on function public.portal_mcp_employee_profile(uuid) to authenticated;

comment on function public.portal_mcp_employee_profile(uuid) is
  'Canonical employee profile with historical roles, pay terms, certificates, leave, monthly status, and independent multi-daycare hours/employer-cost allocations. Missing payroll never implies termination.';
