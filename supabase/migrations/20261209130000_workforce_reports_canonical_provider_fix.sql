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
    select r.reporting_month,r.daycare_id,
      coalesce(nullif(r.parent_source_record_id,''),r.source_record_id)::uuid source_payroll_record_id,
      r.amount allocated_cost,r.classification_status,r.attribution_status,
      r.source_record_id,r.parent_source_record_id
    from canonical_actuals ca
    cross join lateral jsonb_to_recordset(coalesce(ca.data->'rows','[]'::jsonb)) r(
      reporting_month date,daycare_id uuid,amount numeric,source_type_code text,
      analytical_only boolean,classification_status text,attribution_status text,
      source_record_id text,parent_source_record_id text)
    where r.source_type_code='PAYROLL' and not coalesce(r.analytical_only,false)
      and r.reporting_month between p_from_month and p_to_month
      and (p_daycare_ids is null or r.daycare_id=any(p_daycare_ids))
  ), payroll_base as (
    select cp.reporting_month,cp.daycare_id,cp.source_payroll_record_id,
      coalesce(pr.employee_id,em.employee_id) employee_id,cp.allocated_cost,
      cp.classification_status,cp.attribution_status,
      coalesce(er.role_code,'ROLE-CAREGIVER') role_code,
      case when er.role_code is null then 'ROLE_FALLBACK_CAREGIVER' else 'CANONICAL_ROLE' end role_quality,
      coalesce(h.worked_hours,pr.regular_hours)::numeric regular_hours,
      coalesce(h.overtime_hours,coalesce(pr.overtime_hours,0)+coalesce(pr.hours_125,0)+coalesce(pr.hours_150,0))::numeric overtime_hours,
      coalesce(h.vacation_hours,pr.vacation_hours)::numeric vacation_hours,
      coalesce(h.holiday_hours,0)::numeric holiday_hours,coalesce(h.war_hours,0)::numeric war_hours,
      coalesce(h.election_hours,0)::numeric election_hours,coalesce(h.reinforcement_hours,0)::numeric reinforcement_hours,
      coalesce(h.sick_hours,pr.sick_hours)::numeric sick_hours,coalesce(pr.other_absence_hours,0)::numeric other_absence_hours,
      coalesce(h.paid_hours,coalesce(pr.actual_hours,pr.regular_hours))::numeric paid_hours,
      pr.actual_net,pr.actual_gross,pr.employer_cost,pr.employee_match_status,pr.row_status,
      coalesce(h.retroactive_hours,0)::numeric retroactive_hours,coalesce(h.excluded_hours,0)::numeric excluded_hours,
      coalesce(h.retroactive_amount,0)::numeric retroactive_amount,coalesce(h.deductions,0)::numeric deductions,
      (h.component_count>0) component_evidence
    from canonical_payroll cp
    left join public.payroll_records pr on pr.payroll_record_id=cp.source_payroll_record_id
    left join public.employments em on em.employment_id=pr.employment_id
    left join lateral (
      select x.role_code from public.employee_roles x
      where x.employment_id=pr.employment_id and x.is_primary
        and x.effective_from<=((cp.reporting_month+interval '1 month'-interval '1 day')::date)
        and (x.effective_to is null or x.effective_to>=cp.reporting_month)
      order by x.effective_from desc limit 1
    ) er on true
    left join lateral (
      select
        sum(c.quantity) filter(where c.original_component->>'monthly_summary_bucket'='WORKED') worked_hours,
        sum(c.quantity) filter(where c.original_component->>'monthly_summary_bucket'='OVERTIME') overtime_hours,
        sum(c.quantity) filter(where c.original_component->>'monthly_summary_bucket'='VACATION') vacation_hours,
        sum(c.quantity) filter(where c.original_component->>'monthly_summary_bucket'='HOLIDAY') holiday_hours,
        sum(c.quantity) filter(where c.original_component->>'monthly_summary_bucket'='SICKNESS') sick_hours,
        sum(c.quantity) filter(where c.original_component->>'monthly_summary_bucket'='WAR' or lower(c.component_key) like '%war%' or lower(c.component_label) like '%מלחמה%') war_hours,
        sum(c.quantity) filter(where c.original_component->>'monthly_summary_bucket'='ELECTION' or lower(c.component_key) like '%election%' or lower(c.component_label) like '%בחירות%') election_hours,
        sum(c.quantity) filter(where lower(c.component_key) like '%reinforce%' or lower(c.component_label) like '%תגבור%') reinforcement_hours,
        sum(c.quantity) filter(where coalesce((c.original_component->>'include_in_total_paid_hours')::boolean,false)) paid_hours,
        sum(c.quantity) filter(where c.component_category='RETROACTIVE') retroactive_hours,
        sum(c.quantity) filter(where lower(c.component_label) like '%נקיון%' or lower(c.component_label) like '%ניקיון%' or lower(c.component_label) like '%השתלמות%' or lower(c.component_label) like '%אבל%' or lower(c.component_label) like '%חודש קדם%' or lower(c.component_label) like '%שמחה%') excluded_hours,
        sum(c.amount) filter(where c.component_category='RETROACTIVE') retroactive_amount,
        sum(c.amount) filter(where c.component_category='DEDUCTION') deductions,
        count(*) filter(where c.component_category in ('PAID_HOURS','EARNING','DEDUCTION','EMPLOYER_CONTRIBUTION','RETROACTIVE')) component_count
      from public.payroll_enrichment_components c where c.payroll_record_id=pr.payroll_record_id
    ) h on true
    where p_employee_id is null or coalesce(pr.employee_id,em.employee_id)=p_employee_id
  ), payroll as (
    select daycare_id,reporting_month,
      sum(regular_hours) filter(where role_code='ROLE-CAREGIVER') regular_hours,sum(overtime_hours) filter(where role_code='ROLE-CAREGIVER') overtime_hours,sum(vacation_hours) filter(where role_code='ROLE-CAREGIVER') vacation_hours,
      sum(reinforcement_hours) filter(where role_code='ROLE-CAREGIVER') reinforcement_hours,sum(holiday_hours) filter(where role_code='ROLE-CAREGIVER') holiday_hours,sum(war_hours) filter(where role_code='ROLE-CAREGIVER') war_hours,sum(election_hours) filter(where role_code='ROLE-CAREGIVER') election_hours,
      sum(sick_hours) filter(where role_code='ROLE-CAREGIVER') sick_hours,sum(other_absence_hours) filter(where role_code='ROLE-CAREGIVER') other_absence_hours,sum(retroactive_hours) filter(where role_code='ROLE-CAREGIVER') retroactive_hours,
      sum(paid_hours) filter(where role_code='ROLE-CAREGIVER') paid_hours,sum(allocated_cost) filter(where role_code='ROLE-CAREGIVER') employer_cost,
      sum(allocated_cost) total_employer_cost,
      count(*) filter(where source_payroll_record_id is null or classification_status in ('UNRESOLVED','AMBIGUOUS') or employee_match_status in ('MISSING','UNRESOLVED')) unresolved_rows,
      sum(excluded_hours) filter(where role_code='ROLE-CAREGIVER') excluded_hours,sum(retroactive_amount) filter(where role_code='ROLE-CAREGIVER') retroactive_amount,sum(deductions) filter(where role_code='ROLE-CAREGIVER') deductions,
      sum(allocated_cost) filter(where role_code='ROLE-CAREGIVER') caregiver_employer_cost,
      sum(allocated_cost) filter(where role_code='ROLE-MANAGER') manager_employer_cost,
      sum(allocated_cost) filter(where role_code in ('ROLE-KITCHEN','ROLE-COOK')) cook_employer_cost,
      sum(allocated_cost) filter(where role_code not in ('ROLE-CAREGIVER','ROLE-MANAGER','ROLE-KITCHEN','ROLE-COOK')) other_role_employer_cost,
      sum(paid_hours) filter(where role_code='ROLE-CAREGIVER') caregiver_paid_hours,
      sum(paid_hours) filter(where role_code='ROLE-MANAGER') manager_paid_hours,
      sum(paid_hours) filter(where role_code in ('ROLE-KITCHEN','ROLE-COOK')) cook_paid_hours,
      sum(regular_hours) filter(where role_code='ROLE-MANAGER') manager_regular_hours,
      sum(regular_hours) filter(where role_code in ('ROLE-KITCHEN','ROLE-COOK')) cook_regular_hours,
      sum(sick_hours) filter(where role_code='ROLE-MANAGER') manager_sick_hours,
      sum(sick_hours) filter(where role_code in ('ROLE-KITCHEN','ROLE-COOK')) cook_sick_hours,
      count(*) filter(where role_quality='ROLE_FALLBACK_CAREGIVER') role_fallback_rows,
      bool_or(component_evidence) component_evidence
    from payroll_base group by daycare_id,reporting_month
  ), employee_profile as (
    select case when p_report_id='R08' then public.portal_mcp_employee_profile(p_employee_id) else '{}'::jsonb end data
  ), employee_monthly as (
    select m.* from employee_profile ep cross join lateral jsonb_to_recordset(coalesce(ep.data->'payroll_monthly_summary','[]'::jsonb)) m(
      payroll_month date,gross numeric,net numeric,employer_cost numeric,worked_hours numeric,overtime_hours numeric,
      vacation_hours numeric,sickness_hours numeric,holiday_hours numeric,total_paid_hours numeric,quantity_basis text,
      holiday_hours_evidenced boolean,actual_attendance_evidenced boolean)
  ), employee_components as (
    select (pm->>'payroll_month')::date payroll_month,
      sum((c->>'quantity')::numeric) filter(where c->>'monthly_summary_bucket'='WORKED') worked_hours,
      sum((c->>'quantity')::numeric) filter(where c->>'monthly_summary_bucket'='OVERTIME') overtime_hours,
      sum((c->>'quantity')::numeric) filter(where c->>'monthly_summary_bucket'='VACATION') vacation_hours,
      sum((c->>'quantity')::numeric) filter(where c->>'monthly_summary_bucket'='HOLIDAY') holiday_hours,
      sum((c->>'quantity')::numeric) filter(where c->>'monthly_summary_bucket'='SICKNESS') sickness_hours,
      sum((c->>'quantity')::numeric) filter(where lower(c->>'component_key') like '%reinforce%' or c->>'label' like '%תגבור%') reinforcement_hours,
      sum((c->>'quantity')::numeric) filter(where lower(c->>'component_key') like '%war%' or c->>'label' like '%מלחמה%') war_hours,
      sum((c->>'quantity')::numeric) filter(where lower(c->>'component_key') like '%election%' or c->>'label' like '%בחירות%') election_hours,
      sum((c->>'quantity')::numeric) filter(where c->>'monthly_summary_bucket'='RETROACTIVE' or c->>'category'='RETROACTIVE') retroactive_hours,
      sum((c->>'quantity')::numeric) filter(where lower(c->>'label') like '%נקיון%' or lower(c->>'label') like '%ניקיון%' or lower(c->>'label') like '%השתלמות%' or lower(c->>'label') like '%אבל%' or lower(c->>'label') like '%חודש קדם%' or lower(c->>'label') like '%שמחה%') excluded_hours,
      sum((c->>'amount')::numeric) filter(where c->>'category'='RETROACTIVE') retroactive_amount,
      sum((c->>'amount')::numeric) filter(where c->>'category'='DEDUCTION') deductions,
      count(*) filter(where c->>'category' in ('PAID_HOURS','EARNING','DEDUCTION','EMPLOYER_CONTRIBUTION','RETROACTIVE')) component_count
    from employee_profile ep
    cross join lateral jsonb_array_elements(coalesce(ep.data->'payroll_enrichment_by_month','[]'::jsonb)) pm
    cross join lateral jsonb_array_elements(coalesce(pm->'records','[]'::jsonb)) rec
    cross join lateral jsonb_array_elements(coalesce(rec->'enrichment'->'components','[]'::jsonb)) c
    group by 1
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
      case when p.reporting_month is null then null else case when p_report_id='R08' then 0 else least(p.war_hours+p.election_hours,greatest(coalesce(s.total_standard_hours,0)-(p.regular_hours+p.vacation_hours+p.reinforcement_hours+p.holiday_hours),0)) end end conditional_war_election_hours,
      case when p.reporting_month is null then null else p.sick_hours end sick_hours,
      case when p.reporting_month is null then null else p.other_absence_hours end other_absence_hours,
      case when p.reporting_month is null then null else p.retroactive_hours end retroactive_hours,
      case when p.reporting_month is null then null else p.regular_hours+p.overtime_hours+p.vacation_hours+p.reinforcement_hours+p.holiday_hours+
        case when p_report_id='R08' then 0 else least(p.war_hours+p.election_hours,greatest(coalesce(s.total_standard_hours,0)-(p.regular_hours+p.vacation_hours+p.reinforcement_hours+p.holiday_hours),0)) end end recognized_hours,
      case when p.reporting_month is null then null else p.paid_hours end paid_hours,
      case when p.reporting_month is null then null else p.employer_cost end actual_employer_cost,
      case when p.reporting_month is not null and p.paid_hours>0 then round(p.employer_cost/p.paid_hours,2) end actual_cost_per_paid_hour,
      case when p.reporting_month is not null and p.regular_hours+p.overtime_hours+p.reinforcement_hours>0 then round(p.employer_cost/(p.regular_hours+p.overtime_hours+p.reinforcement_hours),2) end actual_cost_per_work_hour,
      case when p.reporting_month is null then null else p.sick_hours+p.other_absence_hours+p.excluded_hours+
        greatest(p.war_hours+p.election_hours-(case when p_report_id='R08' then 0 else least(p.war_hours+p.election_hours,greatest(coalesce(s.total_standard_hours,0)-(p.regular_hours+p.vacation_hours+p.reinforcement_hours+p.holiday_hours),0)) end),0) end outside_standard_hours,
      case when p.reporting_month is null or p_report_id='R08' then null else (p.regular_hours+p.overtime_hours+p.vacation_hours+p.reinforcement_hours+p.holiday_hours+
        least(p.war_hours+p.election_hours,greatest(s.total_standard_hours-(p.regular_hours+p.vacation_hours+p.reinforcement_hours+p.holiday_hours),0)))-s.total_standard_hours end standard_variance_hours,
      case when p_report_id='R08' then null else s.budget_employer_cost end budget_employer_cost,
      p.caregiver_employer_cost,p.manager_employer_cost,p.cook_employer_cost,p.other_role_employer_cost,
      p.caregiver_paid_hours,p.manager_paid_hours,p.cook_paid_hours,p.manager_regular_hours,p.cook_regular_hours,p.manager_sick_hours,p.cook_sick_hours,p.role_fallback_rows,
      case when p.reporting_month is null then null else p.excluded_hours end excluded_hours,c.quality calendar_quality,
      case when p.reporting_month is null then null else p.unresolved_rows end unresolved_payroll_rows,
      case when c.quality='MISSING_CANONICAL_R02' then 'INCOMPLETE_CANONICAL_R02' when p.reporting_month is null then 'MISSING_PAYROLL' when p.unresolved_rows>0 then 'UNRESOLVED_PAYROLL' else 'OK' end quality_status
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
      coalesce(ed.deductions,ec.deductions,0) deductions,coalesce(ec.retroactive_amount,0) retroactive_amount,
      m.worked_hours+m.overtime_hours+coalesce(ec.reinforcement_hours,0) work_hours,
      m.worked_hours+m.overtime_hours+coalesce(m.vacation_hours,0)+coalesce(m.holiday_hours,0)+coalesce(ec.reinforcement_hours,0) recognized_hours,
      coalesce(ec.sickness_hours,0)+coalesce(ec.excluded_hours,0)+greatest(coalesce(ec.war_hours,0)+coalesce(ec.election_hours,0),0) outside_standard_hours,
      case when m.total_paid_hours>0 then round(m.employer_cost/m.total_paid_hours,2) end actual_cost_per_paid_hour,
      case when m.worked_hours+m.overtime_hours+coalesce(ec.reinforcement_hours,0)>0 then round(m.employer_cost/(m.worked_hours+m.overtime_hours+coalesce(ec.reinforcement_hours,0)),2) end actual_cost_per_work_hour,
      case when coalesce(ec.retroactive_amount,0)<>0 then round(ec.retroactive_amount,2)
        when coalesce(ec.retroactive_hours,0)>0 and m.total_paid_hours>0 then round(m.employer_cost/m.total_paid_hours*ec.retroactive_hours,2) end retroactive_cost_estimate,
      case when coalesce(ec.retroactive_amount,0)<>0 then 'EXACT_COMPONENT_AMOUNT'
        when coalesce(ec.retroactive_hours,0)>0 and m.total_paid_hours>0 then 'ESTIMATED_EMPLOYEE_COST_BASED'
        else 'NO_RETROACTIVE_COST_EVIDENCE' end retroactive_cost_quality,
      round(m.employer_cost-coalesce(nullif(ec.retroactive_amount,0),case when coalesce(ec.retroactive_hours,0)>0 and m.total_paid_hours>0 then m.employer_cost/m.total_paid_hours*ec.retroactive_hours else 0 end),2) adjusted_current_month_cost,
      case when coalesce(ec.component_count,0)>0 then 'EXACT_COMPONENTS' else 'NO_COMPONENT_EVIDENCE' end component_quality,
      m.quantity_basis,m.holiday_hours_evidenced,m.actual_attendance_evidenced
    from public.employees e join public.employments x on x.employee_id=e.employee_id
    left join public.employee_pay_terms t on t.employee_id=e.employee_id and t.valid_from<=p_to_month and (t.valid_to is null or t.valid_to>=p_from_month)
    join employee_monthly m on true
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
  ), employee_detail_raw as (
    select e.employee_id,e.first_name,e.last_name,e.employee_code,b.daycare_id,x.employment_id,x.employment_start_date,x.employment_end_date,
      t.employee_pay_term_id,t.pay_type,t.base_pay,t.estimated_employment_percentage,t.caregiver_certificate_status,t.has_degree,t.is_class_manager,
      b.reporting_month,b.regular_hours,b.overtime_hours,b.vacation_hours,b.holiday_hours,b.paid_hours,b.allocated_cost actual_employer_cost,
      sum(b.actual_net) actual_net,sum(b.actual_gross) actual_gross,b.reinforcement_hours,b.war_hours,b.election_hours,b.sick_hours,
      b.excluded_hours,b.retroactive_hours,b.deductions,b.retroactive_amount,
      b.regular_hours+b.overtime_hours+b.reinforcement_hours work_hours,
      b.regular_hours+b.overtime_hours+b.vacation_hours+b.holiday_hours+b.reinforcement_hours recognized_hours,
      b.sick_hours+b.excluded_hours+greatest(b.war_hours+b.election_hours,0) outside_standard_hours,
      case when b.paid_hours>0 then round(b.allocated_cost/b.paid_hours,2) end actual_cost_per_paid_hour,
      case when b.regular_hours+b.overtime_hours+b.reinforcement_hours>0 then round(b.allocated_cost/(b.regular_hours+b.overtime_hours+b.reinforcement_hours),2) end actual_cost_per_work_hour,
      case when coalesce(b.retroactive_amount,0)<>0 then round(b.retroactive_amount,2)
        when coalesce(b.retroactive_hours,0)>0 and b.paid_hours>0 then round(b.allocated_cost/b.paid_hours*b.retroactive_hours,2) end retroactive_cost_estimate,
      case when coalesce(b.retroactive_amount,0)<>0 then 'EXACT_COMPONENT_AMOUNT'
        when coalesce(b.retroactive_hours,0)>0 and b.paid_hours>0 then 'ESTIMATED_EMPLOYEE_COST_BASED'
        else 'NO_RETROACTIVE_COST_EVIDENCE' end retroactive_cost_quality,
      round(b.allocated_cost-coalesce(nullif(b.retroactive_amount,0),case when coalesce(b.retroactive_hours,0)>0 and b.paid_hours>0 then b.allocated_cost/b.paid_hours*b.retroactive_hours else 0 end),2) adjusted_current_month_cost,
      case when b.component_evidence then 'EXACT_COMPONENTS' else 'NO_COMPONENT_EVIDENCE' end component_quality,
      case when b.component_evidence then 'SOURCE_COMPONENTS' else 'CANONICAL_PAYROLL_COLUMNS' end quantity_basis,
      b.component_evidence holiday_hours_evidenced,false actual_attendance_evidenced
    from payroll_base b join public.employees e on e.employee_id=b.employee_id
    join public.employments x on x.employee_id=e.employee_id
    left join public.employee_pay_terms t on t.employee_id=e.employee_id and t.valid_from<=p_to_month and (t.valid_to is null or t.valid_to>=p_from_month)
    where p_report_id<>'R08'
    group by e.employee_id,e.first_name,e.last_name,e.employee_code,b.daycare_id,x.employment_id,x.employment_start_date,x.employment_end_date,
      t.employee_pay_term_id,t.pay_type,t.base_pay,t.estimated_employment_percentage,t.caregiver_certificate_status,t.has_degree,t.is_class_manager,
      b.reporting_month,b.regular_hours,b.overtime_hours,b.vacation_hours,b.holiday_hours,b.paid_hours,b.allocated_cost,b.reinforcement_hours,b.war_hours,b.election_hours,b.sick_hours,b.excluded_hours,b.retroactive_hours,b.deductions,b.retroactive_amount,b.component_evidence
  ), employee_detail as (
    select * from employee_detail_profile where p_report_id='R08'
    union all
    select * from employee_detail_raw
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
    'summary',jsonb_build_object('daycare_months',coalesce((select jsonb_agg(to_jsonb(x) order by x.reporting_month,x.daycare_name) from detail x),'[]'::jsonb),
      'totals',jsonb_build_object('work_standard_hours',case when p_report_id='R08' then null else coalesce((select sum(work_standard_hours) from detail),0) end,'holiday_complement_standard_hours',case when p_report_id='R08' then null else coalesce((select sum(holiday_complement_standard_hours) from detail),0) end,'total_standard_hours',case when p_report_id='R08' then null else coalesce((select sum(total_standard_hours) from detail),0) end,
        'recognized_hours',case when exists(select 1 from detail where quality_status='MISSING_PAYROLL') then null else coalesce((select sum(recognized_hours) from detail),0) end,
        'paid_hours',case when exists(select 1 from detail where quality_status='MISSING_PAYROLL') then null else coalesce((select sum(paid_hours) from detail),0) end,
        'outside_standard_hours',case when exists(select 1 from detail where quality_status='MISSING_PAYROLL') then null else coalesce((select sum(outside_standard_hours) from detail),0) end,
        'conditional_war_election_hours',case when exists(select 1 from detail where quality_status='MISSING_PAYROLL') then null else coalesce((select sum(conditional_war_election_hours) from detail),0) end,
        'retroactive_hours',case when exists(select 1 from detail where quality_status='MISSING_PAYROLL') then null else coalesce((select sum(retroactive_hours) from detail),0) end,
        'budget_employer_cost',case when p_report_id='R08' then null else coalesce((select sum(budget_employer_cost) from detail),0) end,
        'actual_employer_cost',case when exists(select 1 from detail where quality_status='MISSING_PAYROLL') then null else coalesce((select sum(actual_employer_cost) from detail),0) end,
        'caregiver_actual_employer_cost',case when exists(select 1 from detail where quality_status='MISSING_PAYROLL') then null else coalesce((select sum(caregiver_employer_cost) from detail),0) end,
        'manager_actual_employer_cost',case when exists(select 1 from detail where quality_status='MISSING_PAYROLL') then null else coalesce((select sum(manager_employer_cost) from detail),0) end,
        'cook_actual_employer_cost',case when exists(select 1 from detail where quality_status='MISSING_PAYROLL') then null else coalesce((select sum(cook_employer_cost) from detail),0) end),
      'utilization',case when exists(select 1 from detail where quality_status='MISSING_PAYROLL' or quality_status='INCOMPLETE_CANONICAL_R02') then null when coalesce((select sum(total_standard_hours) from detail),0)>0 then round((select sum(recognized_hours) from detail)/(select sum(total_standard_hours) from detail)*100,2) else null end,
      'quality',jsonb_build_object('calendar',coalesce((select jsonb_agg(distinct calendar_quality) from detail),'[]'::jsonb),'unresolved_payroll_rows',coalesce((select sum(unresolved_payroll_rows) from detail),0),'payroll_hours_are_verified_attendance',false,'budget_rate_is_actual_hourly_cost',false,'missing_payroll_is_null',true)),
    'detail',case when p_mode in ('detailed','audit') then jsonb_build_object(
      'employee_breakdown',case when p_report_id='R08' then coalesce((select jsonb_agg(to_jsonb(y) order by y.payroll_month) from employee_detail y),'[]'::jsonb) else coalesce((select jsonb_agg(to_jsonb(y) order by y.payroll_month,y.last_name,y.first_name) from employee_detail y),'[]'::jsonb) end,
      'classrooms_and_staffing',coalesce((select jsonb_agg(to_jsonb(x) order by x.reporting_month,x.daycare_name) from detail x),'[]'::jsonb),
      'classrooms',coalesce((select jsonb_agg(to_jsonb(x) order by x.reporting_month,x.daycare_name,x.classroom_name) from classroom_detail x),'[]'::jsonb),
      'operating_day_breakdown',coalesce((select jsonb_agg(jsonb_build_object('daycare_id',x.daycare_id,'reporting_month',x.reporting_month,'operating_days',x.operating_days,'long_operating_days',x.long_operating_days,'short_operating_days',x.short_operating_days,'total_scheduled_hours',x.total_scheduled_hours,'calendar_work_hours',x.calendar_work_hours,'holiday_hours',x.holiday_hours) order by x.reporting_month,x.daycare_name) from detail x),'[]'::jsonb),
      'payroll_components',coalesce((select jsonb_agg(jsonb_build_object('reporting_month',b.reporting_month,'daycare_id',b.daycare_id,'employee_id',b.employee_id,'source_payroll_record_id',b.source_payroll_record_id,'role_code',b.role_code,'role_quality',b.role_quality,'reinforcement_hours',b.reinforcement_hours,'holiday_hours',b.holiday_hours,'war_hours',b.war_hours,'election_hours',b.election_hours,'retroactive_hours',b.retroactive_hours,'excluded_hours',b.excluded_hours,'deductions',b.deductions,'component_evidence',b.component_evidence) order by b.reporting_month,b.daycare_id,b.employee_id) from payroll_base b),'[]'::jsonb)
    ) else '{}'::jsonb end,
    'reconciliation',jsonb_build_object('canonical_payroll_attribution','portal_mcp_budget_actuals resolved employee/month assignments','payroll_attribution_difference_by_month',coalesce((select jsonb_agg(to_jsonb(a) order by a.reporting_month) from attribution a),'[]'::jsonb),'canonical_expenses','portal_mcp_budget_actuals remains the canonical expense source','attendance_warning','Payroll hours are not verified attendance','retroactive_adjustment','Exact RETROACTIVE components are reported separately; adjusted current-month cost is shown per employee; no silent current-month restatement')
  ) into result;
  return result;
end $$;

revoke all on function public.portal_mcp_workforce_reports(text,date,date,uuid[],uuid,text) from public,anon;
grant execute on function public.portal_mcp_workforce_reports(text,date,date,uuid[],uuid,text) to authenticated;
