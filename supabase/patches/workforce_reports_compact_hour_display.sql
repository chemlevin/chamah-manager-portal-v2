-- Payroll hour evidence correction. Preserve every imported amount and quantity.
-- A nonzero quantity without a nonzero component amount is not direct payment evidence.
-- Repetition in a prior month is a review signal, not proof of historical origin.
-- Preserve raw payroll and assignments; use the same financial classification as R05.
-- Canonical provider fix for R06/R07/R08.
-- R02 owns staffing/calendar/budget; R05 owns resolved payroll attribution;
-- employee_profile owns employee monthly quantities and enrichment components.

create or replace function public.portal_mcp_workforce_reports(
  p_report_id text, p_from_month date, p_to_month date,
  p_daycare_ids uuid[] default null, p_employee_id uuid default null,
  p_mode text default 'summary'
) returns jsonb
language plpgsql stable security definer set search_path=public,private,pg_temp
as $$
declare result jsonb;
begin
  perform private.portal_require_action('OPERATIONS.READ');
  if p_report_id not in ('R06','R07','R08') or p_from_month is null or p_to_month is null
     or p_from_month<>date_trunc('month',p_from_month)::date
     or p_to_month<>date_trunc('month',p_to_month)::date or p_to_month<p_from_month
     or p_mode not in ('summary','detailed','audit')
     or (p_report_id='R08' and p_employee_id is null) then
    raise exception 'Invalid workforce report request' using errcode='22023';
  end if;

  with months as (
    select gs::date reporting_month from generate_series(p_from_month,p_to_month,interval '1 month') gs
  ), canonical_budget as (
    select public.portal_mcp_monthly_budget_report(p_from_month,p_to_month,null::uuid,'summary') data
  ), budget_daycare as (
    select b.reporting_month,b.daycare_code,b.daycare_name,b.allocation_unit_id,
      b.required_staff,b.operating_hours,b.holiday_hours,b.standard_hours,
      b.holiday_standard_hours,b.paid_standard_hours,b.total_payroll_budget,
      b.base_payroll_budget,b.holiday_payroll_budget,b.monthly_payroll_fte,
      b.realistic_staff_fte,b.realistic_staff_status,b.operating_days,b.total_scheduled_hours,b.revenue_complete
    from canonical_budget cb
    cross join lateral jsonb_to_recordset(coalesce(cb.data->'daycare_months','[]'::jsonb)) b(
      reporting_month date,daycare_code text,daycare_name text,allocation_unit_id uuid,
      required_staff numeric,operating_hours numeric,holiday_hours numeric,standard_hours numeric,
      holiday_standard_hours numeric,paid_standard_hours numeric,total_payroll_budget numeric,
      base_payroll_budget numeric,holiday_payroll_budget numeric,monthly_payroll_fte numeric,
      realistic_staff_fte numeric,realistic_staff_status text,operating_days numeric,total_scheduled_hours numeric,revenue_complete boolean)
  ), scoped_daycares as (
    select d.daycare_id,d.daycare_code,d.display_name daycare_name,d.allocation_unit_id
    from public.daycares d
    where d.lifecycle_status='ACTIVE'
      and (p_daycare_ids is null or d.daycare_id=any(p_daycare_ids))
      and (p_report_id<>'R08' or p_daycare_ids is not null or exists(
        select 1 from public.employee_assignments ea
        join public.employments ex on ex.employment_id=ea.employment_id
        where ex.employee_id=p_employee_id and ea.daycare_id=d.daycare_id
          and ea.effective_from<=(p_to_month+interval '1 month'-interval '1 day')::date
          and (ea.effective_to is null or ea.effective_to>=p_from_month)
      ))
  ), calendar as (
    select d.daycare_id,m.reporting_month,
      b.operating_hours calendar_work_hours,b.holiday_hours,b.operating_days,b.total_scheduled_hours,
      case when dmo.short_day_minutes is null or mwc.friday_hours_per_day is null or mwc.friday_hours_per_day=0 then null else round(dmo.short_day_minutes/(mwc.friday_hours_per_day*60),2) end short_operating_days,
      case when dmo.operating_days is null or dmo.short_day_minutes is null or mwc.friday_hours_per_day is null or mwc.friday_hours_per_day=0 then null else dmo.operating_days-round(dmo.short_day_minutes/(mwc.friday_hours_per_day*60),2) end long_operating_days,
      case when b.reporting_month is null then 'MISSING_CANONICAL_R02' else 'R02_CALCULATED' end quality
    from scoped_daycares d cross join months m
    left join budget_daycare b on b.daycare_code=d.daycare_code and b.reporting_month=m.reporting_month
    left join public.school_year_months sym on sym.start_date=m.reporting_month
    left join public.daycare_monthly_operating_results dmo on dmo.daycare_id=d.daycare_id and dmo.school_year_month_id=sym.school_year_month_id and dmo.calculation_status='CALCULATED'
    left join public.monthly_work_calendars mwc on mwc.school_year_month_id=sym.school_year_month_id
  ), staffing as (
    select d.daycare_id,b.reporting_month,
      b.required_staff caregiver_positions,b.standard_hours work_standard_hours,
      b.holiday_standard_hours holiday_complement_standard_hours,
      b.paid_standard_hours total_standard_hours,b.total_payroll_budget budget_employer_cost,
      b.monthly_payroll_fte,b.realistic_staff_fte,b.realistic_staff_status,b.operating_days,b.total_scheduled_hours
    from scoped_daycares d join budget_daycare b on b.daycare_code=d.daycare_code
  ), canonical_actuals as (
    select public.portal_mcp_budget_actuals(p_from_month,p_to_month) data
  ), canonical_payroll as (
    select r.reporting_month,r.daycare_id,r.allocation_unit_id,bc.budget_category_code,
      coalesce(nullif(r.parent_source_record_id,''),r.source_record_id)::uuid source_payroll_record_id,
      r.amount allocated_cost,r.classification_status,r.attribution_status,
      r.source_record_id,r.parent_source_record_id
    from canonical_actuals ca
    cross join lateral jsonb_to_recordset(coalesce(ca.data->'rows','[]'::jsonb)) r(
      reporting_month date,daycare_id uuid,amount numeric,source_type_code text,
      analytical_only boolean,classification_status text,attribution_status text,
      source_record_id text,parent_source_record_id text,allocation_unit_id uuid,budget_category_id uuid)
    left join public.budget_categories bc on bc.budget_category_id=r.budget_category_id
    where r.source_type_code='PAYROLL' and not coalesce(r.analytical_only,false)
      and r.reporting_month between p_from_month and p_to_month
      and (p_daycare_ids is null or r.daycare_id=any(p_daycare_ids))
  ), hour_component_evidence as materialized (
    select c.*,
      (c.source_report_type='HOURS' and coalesce((c.original_component->>'include_in_total_paid_hours')::boolean,false)) is_hour_component,
      (c.source_report_type='HOURS' and coalesce((c.original_component->>'include_in_total_paid_hours')::boolean,false)
        and coalesce(c.quantity,0)<>0 and coalesce(c.amount,0)=0) is_unverified_quantity,
      case when c.source_report_type='HOURS' and coalesce((c.original_component->>'include_in_total_paid_hours')::boolean,false)
        and coalesce(c.quantity,0)<>0 and coalesce(c.amount,0)=0 then exists(
          select 1 from public.payroll_enrichment_components prev
          where prev.employee_id=c.employee_id and prev.source_report_type=c.source_report_type
            and prev.component_key=c.component_key and prev.payroll_month=(c.payroll_month-interval '1 month')::date
            and prev.quantity=c.quantity) else false end repeated_unverified_quantity,
      case when c.source_report_type='HOURS' and coalesce((c.original_component->>'include_in_total_paid_hours')::boolean,false)
        and coalesce(c.quantity,0)<>0 and coalesce(c.amount,0)=0 then 0::numeric else c.quantity end evidenced_quantity
    from public.payroll_enrichment_components c
    where c.payroll_month between p_from_month and p_to_month
      and exists(select 1 from canonical_payroll cp where cp.source_payroll_record_id=c.payroll_record_id)
      and (p_employee_id is null or c.employee_id=p_employee_id)
  ), payroll_base_raw as (
    select cp.reporting_month,cp.daycare_id,cp.source_payroll_record_id,
      coalesce(pr.employee_id,em.employee_id) employee_id,cp.allocated_cost,
      cp.classification_status,cp.attribution_status,
      case when cp.budget_category_code='CAT-PAYROLL-STAFF' then 'ROLE-CAREGIVER'
           when cp.budget_category_code='CAT-PAYROLL-MANAGER' then 'ROLE-MANAGER'
           when cp.budget_category_code='CAT-PAYROLL-KITCHEN' then 'ROLE-KITCHEN'
           when cardinality(er.role_codes)=1 and er.role_codes[1]<>'ROLE-CAREGIVER' then er.role_codes[1]
           else 'ROLE-UNRESOLVED' end role_code,
      case when cp.budget_category_code in ('CAT-PAYROLL-STAFF','CAT-PAYROLL-MANAGER','CAT-PAYROLL-KITCHEN') then 'CANONICAL_FINANCIAL_CATEGORY'
           when cardinality(er.role_codes)=1 and er.role_codes[1]<>'ROLE-CAREGIVER' then 'EFFECTIVE_DATED_ROLE'
           else 'UNRESOLVED_ROLE' end role_quality,
      coalesce(h.reported_worked_hours,pr.regular_hours)::numeric reported_regular_quantity,
      h.worked_hours::numeric evidenced_regular_quantity,
      h.overtime_hours::numeric overtime_hours,
      h.vacation_hours::numeric vacation_hours,
      coalesce(h.holiday_hours,0)::numeric holiday_hours,coalesce(h.war_hours,0)::numeric war_hours,
      coalesce(h.election_hours,0)::numeric election_hours,coalesce(h.reinforcement_hours,0)::numeric reinforcement_hours,
      h.sick_hours::numeric sick_hours,0::numeric other_absence_hours,
      coalesce(h.reported_paid_hours,coalesce(pr.actual_hours,pr.regular_hours))::numeric reported_paid_quantity,
      h.paid_hours::numeric evidenced_paid_quantity,
      h.unverified_quantity,h.repeated_unverified_quantity,h.unverified_work_quantity,h.unverified_component_count,
      h.hour_evidence_breakdown,
      pr.actual_net,pr.actual_gross,pr.employer_cost,pr.employee_match_status,pr.row_status,
      coalesce(h.retroactive_hours,0)::numeric retroactive_hours,coalesce(h.excluded_hours,0)::numeric excluded_hours,
      coalesce(h.retroactive_amount,0)::numeric retroactive_amount,
      coalesce(nullif(pr.monthly_inputs->>'deductions','')::numeric,h.deductions) deductions,
      h.base_quantity reported_base_quantity,
      case when h.base_unit='PAYROLL_QUANTITY' and h.base_quantity between 1 and 3
          and trunc(h.base_quantity)=h.base_quantity and pr.actual_hours is null
          and upper(coalesce(pt.pay_type,'')) not in ('HOURLY','HOUR','PER_HOUR')
        then 'AMBIGUOUS_BASE_QUANTITY'
        when coalesce(h.hour_component_count,0)=0 or h.reported_worked_hours is null or h.reported_paid_hours is null
        then 'MISSING_HOUR_EVIDENCE'
        else 'REPORTED_PAYROLL_QUANTITY' end hours_quality,
      (h.component_count>0) component_evidence
    from canonical_payroll cp
    left join public.payroll_records pr on pr.payroll_record_id=cp.source_payroll_record_id
    left join public.employments em on em.employment_id=pr.employment_id
    left join lateral (
      with emps as (
        select distinct x.employment_id from public.employments x
        where x.employment_id=pr.employment_id or (pr.employment_id is null and x.employee_id=pr.employee_id)
      ), assignment_roles as (
        select distinct ro.role_code from emps e join public.employee_assignments a on a.employment_id=e.employment_id
        join public.roles ro on ro.role_id=a.role_id
        where a.allocation_unit_id=cp.allocation_unit_id
          and a.effective_from<=(cp.reporting_month+interval '1 month'-interval '1 day')::date
          and (a.effective_to is null or a.effective_to>=cp.reporting_month)
      ), primary_roles as (
        select distinct r.role_code from emps e join public.employee_roles r on r.employment_id=e.employment_id
        where r.is_primary and r.effective_from<=(cp.reporting_month+interval '1 month'-interval '1 day')::date
          and (r.effective_to is null or r.effective_to>=cp.reporting_month)
      )
      select coalesce((select array_agg(role_code) from assignment_roles),(select array_agg(role_code) from primary_roles)) role_codes
    ) er on true
    left join lateral (
      select t.pay_type from public.employee_pay_terms t
      where t.employee_id=coalesce(pr.employee_id,em.employee_id)
        and t.valid_from<=(cp.reporting_month+interval '1 month'-interval '1 day')::date
        and (t.valid_to is null or t.valid_to>=cp.reporting_month)
      order by (t.employee_pay_term_id=pr.employee_pay_term_id) desc nulls last,t.valid_from desc limit 1
    ) pt on true
    left join lateral (
      select
        max(c.quantity) filter(where c.source_report_type='HOURS' and c.component_key='hours_שכר_יסוד') base_quantity,
        max(c.unit) filter(where c.source_report_type='HOURS' and c.component_key='hours_שכר_יסוד') base_unit,
        sum(c.quantity) filter(where c.is_hour_component and c.original_component->>'monthly_summary_bucket'='WORKED') reported_worked_hours,
        sum(c.quantity) filter(where c.is_hour_component) reported_paid_hours,
        sum(c.evidenced_quantity) filter(where c.is_hour_component and c.original_component->>'monthly_summary_bucket'='WORKED') worked_hours,
        coalesce(sum(c.evidenced_quantity) filter(where c.is_hour_component and c.original_component->>'monthly_summary_bucket'='OVERTIME'),0) overtime_hours,
        coalesce(sum(c.evidenced_quantity) filter(where c.is_hour_component and c.original_component->>'monthly_summary_bucket'='VACATION'),0) vacation_hours,
        coalesce(sum(c.evidenced_quantity) filter(where c.is_hour_component and c.original_component->>'monthly_summary_bucket'='HOLIDAY'),0) holiday_hours,
        coalesce(sum(c.evidenced_quantity) filter(where c.is_hour_component and c.original_component->>'monthly_summary_bucket'='SICKNESS'),0) sick_hours,
        coalesce(sum(c.evidenced_quantity) filter(where c.is_hour_component and (c.original_component->>'monthly_summary_bucket'='WAR' or lower(c.component_key) like '%war%' or c.component_label like '%מלחמה%')),0) war_hours,
        coalesce(sum(c.evidenced_quantity) filter(where c.is_hour_component and (c.original_component->>'monthly_summary_bucket'='ELECTION' or lower(c.component_key) like '%election%' or c.component_label like '%בחירות%')),0) election_hours,
        coalesce(sum(c.evidenced_quantity) filter(where c.is_hour_component and c.original_component->>'monthly_summary_bucket' not in ('WORKED','OVERTIME','VACATION','HOLIDAY','SICKNESS') and (lower(c.component_key) like '%reinforce%' or c.component_label like '%תגבור%')),0) reinforcement_hours,
        sum(c.evidenced_quantity) filter(where c.is_hour_component) paid_hours,
        sum(c.quantity) filter(where c.source_report_type='HOURS' and c.component_category='RETROACTIVE') retroactive_hours,
        coalesce(sum(c.evidenced_quantity) filter(where c.is_hour_component and c.original_component->>'monthly_summary_bucket' not in ('WORKED','OVERTIME','VACATION','HOLIDAY','SICKNESS') and not (c.component_label ~ 'מלחמה|בחירות|תגבור')),0) excluded_hours,
        coalesce(sum(c.quantity) filter(where c.is_unverified_quantity),0) unverified_quantity,
        coalesce(sum(c.quantity) filter(where c.repeated_unverified_quantity),0) repeated_unverified_quantity,
        coalesce(sum(c.quantity) filter(where c.is_unverified_quantity and (c.original_component->>'monthly_summary_bucket' in ('WORKED','OVERTIME') or c.component_label like '%תגבור%')),0) unverified_work_quantity,
        count(*) filter(where c.is_unverified_quantity) unverified_component_count,
        count(*) filter(where c.is_hour_component) hour_component_count,
        coalesce(jsonb_agg(jsonb_build_object('component_key',c.component_key,'label',c.component_label,'quantity',c.quantity,'gross_component_amount',c.amount,
          'evidenced_quantity',c.evidenced_quantity,'quality',case when c.repeated_unverified_quantity then 'REPEATED_WITHOUT_AMOUNT'
            when c.is_unverified_quantity then 'QUANTITY_WITHOUT_AMOUNT' else 'DIRECT_COMPONENT_AMOUNT' end)
          order by c.component_key) filter(where c.is_hour_component and coalesce(c.quantity,0)<>0),'[]'::jsonb) hour_evidence_breakdown,
        sum(c.amount) filter(where c.component_category='RETROACTIVE') retroactive_amount,
        sum(c.amount) filter(where c.component_category='DEDUCTION') deductions,
        count(*) filter(where c.component_category in ('PAID_HOURS','EARNING','DEDUCTION','EMPLOYER_CONTRIBUTION','RETROACTIVE')) component_count
      from hour_component_evidence c where c.payroll_record_id=pr.payroll_record_id
    ) h on true
    where p_employee_id is null or coalesce(pr.employee_id,em.employee_id)=p_employee_id
  ), payroll_base as (
    select b.*,
      case when b.hours_quality='REPORTED_PAYROLL_QUANTITY' then b.evidenced_regular_quantity end regular_hours,
      case when b.hours_quality='REPORTED_PAYROLL_QUANTITY' then b.evidenced_paid_quantity end paid_hours
    from payroll_base_raw b
  ), employee_record_evidence as (
    select distinct on (source_payroll_record_id) * from payroll_base
    order by source_payroll_record_id,daycare_id nulls last
  ), employee_month_quality as (
    select reporting_month,employee_id,
      case when count(distinct role_code)=1 then min(role_code) else 'MULTI_ROLE' end role_code,
      case when bool_or(hours_quality='AMBIGUOUS_BASE_QUANTITY') then 'AMBIGUOUS_BASE_QUANTITY'
           when bool_or(hours_quality='MISSING_HOUR_EVIDENCE') then 'MISSING_HOUR_EVIDENCE'
           else 'REPORTED_PAYROLL_QUANTITY' end hours_quality,
      case when count(distinct reported_base_quantity)=1 then max(reported_base_quantity) end reported_base_quantity,
      sum(reported_paid_quantity) reported_paid_quantity,
      sum(unverified_quantity) unverified_quantity,sum(repeated_unverified_quantity) repeated_unverified_quantity,
      sum(unverified_work_quantity) unverified_work_quantity,sum(unverified_component_count) unverified_component_count,
      sum(regular_hours) regular_hours,sum(overtime_hours) overtime_hours,sum(vacation_hours) vacation_hours,
      sum(holiday_hours) holiday_hours,sum(sick_hours) sick_hours,sum(paid_hours) paid_hours,
      sum(reinforcement_hours) reinforcement_hours,sum(war_hours) war_hours,sum(election_hours) election_hours,
      sum(excluded_hours) excluded_hours,sum(retroactive_hours) retroactive_hours,sum(retroactive_amount) retroactive_amount,
      sum(deductions) deductions,count(*) filter(where component_evidence) component_count
    from employee_record_evidence group by reporting_month,employee_id
  ), payroll as (
    select daycare_id,reporting_month,
      case when count(*) filter(where role_code='ROLE-CAREGIVER' and hours_quality<>'REPORTED_PAYROLL_QUANTITY')>0 then null
           else sum(regular_hours) filter(where role_code='ROLE-CAREGIVER') end regular_hours,sum(overtime_hours) filter(where role_code='ROLE-CAREGIVER') overtime_hours,sum(vacation_hours) filter(where role_code='ROLE-CAREGIVER') vacation_hours,
      sum(reinforcement_hours) filter(where role_code='ROLE-CAREGIVER') reinforcement_hours,sum(holiday_hours) filter(where role_code='ROLE-CAREGIVER') holiday_hours,sum(war_hours) filter(where role_code='ROLE-CAREGIVER') war_hours,sum(election_hours) filter(where role_code='ROLE-CAREGIVER') election_hours,
      sum(sick_hours) filter(where role_code='ROLE-CAREGIVER') sick_hours,sum(other_absence_hours) filter(where role_code='ROLE-CAREGIVER') other_absence_hours,sum(retroactive_hours) filter(where role_code='ROLE-CAREGIVER') retroactive_hours,
      case when count(*) filter(where role_code='ROLE-CAREGIVER' and hours_quality<>'REPORTED_PAYROLL_QUANTITY')>0 then null else sum(paid_hours) filter(where role_code='ROLE-CAREGIVER') end paid_hours,sum(allocated_cost) filter(where role_code='ROLE-CAREGIVER') employer_cost,
      sum(allocated_cost) total_employer_cost,
      sum(reported_paid_quantity) filter(where role_code='ROLE-CAREGIVER') reported_paid_quantity,
      sum(unverified_quantity) filter(where role_code='ROLE-CAREGIVER') unverified_quantity,
      sum(repeated_unverified_quantity) filter(where role_code='ROLE-CAREGIVER') repeated_unverified_quantity,
      sum(unverified_work_quantity) filter(where role_code='ROLE-CAREGIVER') unverified_work_quantity,
      sum(unverified_component_count) filter(where role_code='ROLE-CAREGIVER') unverified_component_count,
      count(*) filter(where source_payroll_record_id is null or classification_status in ('UNRESOLVED','AMBIGUOUS') or employee_match_status in ('MISSING','UNRESOLVED') or role_code='ROLE-UNRESOLVED') unresolved_rows,
      sum(excluded_hours) filter(where role_code='ROLE-CAREGIVER') excluded_hours,sum(retroactive_amount) filter(where role_code='ROLE-CAREGIVER') retroactive_amount,sum(deductions) filter(where role_code='ROLE-CAREGIVER') deductions,
      sum(allocated_cost) filter(where role_code='ROLE-CAREGIVER') caregiver_employer_cost,
      sum(allocated_cost) filter(where role_code='ROLE-MANAGER') manager_employer_cost,
      sum(allocated_cost) filter(where role_code in ('ROLE-KITCHEN','ROLE-COOK')) cook_employer_cost,
      sum(allocated_cost) filter(where role_code not in ('ROLE-CAREGIVER','ROLE-MANAGER','ROLE-KITCHEN','ROLE-COOK')) other_role_employer_cost,
      case when count(*) filter(where role_code='ROLE-CAREGIVER' and hours_quality<>'REPORTED_PAYROLL_QUANTITY')>0 then null else sum(paid_hours) filter(where role_code='ROLE-CAREGIVER') end caregiver_paid_hours,
      sum(paid_hours) filter(where role_code='ROLE-MANAGER') manager_paid_hours,
      sum(paid_hours) filter(where role_code in ('ROLE-KITCHEN','ROLE-COOK')) cook_paid_hours,
      sum(regular_hours) filter(where role_code='ROLE-MANAGER') manager_regular_hours,
      sum(regular_hours) filter(where role_code in ('ROLE-KITCHEN','ROLE-COOK')) cook_regular_hours,
      sum(sick_hours) filter(where role_code='ROLE-MANAGER') manager_sick_hours,
      sum(sick_hours) filter(where role_code in ('ROLE-KITCHEN','ROLE-COOK')) cook_sick_hours,
      count(*) filter(where role_quality='UNRESOLVED_ROLE') role_fallback_rows,
      count(*) filter(where role_code='ROLE-CAREGIVER' and hours_quality<>'REPORTED_PAYROLL_QUANTITY') unknown_caregiver_hour_rows,
      bool_or(component_evidence) component_evidence
    from payroll_base group by daycare_id,reporting_month
  ), employee_profile as (
    select case when p_report_id='R08' then public.portal_mcp_employee_profile(p_employee_id) else '{}'::jsonb end data
  ), employee_monthly_raw as (
    select m.* from employee_profile ep cross join lateral jsonb_to_recordset(coalesce(ep.data->'payroll_monthly_summary','[]'::jsonb)) m(
      payroll_month date,gross numeric,net numeric,employer_cost numeric,worked_hours numeric,overtime_hours numeric,
      vacation_hours numeric,sickness_hours numeric,holiday_hours numeric,total_paid_hours numeric,quantity_basis text,
      holiday_hours_evidenced boolean,actual_attendance_evidenced boolean)
  ), employee_monthly as (
    select m.payroll_month,m.gross,m.net,m.employer_cost,
      case when coalesce(q.hours_quality,'MISSING_HOUR_EVIDENCE')='REPORTED_PAYROLL_QUANTITY' then q.regular_hours end worked_hours,
      q.overtime_hours,q.vacation_hours,q.sick_hours sickness_hours,q.holiday_hours,
      case when coalesce(q.hours_quality,'MISSING_HOUR_EVIDENCE')='REPORTED_PAYROLL_QUANTITY' then q.paid_hours end total_paid_hours,
      case when coalesce(q.hours_quality,'MISSING_HOUR_EVIDENCE')='REPORTED_PAYROLL_QUANTITY' then case when q.unverified_component_count>0 then 'PARTIAL_DIRECT_COMPONENT_EVIDENCE' else 'DIRECT_COMPONENT_EVIDENCE' end
           else coalesce(q.hours_quality,'MISSING_HOUR_EVIDENCE') end quantity_basis,
      q.reported_paid_quantity,q.unverified_quantity,q.repeated_unverified_quantity,q.unverified_work_quantity,q.unverified_component_count,
      (q.holiday_hours<>0) holiday_hours_evidenced,m.actual_attendance_evidenced
    from employee_monthly_raw m left join employee_month_quality q on q.employee_id=p_employee_id and q.reporting_month=m.payroll_month
  ), employee_components as (
    select reporting_month payroll_month,regular_hours worked_hours,overtime_hours,vacation_hours,holiday_hours,sick_hours sickness_hours,
      reinforcement_hours,war_hours,election_hours,retroactive_hours,excluded_hours,retroactive_amount,deductions,component_count
    from employee_month_quality where employee_id=p_employee_id
  ), employee_deductions as (
    select (pm->>'payroll_month')::date payroll_month,
      sum((rec->'monthly_inputs'->>'deductions')::numeric) deductions
    from employee_profile ep
    cross join lateral jsonb_array_elements(coalesce(ep.data->'payroll_records_by_month','[]'::jsonb)) pm
    cross join lateral jsonb_array_elements(coalesce(pm->'records','[]'::jsonb)) rec
    group by 1
  ), classroom_detail as (
    select d.daycare_id,d.daycare_name,m.reporting_month,c.classroom_id,c.display_name classroom_name,
      me.age_group_id,ag.age_group_code,me.children_count,
      s.caregiver_positions daycare_required_staff,s.work_standard_hours daycare_standard_hours,
      cal.operating_days,cal.long_operating_days,cal.short_operating_days,cal.total_scheduled_hours,cal.calendar_work_hours,cal.holiday_hours
    from scoped_daycares d join public.classrooms c on c.daycare_id=d.daycare_id
    cross join months m
    left join public.monthly_enrollment me on me.classroom_id=c.classroom_id and me.reporting_month=m.reporting_month
    left join public.age_groups ag on ag.age_group_id=me.age_group_id
    left join staffing s on s.daycare_id=d.daycare_id and s.reporting_month=m.reporting_month
    left join calendar cal on cal.daycare_id=d.daycare_id and cal.reporting_month=m.reporting_month
    where c.effective_from<=m.reporting_month and (c.effective_to is null or c.effective_to>=m.reporting_month)
  ), detail as (
    select d.daycare_id,d.daycare_name,c.reporting_month,
      case when p_report_id='R08' then null else s.caregiver_positions end caregiver_positions,
      case when p_report_id='R08' then null else s.work_standard_hours end work_standard_hours,
      case when p_report_id='R08' then null else s.holiday_complement_standard_hours end holiday_complement_standard_hours,
      case when p_report_id='R08' then null else s.total_standard_hours end total_standard_hours,
      c.operating_days,c.long_operating_days,c.short_operating_days,c.total_scheduled_hours,c.calendar_work_hours,c.holiday_hours,
      case when p.reporting_month is null then null else p.regular_hours end regular_hours,
      case when p.reporting_month is null then null else p.overtime_hours end overtime_hours,
      case when p.reporting_month is null then null else p.vacation_hours end vacation_hours,
      case when p.reporting_month is null then null else p.reinforcement_hours end reinforcement_hours,
      case when p.reporting_month is null then null else p.holiday_hours end recognized_holiday_hours,
      case when p.reporting_month is null then null else p.war_hours end war_hours,
      case when p.reporting_month is null then null else p.election_hours end election_hours,
      case when p.reporting_month is null then null else 0::numeric end conditional_war_election_hours,
      case when p.reporting_month is null then null else p.sick_hours end sick_hours,
      case when p.reporting_month is null then null else p.other_absence_hours end other_absence_hours,
      case when p.reporting_month is null then null else p.retroactive_hours end retroactive_hours,
      case when p.reporting_month is null then null else p.regular_hours+p.overtime_hours+p.vacation_hours+p.reinforcement_hours+p.holiday_hours end recognized_hours,
      case when p.reporting_month is null then null else p.paid_hours end paid_hours,
      p.reported_paid_quantity,p.unverified_quantity,p.repeated_unverified_quantity,p.unverified_work_quantity,p.unverified_component_count,
      case when p.paid_hours>0 then round(p.employer_cost/p.paid_hours,2) end cost_per_evidenced_paid_quantity,
      case when p.reporting_month is null then null else p.employer_cost end actual_employer_cost,
      case when p.reporting_month is not null and p.unverified_component_count=0 and p.paid_hours>0 then round(p.employer_cost/p.paid_hours,2) end actual_cost_per_paid_hour,
      case when p.reporting_month is not null and p.unverified_work_quantity=0 and p.regular_hours+p.overtime_hours+p.reinforcement_hours>0 then round(p.employer_cost/(p.regular_hours+p.overtime_hours+p.reinforcement_hours),2) end actual_cost_per_work_hour,
      case when p.reporting_month is null then null else p.paid_hours-(p.regular_hours+p.overtime_hours+p.vacation_hours+p.reinforcement_hours+p.holiday_hours) end outside_standard_hours,
      case when p.reporting_month is null or p_report_id='R08' then null else (p.regular_hours+p.overtime_hours+p.vacation_hours+p.reinforcement_hours+p.holiday_hours)-s.total_standard_hours end evidenced_standard_variance_hours,
      case when p.reporting_month is null or p_report_id='R08' or p.unverified_component_count>0 then null else (p.regular_hours+p.overtime_hours+p.vacation_hours+p.reinforcement_hours+p.holiday_hours)-s.total_standard_hours end standard_variance_hours,
      case when p_report_id='R08' then null else s.budget_employer_cost end budget_employer_cost,
      p.caregiver_employer_cost,p.manager_employer_cost,p.cook_employer_cost,p.other_role_employer_cost,
      p.caregiver_paid_hours,p.manager_paid_hours,p.cook_paid_hours,p.manager_regular_hours,p.cook_regular_hours,p.manager_sick_hours,p.cook_sick_hours,p.role_fallback_rows,
      case when p.reporting_month is null then null else p.excluded_hours end excluded_hours,c.quality calendar_quality,
      case when p.reporting_month is null then null else p.unresolved_rows end unresolved_payroll_rows,
      case when c.quality='MISSING_CANONICAL_R02' then 'INCOMPLETE_CANONICAL_R02' when p.reporting_month is null then 'MISSING_PAYROLL' when p.unresolved_rows>0 then 'UNRESOLVED_PAYROLL' when p.unknown_caregiver_hour_rows>0 then 'INCOMPLETE_HOUR_UNITS' when p.unverified_component_count>0 then 'PARTIAL_HOUR_EVIDENCE' else 'OK' end quality_status
    from scoped_daycares d join calendar c on c.daycare_id=d.daycare_id
    left join staffing s on s.daycare_id=c.daycare_id and s.reporting_month=c.reporting_month
    left join payroll p on p.daycare_id=c.daycare_id and p.reporting_month=c.reporting_month
  ), employee_detail_profile as (
    select e.employee_id,e.first_name,e.last_name,e.employee_code,assign.daycare_id,x.employment_id,x.employment_start_date,x.employment_end_date,
      t.employee_pay_term_id,t.pay_type,t.base_pay,t.estimated_employment_percentage,t.caregiver_certificate_status,t.has_degree,t.is_class_manager,
      m.payroll_month,m.worked_hours regular_hours,m.overtime_hours,m.vacation_hours,m.holiday_hours, m.total_paid_hours paid_hours,
      m.employer_cost,m.net actual_net,m.gross actual_gross,
      coalesce(ec.reinforcement_hours,0) reinforcement_hours,coalesce(ec.war_hours,0) war_hours,coalesce(ec.election_hours,0) election_hours,
      coalesce(ec.sickness_hours,0) sick_hours,coalesce(ec.excluded_hours,0) excluded_hours,coalesce(ec.retroactive_hours,0) retroactive_hours,
      coalesce(ed.deductions,ec.deductions) deductions,coalesce(ec.retroactive_amount,0) retroactive_amount,
      m.worked_hours+m.overtime_hours+coalesce(ec.reinforcement_hours,0) work_hours,
      m.worked_hours+m.overtime_hours+coalesce(m.vacation_hours,0)+coalesce(m.holiday_hours,0)+coalesce(ec.reinforcement_hours,0) recognized_hours,
      m.total_paid_hours-(m.worked_hours+m.overtime_hours+coalesce(m.vacation_hours,0)+coalesce(m.holiday_hours,0)+coalesce(ec.reinforcement_hours,0)) outside_standard_hours,
      case when m.unverified_component_count=0 and m.total_paid_hours>0 then round(m.employer_cost/m.total_paid_hours,2) end actual_cost_per_paid_hour,
      case when m.unverified_work_quantity=0 and m.worked_hours+m.overtime_hours+coalesce(ec.reinforcement_hours,0)>0 then round(m.employer_cost/(m.worked_hours+m.overtime_hours+coalesce(ec.reinforcement_hours,0)),2) end actual_cost_per_work_hour,
      case when coalesce(ec.retroactive_amount,0)<>0 then round(ec.retroactive_amount,2)
        when coalesce(ec.retroactive_hours,0)<>0 and m.unverified_component_count=0 and m.total_paid_hours+ec.retroactive_hours>0 then round(m.employer_cost/(m.total_paid_hours+ec.retroactive_hours)*ec.retroactive_hours,2) end retroactive_cost_estimate,
      case when coalesce(ec.retroactive_amount,0)<>0 then 'EXACT_COMPONENT_AMOUNT'
        when coalesce(ec.retroactive_hours,0)<>0 and m.unverified_component_count=0 and m.total_paid_hours+ec.retroactive_hours>0 then 'ESTIMATED_EMPLOYEE_COST_BASED'
        else 'NO_RETROACTIVE_COST_EVIDENCE' end retroactive_cost_quality,
      case when coalesce(ec.retroactive_hours,0)<>0 and coalesce(ec.retroactive_amount,0)=0 and (coalesce(m.unverified_component_count,1)>0 or coalesce(m.total_paid_hours+ec.retroactive_hours,0)<=0) then null else round(m.employer_cost-coalesce(nullif(ec.retroactive_amount,0),case when coalesce(ec.retroactive_hours,0)<>0 and m.unverified_component_count=0 and m.total_paid_hours+ec.retroactive_hours>0 then m.employer_cost/(m.total_paid_hours+ec.retroactive_hours)*ec.retroactive_hours else 0 end),2) end adjusted_current_month_cost,
      case when coalesce(ec.component_count,0)>0 then 'EXACT_COMPONENTS' else 'NO_COMPONENT_EVIDENCE' end component_quality,
      m.quantity_basis,m.holiday_hours_evidenced,m.actual_attendance_evidenced,
      m.reported_paid_quantity,m.unverified_quantity,m.repeated_unverified_quantity,m.unverified_work_quantity,m.unverified_component_count,
      case when m.total_paid_hours>0 then round(m.employer_cost/m.total_paid_hours,2) end cost_per_evidenced_paid_quantity
    from public.employees e join employee_monthly m on true
    left join lateral (
      select x.* from public.employments x where x.employee_id=e.employee_id
      order by exists(select 1 from public.payroll_records p where p.employment_id=x.employment_id and p.payroll_month=m.payroll_month) desc,
        (x.employment_start_date<=(m.payroll_month+interval '1 month'-interval '1 day')::date and (x.employment_end_date is null or x.employment_end_date>=m.payroll_month)) desc,
        x.employment_start_date desc,x.employment_id limit 1
    ) x on true
    left join lateral (
      select t.* from public.employee_pay_terms t where t.employee_id=e.employee_id
        and t.valid_from<=(m.payroll_month+interval '1 month'-interval '1 day')::date and (t.valid_to is null or t.valid_to>=m.payroll_month)
      order by t.valid_from desc,t.employee_pay_term_id limit 1
    ) t on true
    left join employee_components ec on ec.payroll_month=m.payroll_month
    left join employee_deductions ed on ed.payroll_month=m.payroll_month
    left join lateral (
      select (a->>'daycare_id')::uuid daycare_id
      from employee_profile ep cross join lateral jsonb_array_elements(coalesce(ep.data->'assignments','[]'::jsonb)) a
      where (a->>'effective_from')::date<=(m.payroll_month+interval '1 month'-interval '1 day')::date
        and ((a->>'effective_to') is null or (a->>'effective_to')::date>=m.payroll_month)
      order by coalesce((a->>'is_primary')::boolean,false) desc,(a->>'effective_from')::date desc
      limit 1
    ) assign on true
    where e.employee_id=p_employee_id and m.payroll_month between p_from_month and p_to_month
      and (p_daycare_ids is null or assign.daycare_id=any(p_daycare_ids))
  ), employee_detail_raw as (
    select e.employee_id,e.first_name,e.last_name,e.employee_code,b.daycare_id,x.employment_id,x.employment_start_date,x.employment_end_date,
      t.employee_pay_term_id,t.pay_type,t.base_pay,t.estimated_employment_percentage,t.caregiver_certificate_status,t.has_degree,t.is_class_manager,
      b.reporting_month,b.regular_hours,b.overtime_hours,b.vacation_hours,b.holiday_hours,b.paid_hours,b.allocated_cost actual_employer_cost,
      sum(b.actual_net) actual_net,sum(b.actual_gross) actual_gross,b.reinforcement_hours,b.war_hours,b.election_hours,b.sick_hours,
      b.excluded_hours,b.retroactive_hours,b.deductions,b.retroactive_amount,
      b.regular_hours+b.overtime_hours+b.reinforcement_hours work_hours,
      b.regular_hours+b.overtime_hours+b.vacation_hours+b.holiday_hours+b.reinforcement_hours recognized_hours,
      b.paid_hours-(b.regular_hours+b.overtime_hours+b.vacation_hours+b.holiday_hours+b.reinforcement_hours) outside_standard_hours,
      case when b.unverified_component_count=0 and b.paid_hours>0 then round(b.allocated_cost/b.paid_hours,2) end actual_cost_per_paid_hour,
      case when b.unverified_work_quantity=0 and b.regular_hours+b.overtime_hours+b.reinforcement_hours>0 then round(b.allocated_cost/(b.regular_hours+b.overtime_hours+b.reinforcement_hours),2) end actual_cost_per_work_hour,
      case when coalesce(b.retroactive_amount,0)<>0 then round(b.retroactive_amount,2)
        when coalesce(b.retroactive_hours,0)<>0 and b.unverified_component_count=0 and b.paid_hours+b.retroactive_hours>0 then round(b.allocated_cost/(b.paid_hours+b.retroactive_hours)*b.retroactive_hours,2) end retroactive_cost_estimate,
      case when coalesce(b.retroactive_amount,0)<>0 then 'EXACT_COMPONENT_AMOUNT'
        when coalesce(b.retroactive_hours,0)<>0 and b.unverified_component_count=0 and b.paid_hours+b.retroactive_hours>0 then 'ESTIMATED_EMPLOYEE_COST_BASED'
        else 'NO_RETROACTIVE_COST_EVIDENCE' end retroactive_cost_quality,
      case when coalesce(b.retroactive_hours,0)<>0 and coalesce(b.retroactive_amount,0)=0 and (coalesce(b.unverified_component_count,1)>0 or coalesce(b.paid_hours+b.retroactive_hours,0)<=0) then null else round(b.allocated_cost-coalesce(nullif(b.retroactive_amount,0),case when coalesce(b.retroactive_hours,0)<>0 and b.unverified_component_count=0 and b.paid_hours+b.retroactive_hours>0 then b.allocated_cost/(b.paid_hours+b.retroactive_hours)*b.retroactive_hours else 0 end),2) end adjusted_current_month_cost,
      case when b.component_evidence then 'EXACT_COMPONENTS' else 'NO_COMPONENT_EVIDENCE' end component_quality,
      case when b.unverified_component_count>0 then 'PARTIAL_DIRECT_COMPONENT_EVIDENCE' when b.component_evidence then 'DIRECT_COMPONENT_EVIDENCE' else 'NO_COMPONENT_EVIDENCE' end quantity_basis,
      (b.holiday_hours<>0) holiday_hours_evidenced,false actual_attendance_evidenced,
      b.reported_paid_quantity,b.unverified_quantity,b.repeated_unverified_quantity,b.unverified_work_quantity,b.unverified_component_count,
      case when b.paid_hours>0 then round(b.allocated_cost/b.paid_hours,2) end cost_per_evidenced_paid_quantity
    from payroll_base b join public.employees e on e.employee_id=b.employee_id
    join public.employments x on x.employee_id=e.employee_id
    left join public.employee_pay_terms t on t.employee_id=e.employee_id and t.valid_from<=p_to_month and (t.valid_to is null or t.valid_to>=p_from_month)
    where p_report_id<>'R08'
    group by e.employee_id,e.first_name,e.last_name,e.employee_code,b.daycare_id,x.employment_id,x.employment_start_date,x.employment_end_date,
      t.employee_pay_term_id,t.pay_type,t.base_pay,t.estimated_employment_percentage,t.caregiver_certificate_status,t.has_degree,t.is_class_manager,
      b.reporting_month,b.regular_hours,b.overtime_hours,b.vacation_hours,b.holiday_hours,b.paid_hours,b.allocated_cost,b.reinforcement_hours,b.war_hours,b.election_hours,b.sick_hours,b.excluded_hours,b.retroactive_hours,b.deductions,b.retroactive_amount,b.component_evidence,b.reported_paid_quantity,b.unverified_quantity,b.repeated_unverified_quantity,b.unverified_work_quantity,b.unverified_component_count
  ), employee_detail as (
    select * from employee_detail_profile where p_report_id='R08'
    union all
    select * from employee_detail_raw
  ), personal_rows as (
    select m.reporting_month,coalesce(e.daycare_id,ma.daycare_id) daycare_id,d.display_name daycare_name,
      q.role_code,q.hours_quality,q.reported_base_quantity,
      null::numeric caregiver_positions,null::numeric work_standard_hours,null::numeric holiday_complement_standard_hours,
      null::numeric total_standard_hours,null::numeric budget_employer_cost,null::numeric standard_variance_hours,
      c.operating_days,c.long_operating_days,c.short_operating_days,c.total_scheduled_hours,c.calendar_work_hours,c.holiday_hours,
      e.regular_hours,e.overtime_hours,e.vacation_hours,e.reinforcement_hours,e.holiday_hours recognized_holiday_hours,
      e.war_hours,e.election_hours,e.sick_hours,e.retroactive_hours,e.recognized_hours,e.outside_standard_hours,e.excluded_hours,e.paid_hours,
      e.employer_cost actual_employer_cost,e.actual_cost_per_paid_hour,e.actual_cost_per_work_hour,
      e.reported_paid_quantity,e.unverified_quantity,e.repeated_unverified_quantity,e.unverified_work_quantity,e.unverified_component_count,e.cost_per_evidenced_paid_quantity,
      e.adjusted_current_month_cost,e.retroactive_cost_estimate,e.retroactive_cost_quality,e.deductions,
      case when q.role_code='ROLE-CAREGIVER' then e.employer_cost end caregiver_employer_cost,
      case when q.role_code='ROLE-MANAGER' then e.employer_cost end manager_employer_cost,
      case when q.role_code in ('ROLE-KITCHEN','ROLE-COOK') then e.employer_cost end cook_employer_cost,
      case when q.role_code not in ('ROLE-CAREGIVER','ROLE-MANAGER','ROLE-KITCHEN','ROLE-COOK') then e.employer_cost end other_role_employer_cost,
      case when q.role_code='ROLE-CAREGIVER' then e.paid_hours end caregiver_paid_hours,
      case when q.role_code='ROLE-MANAGER' then e.paid_hours end manager_paid_hours,
      case when q.role_code in ('ROLE-KITCHEN','ROLE-COOK') then e.paid_hours end cook_paid_hours,
      case when e.payroll_month is null then 'MISSING_PAYROLL'
           when e.paid_hours is null or e.regular_hours is null then 'INCOMPLETE_HOUR_UNITS'
           when q.role_code is null or q.role_code='ROLE-UNRESOLVED' then 'UNRESOLVED_PAYROLL'
           when e.unverified_component_count>0 then 'PARTIAL_HOUR_EVIDENCE' else 'OK' end quality_status,
      c.quality calendar_quality
    from months m
    left join employee_detail_profile e on e.payroll_month=m.reporting_month
    left join employee_month_quality q on q.reporting_month=m.reporting_month and q.employee_id=p_employee_id
    left join lateral (
      select (a->>'daycare_id')::uuid daycare_id
      from employee_profile ep cross join lateral jsonb_array_elements(coalesce(ep.data->'assignments','[]'::jsonb)) a
      where (a->>'effective_from')::date<=(m.reporting_month+interval '1 month'-interval '1 day')::date
        and ((a->>'effective_to') is null or (a->>'effective_to')::date>=m.reporting_month)
      order by coalesce((a->>'is_primary')::boolean,false) desc,(a->>'effective_from')::date desc limit 1
    ) ma on true
    left join public.daycares d on d.daycare_id=coalesce(e.daycare_id,ma.daycare_id)
    left join calendar c on c.daycare_id=d.daycare_id and c.reporting_month=m.reporting_month
    where p_report_id='R08' and (p_daycare_ids is null or coalesce(e.daycare_id,ma.daycare_id)=any(p_daycare_ids))
  ), personal_summary as (
    select jsonb_build_object(
      'daycare_months',coalesce(jsonb_agg(to_jsonb(x) order by reporting_month),'[]'::jsonb),
      'totals',jsonb_build_object(
        'work_standard_hours',null,'holiday_complement_standard_hours',null,'total_standard_hours',null,'budget_employer_cost',null,
        'recognized_hours',case when count(*)>0 and count(recognized_hours)=count(*) then sum(recognized_hours) end,
        'paid_hours',case when count(*)>0 and count(paid_hours)=count(*) then sum(paid_hours) end,
        'reported_paid_quantity',case when count(*)>0 and count(reported_paid_quantity)=count(*) then sum(reported_paid_quantity) end,
        'unverified_quantity',case when count(*)>0 and count(unverified_quantity)=count(*) then sum(unverified_quantity) end,
        'repeated_unverified_quantity',case when count(*)>0 and count(repeated_unverified_quantity)=count(*) then sum(repeated_unverified_quantity) end,
        'outside_standard_hours',case when count(*)>0 and count(outside_standard_hours)=count(*) and count(paid_hours)=count(*) then sum(outside_standard_hours) end,
        'retroactive_hours',case when count(*)>0 and count(retroactive_hours)=count(*) then sum(retroactive_hours) end,
        'actual_employer_cost',case when count(*)>0 and count(actual_employer_cost)=count(*) then sum(actual_employer_cost) end,
        'adjusted_current_month_cost',case when count(*)>0 and count(adjusted_current_month_cost)=count(*) then sum(adjusted_current_month_cost) end,
        'deductions',case when count(*)>0 and count(deductions)=count(*) then sum(deductions) end,
        'caregiver_actual_employer_cost',case when count(*)>0 and count(actual_employer_cost)=count(*) then coalesce(sum(caregiver_employer_cost),0) end,
        'manager_actual_employer_cost',case when count(*)>0 and count(actual_employer_cost)=count(*) then coalesce(sum(manager_employer_cost),0) end,
        'cook_actual_employer_cost',case when count(*)>0 and count(actual_employer_cost)=count(*) then coalesce(sum(cook_employer_cost),0) end,
        'other_role_actual_employer_cost',case when count(*)>0 and count(actual_employer_cost)=count(*) then coalesce(sum(other_role_employer_cost),0) end),
      'utilization',null,'quality',jsonb_build_object(
        'unresolved_payroll_rows',count(*) filter(where quality_status='UNRESOLVED_PAYROLL'),
        'incomplete_hour_months',count(*) filter(where quality_status='INCOMPLETE_HOUR_UNITS'),
        'missing_payroll_months',count(*) filter(where quality_status='MISSING_PAYROLL'),'partial_hour_evidence_months',count(*) filter(where quality_status='PARTIAL_HOUR_EVIDENCE'),
        'payroll_hours_are_verified_attendance',false,'budget_rate_is_actual_hourly_cost',false,'missing_payroll_is_null',true)) data
    from personal_rows x
  ), attribution as (
    select m.reporting_month,
      case when not exists(select 1 from canonical_actuals ca cross join lateral jsonb_array_elements(coalesce(ca.data->'rows','[]'::jsonb)) x where x->>'source_type_code'='PAYROLL' and x->>'reporting_month'=m.reporting_month::text)
        then null else round(
          (select coalesce(sum(pr.employer_cost),0) from public.payroll_records pr where pr.payroll_month=m.reporting_month and exists(select 1 from canonical_payroll cp where cp.reporting_month=m.reporting_month and cp.source_payroll_record_id=pr.payroll_record_id and (p_daycare_ids is null or cp.daycare_id=any(p_daycare_ids))))
          -(select coalesce(sum(allocated_cost),0) from canonical_payroll cp where cp.reporting_month=m.reporting_month and (p_daycare_ids is null or cp.daycare_id=any(p_daycare_ids))),2) end payroll_attribution_difference
    from months m
  )
  select jsonb_build_object(
    'report_id',p_report_id,'period',jsonb_build_object('from_month',p_from_month,'to_month',p_to_month),
    'filters',jsonb_build_object('daycare_ids',p_daycare_ids,'employee_id',p_employee_id,'mode',p_mode),
    'summary',case when p_report_id='R08' then (select data from personal_summary) else jsonb_build_object('daycare_months',coalesce((select jsonb_agg(to_jsonb(x) order by x.reporting_month,x.daycare_name) from detail x),'[]'::jsonb),
      'totals',jsonb_build_object('work_standard_hours',case when p_report_id='R08' then null else coalesce((select sum(work_standard_hours) from detail),0) end,'holiday_complement_standard_hours',case when p_report_id='R08' then null else coalesce((select sum(holiday_complement_standard_hours) from detail),0) end,'total_standard_hours',case when p_report_id='R08' then null else coalesce((select sum(total_standard_hours) from detail),0) end,
        'recognized_hours',case when exists(select 1 from detail where quality_status in ('MISSING_PAYROLL','INCOMPLETE_HOUR_UNITS','UNRESOLVED_PAYROLL')) then null else coalesce((select sum(recognized_hours) from detail),0) end,
        'paid_hours',case when exists(select 1 from detail where quality_status in ('MISSING_PAYROLL','INCOMPLETE_HOUR_UNITS','UNRESOLVED_PAYROLL')) then null else coalesce((select sum(paid_hours) from detail),0) end,
        'reported_paid_quantity',case when exists(select 1 from detail where quality_status='MISSING_PAYROLL') then null else (select sum(reported_paid_quantity) from detail) end,
        'unverified_quantity',case when exists(select 1 from detail where quality_status='MISSING_PAYROLL') then null else (select sum(unverified_quantity) from detail) end,
        'repeated_unverified_quantity',case when exists(select 1 from detail where quality_status='MISSING_PAYROLL') then null else (select sum(repeated_unverified_quantity) from detail) end,
        'outside_standard_hours',case when exists(select 1 from detail where quality_status in ('MISSING_PAYROLL','INCOMPLETE_HOUR_UNITS','UNRESOLVED_PAYROLL')) then null else coalesce((select sum(outside_standard_hours) from detail),0) end,
        'conditional_war_election_hours',case when exists(select 1 from detail where quality_status in ('MISSING_PAYROLL','INCOMPLETE_HOUR_UNITS','UNRESOLVED_PAYROLL')) then null else coalesce((select sum(conditional_war_election_hours) from detail),0) end,
        'retroactive_hours',case when exists(select 1 from detail where quality_status='MISSING_PAYROLL') then null else coalesce((select sum(retroactive_hours) from detail),0) end,
        'budget_employer_cost',case when p_report_id='R08' then null else coalesce((select sum(budget_employer_cost) from detail),0) end,
        'actual_employer_cost',case when exists(select 1 from detail where quality_status='MISSING_PAYROLL') then null else coalesce((select sum(actual_employer_cost) from detail),0) end,
        'caregiver_actual_employer_cost',case when exists(select 1 from detail where quality_status='MISSING_PAYROLL') then null else coalesce((select sum(caregiver_employer_cost) from detail),0) end,
        'manager_actual_employer_cost',case when exists(select 1 from detail where quality_status='MISSING_PAYROLL') then null else coalesce((select sum(manager_employer_cost) from detail),0) end,
        'cook_actual_employer_cost',case when exists(select 1 from detail where quality_status='MISSING_PAYROLL') then null else coalesce((select sum(cook_employer_cost) from detail),0) end),
      'utilization',case when exists(select 1 from detail where quality_status in ('MISSING_PAYROLL','INCOMPLETE_CANONICAL_R02','INCOMPLETE_HOUR_UNITS','UNRESOLVED_PAYROLL','PARTIAL_HOUR_EVIDENCE')) then null when coalesce((select sum(total_standard_hours) from detail),0)>0 then round((select sum(recognized_hours) from detail)/(select sum(total_standard_hours) from detail)*100,2) else null end,
      'evidenced_utilization',case when exists(select 1 from detail where quality_status in ('MISSING_PAYROLL','INCOMPLETE_CANONICAL_R02','INCOMPLETE_HOUR_UNITS','UNRESOLVED_PAYROLL')) then null when (select sum(total_standard_hours) from detail)>0 then round((select sum(recognized_hours) from detail)/(select sum(total_standard_hours) from detail)*100,2) end,
      'quality',jsonb_build_object('partial_hour_evidence_months',(select count(*) from detail where quality_status='PARTIAL_HOUR_EVIDENCE'),'calendar',coalesce((select jsonb_agg(distinct calendar_quality) from detail),'[]'::jsonb),'unresolved_payroll_rows',coalesce((select sum(unresolved_payroll_rows) from detail),0),'payroll_hours_are_verified_attendance',false,'budget_rate_is_actual_hourly_cost',false,'missing_payroll_is_null',true)) end,
    'detail',case when p_mode in ('detailed','audit') then jsonb_build_object(
      'employee_breakdown',case when p_report_id='R08' then coalesce((select jsonb_agg(to_jsonb(y) order by y.payroll_month) from employee_detail y),'[]'::jsonb) else coalesce((select jsonb_agg(to_jsonb(y) order by y.payroll_month,y.last_name,y.first_name) from employee_detail y),'[]'::jsonb) end,
      'classrooms_and_staffing',case when p_report_id='R08' then coalesce((select jsonb_agg(to_jsonb(x) order by x.reporting_month) from personal_rows x),'[]'::jsonb) else coalesce((select jsonb_agg(to_jsonb(x) order by x.reporting_month,x.daycare_name) from detail x),'[]'::jsonb) end,
      'classrooms',case when p_report_id='R08' then '[]'::jsonb else coalesce((select jsonb_agg(to_jsonb(x) order by x.reporting_month,x.daycare_name,x.classroom_name) from classroom_detail x),'[]'::jsonb) end,
      'operating_day_breakdown',coalesce((select jsonb_agg(jsonb_build_object('daycare_id',x.daycare_id,'reporting_month',x.reporting_month,'operating_days',x.operating_days,'long_operating_days',x.long_operating_days,'short_operating_days',x.short_operating_days,'total_scheduled_hours',x.total_scheduled_hours,'calendar_work_hours',x.calendar_work_hours,'holiday_hours',x.holiday_hours) order by x.reporting_month,x.daycare_name) from detail x),'[]'::jsonb),
      'payroll_components',coalesce((select jsonb_agg(jsonb_build_object('reporting_month',b.reporting_month,'daycare_id',b.daycare_id,'employee_id',b.employee_id,'source_payroll_record_id',b.source_payroll_record_id,'role_code',b.role_code,'role_quality',b.role_quality,'hours_quality',b.hours_quality,'reported_base_quantity',b.reported_base_quantity,'reported_regular_quantity',b.reported_regular_quantity,'reported_paid_quantity',b.reported_paid_quantity,'unverified_quantity',b.unverified_quantity,'repeated_unverified_quantity',b.repeated_unverified_quantity,'unverified_component_count',b.unverified_component_count,'hour_evidence_breakdown',b.hour_evidence_breakdown,'reinforcement_hours',b.reinforcement_hours,'holiday_hours',b.holiday_hours,'war_hours',b.war_hours,'election_hours',b.election_hours,'retroactive_hours',b.retroactive_hours,'excluded_hours',b.excluded_hours,'deductions',b.deductions,'component_evidence',b.component_evidence) order by b.reporting_month,b.daycare_id,b.employee_id) from payroll_base b),'[]'::jsonb)
    ) else '{}'::jsonb end,
    'reconciliation',jsonb_build_object('canonical_payroll_attribution','portal_mcp_budget_actuals resolved employee/month assignments','payroll_attribution_difference_by_month',coalesce((select jsonb_agg(to_jsonb(a) order by a.reporting_month) from attribution a),'[]'::jsonb),'canonical_expenses','portal_mcp_budget_actuals remains the canonical expense source','attendance_warning','Payroll hours are not verified attendance','hour_evidence_contract','paid_hours and recognized_hours are direct-amount component quantity subtotals, not verified attendance or full paid time. Zero or missing component amounts with nonzero quantities are unverified, not necessarily unpaid; repeated quantities are a review signal. Do not infer event eligibility from spare staffing capacity. War/election stays outside standard until independently documented eligibility and period are available. Actual hourly rates are null if the denominator is incomplete.','hour_evidence_version','DIRECT_AMOUNT_V1','retroactive_adjustment','Exact RETROACTIVE components are reported separately; adjusted current-month cost is shown per employee; no silent current-month restatement')
  ) into result;
  -- Normal reports omit diagnostic quantity fields; audit retains the complete payload.
  -- Keep quality indicators and the evidence-only basis; do not change any calculations.
  if p_mode <> 'audit' then
    result := jsonb_set(result, '{summary,totals}',
      (result #> '{summary,totals}') - array['reported_paid_quantity','unverified_quantity','repeated_unverified_quantity']);
    result := jsonb_set(result, '{summary,daycare_months}',
      coalesce((select jsonb_agg(item - array['reported_paid_quantity','unverified_quantity','repeated_unverified_quantity','unverified_work_quantity','unverified_component_count','reported_base_quantity'] order by ord)
        from jsonb_array_elements(result #> '{summary,daycare_months}') with ordinality as a(item,ord)), '[]'::jsonb));
    if p_mode = 'detailed' then
      result := jsonb_set(result, '{detail,employee_breakdown}',
        coalesce((select jsonb_agg(item - array['reported_paid_quantity','unverified_quantity','repeated_unverified_quantity','unverified_work_quantity','unverified_component_count'] order by ord)
          from jsonb_array_elements(result #> '{detail,employee_breakdown}') with ordinality as a(item,ord)), '[]'::jsonb));
      result := jsonb_set(result, '{detail,classrooms_and_staffing}',
        coalesce((select jsonb_agg(item - array['reported_paid_quantity','unverified_quantity','repeated_unverified_quantity','unverified_work_quantity','unverified_component_count','reported_base_quantity'] order by ord)
          from jsonb_array_elements(result #> '{detail,classrooms_and_staffing}') with ordinality as a(item,ord)), '[]'::jsonb));
      result := jsonb_set(result, '{detail,payroll_components}',
        coalesce((select jsonb_agg(item - array['reported_paid_quantity','reported_regular_quantity','reported_base_quantity','unverified_quantity','repeated_unverified_quantity','unverified_component_count','hour_evidence_breakdown'] order by ord)
          from jsonb_array_elements(result #> '{detail,payroll_components}') with ordinality as a(item,ord)), '[]'::jsonb));
    end if;
    result := jsonb_set(result, '{reconciliation,hour_evidence_contract}', to_jsonb('Hour totals are based on components with explicit payment amounts. Where the basis is partial, final utilization and affected hourly rates remain unavailable. Detailed evidence is available in audit mode.'::text));
  end if;
  return result;
end $$;

revoke all on function public.portal_mcp_workforce_reports(text,date,date,uuid[],uuid,text) from public,anon;
grant execute on function public.portal_mcp_workforce_reports(text,date,date,uuid[],uuid,text) to authenticated;
