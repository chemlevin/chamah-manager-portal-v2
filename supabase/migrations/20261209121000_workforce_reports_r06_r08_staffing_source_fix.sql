-- WORKFORCE_REPORTS_R06_R08
-- One read-only provider for R06/R07/R08.  It composes existing canonical
-- staffing, calendar, payroll, enrichment and budget sources; it does not
-- create attendance or infer it from payroll hours.

alter table public.daycare_monthly_operating_results
  add column if not exists holiday_hours numeric(10,2)
  check (holiday_hours is null or holiday_hours >= 0);

insert into public.report_registry_entries (
  registry_name, registry_version, report_id, report_number, hebrew_name,
  aliases, tool_name, fixed_parameters, supported_modes, mandatory_protocol,
  presentation_rules, interpretation_rules, authorization_policy, lifecycle_status
) values
('REPORT_REGISTRY','1.0.0','R06',6,'תקינה ושכר תמציתי',array['תקינה ושכר','workforce summary','staffing summary'],'get_workforce_reports','{"report_id":"R06"}','{"summary","audit"}',
 '{"month_range":"from_month and to_month are required month-start dates; multiple daycare_ids are supported.","default_mode":"summary","quality":"Expose missing, ambiguous and unreconciled source data; never infer attendance from payroll.","calculation":"Use portal_mcp_workforce_reports only; no client-side recalculation.","access":"Director authorization is required at registry route and provider execution."}',
 '["Summarize daycare/month standard hours, recognized hours, utilization, budget versus actual employer cost, hourly costs and quality."]',
 '["Total standard hours include work-standard and holiday-complement standard hours. ₪60 is a budget input only and never actual hourly cost."]',
 '{"current_roles":["DIRECTOR"],"default_decision":"DENY","server_side":true}', 'INACTIVE'),
('REPORT_REGISTRY','1.0.0','R07',7,'תקינה ושכר מפורט',array['תקינה ושכר מפורט','workforce detail','staffing detail'],'get_workforce_reports','{"report_id":"R07"}','{"summary","detailed","audit"}',
 '{"month_range":"from_month and to_month are required month-start dates; multiple daycare_ids are supported.","default_mode":"summary","quality":"Expose source lineage, data-quality status and reconciliation gaps.","calculation":"Use portal_mcp_workforce_reports only; no client-side recalculation.","access":"Director authorization is required at registry route and provider execution."}',
 '["Include classrooms, staffing, calendar, hours, costs and employee breakdown only in detailed/audit modes."]',
 '["Payroll hours are paid/source hours and are not verified attendance. Excluded absence categories remain explicit."]',
 '{"current_roles":["DIRECTOR"],"default_decision":"DENY","server_side":true}', 'INACTIVE'),
('REPORT_REGISTRY','1.0.0','R08',8,'דוח עובדת',array['עובדת','employee report','employee workforce report'],'get_workforce_reports','{"report_id":"R08"}','{"summary","detailed","audit"}',
 '{"month_range":"from_month and to_month are required month-start dates; employee_id is required.","default_mode":"summary","quality":"Exact components and source lineage take precedence over estimates; estimates carry explicit quality status.","calculation":"Use portal_mcp_workforce_reports only; no client-side recalculation.","access":"Director authorization is required at registry route and provider execution."}',
 '["Present employment terms, eligibility, hours, salary components, deductions, employer cost, hourly costs and period comparisons."]',
 '["Retroactive components and current-month adjusted cost are separate. Missing component evidence is not silently estimated."]',
 '{"current_roles":["DIRECTOR"],"default_decision":"DENY","server_side":true}', 'INACTIVE')
on conflict (registry_name, registry_version, report_id) do update set
  report_number=excluded.report_number, hebrew_name=excluded.hebrew_name, aliases=excluded.aliases,
  tool_name=excluded.tool_name, fixed_parameters=excluded.fixed_parameters, supported_modes=excluded.supported_modes,
  mandatory_protocol=excluded.mandatory_protocol, presentation_rules=excluded.presentation_rules,
  interpretation_rules=excluded.interpretation_rules, authorization_policy=excluded.authorization_policy,
  lifecycle_status=excluded.lifecycle_status;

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
  ), scoped_daycares as (
    select d.daycare_id,d.display_name daycare_name,d.allocation_unit_id
    from public.daycares d
    where d.lifecycle_status='ACTIVE' and (p_daycare_ids is null or d.daycare_id=any(p_daycare_ids))
  ), calendar as (
    select d.daycare_id,m.reporting_month,
      coalesce(r.regular_minutes,0)::numeric/60 calendar_work_hours,
      coalesce(r.holiday_hours,0)::numeric holiday_hours,
      case when r.monthly_operating_result_id is null then 'MISSING_CALENDAR' else r.calculation_status end quality
    from scoped_daycares d cross join months m
    left join public.school_year_months sm on sm.start_date=m.reporting_month
    left join lateral (
      select x.* from public.daycare_monthly_operating_results x
      where x.daycare_id=d.daycare_id and x.school_year_month_id=sm.school_year_month_id
      order by x.row_version desc,x.created_at desc limit 1
    ) r on true
  ), staffing as (
    select d.daycare_id,e.reporting_month,
      coalesce(max(dmsi.required_staff),sum(ceil(me.children_count/sr.children_per_staff)),0)::numeric caregiver_positions,
      coalesce(max(dmsi.operating_hours),max(sbp.monthly_hours_per_fte),0)::numeric monthly_hours_per_fte,
      coalesce(max(sbp.hourly_budget_cost),0)::numeric budget_hourly_cost
    from scoped_daycares d join public.daycare_school_years dsy on dsy.daycare_id=d.daycare_id
    join public.school_years sy on sy.school_year_id=dsy.school_year_id
    join months e on true
    join public.classrooms c on c.daycare_school_year_id=dsy.daycare_school_year_id
      and c.effective_from<=e.reporting_month and (c.effective_to is null or c.effective_to>=e.reporting_month)
    join public.monthly_enrollment me on me.classroom_id=c.classroom_id and me.reporting_month=e.reporting_month
    join public.age_groups ag on ag.age_group_id=me.age_group_id
    join public.staffing_rules sr on sr.school_year_id=sy.school_year_id and sr.standard_type='BASIC'
      and sr.age_group=ag.age_group_code and sr.lifecycle_status='ACTIVE'
    left join public.school_year_months sm on sm.school_year_id=sy.school_year_id and sm.start_date=e.reporting_month
    left join public.daycare_monthly_staffing_information dmsi on dmsi.daycare_id=d.daycare_id
      and dmsi.school_year_month_id=sm.school_year_month_id and dmsi.lifecycle_status='ACTIVE'
    left join public.staffing_budget_parameters sbp on sbp.school_year_id=sy.school_year_id
      and (sbp.effective_from_month_id is null or exists(select 1 from public.school_year_months ef where ef.school_year_month_id=sbp.effective_from_month_id and ef.start_date<=e.reporting_month))
      and (sbp.effective_to_month_id is null or exists(select 1 from public.school_year_months et where et.school_year_month_id=sbp.effective_to_month_id and et.start_date>=e.reporting_month))
      and sbp.lifecycle_status='ACTIVE'
    group by d.daycare_id,e.reporting_month
  ), payroll_base as (
    select pr.payroll_record_id,pr.payroll_month,coalesce(pr.employee_id,em.employee_id) employee_id,
      coalesce(pa.daycare_id,pr.actual_daycare_id,pr.daycare_id) daycare_id,
      coalesce(pa.allocated_hours,pr.actual_hours,pr.regular_hours,0)::numeric paid_hours,
      coalesce(pr.standard_hours,0)::numeric standard_hours,
      coalesce(pr.regular_hours,0)::numeric regular_hours,
      coalesce(pr.overtime_hours,0)+coalesce(pr.hours_125,0)+coalesce(pr.hours_150,0) overtime_hours,
      coalesce(pr.vacation_hours,0)::numeric vacation_hours,
      coalesce(pr.sick_hours,0)::numeric sick_hours,coalesce(pr.other_absence_hours,0)::numeric other_absence_hours,
      coalesce(pr.actual_net,0)::numeric actual_net,coalesce(pr.actual_gross,0)::numeric actual_gross,
      coalesce(pr.employer_cost,0)::numeric employer_cost,
      coalesce(pa.allocation_amount,pr.employer_cost,0)::numeric allocated_cost,
      pr.actual_status,pr.employee_match_status,pr.row_status,pr.source_payload
    from public.payroll_records pr
    left join public.employments em on em.employment_id=pr.employment_id
    left join public.payroll_allocations pa on pa.payroll_record_id=pr.payroll_record_id
    where pr.payroll_month between p_from_month and p_to_month
      and (p_employee_id is null or coalesce(pr.employee_id,em.employee_id)=p_employee_id)
      and (pr.row_kind='SPLIT' or not exists(select 1 from public.payroll_records child where child.parent_payroll_record_id=pr.payroll_record_id))
      and (p_daycare_ids is null or coalesce(pa.daycare_id,pr.actual_daycare_id,pr.daycare_id)=any(p_daycare_ids))
  ), payroll as (
    select coalesce(daycare_id,'00000000-0000-0000-0000-000000000000'::uuid) daycare_id,payroll_month reporting_month,
      sum(regular_hours) regular_hours,sum(overtime_hours) overtime_hours,sum(vacation_hours) vacation_hours,
      coalesce(sum(cm.reinforcement_hours),0)::numeric reinforcement_hours,coalesce(sum(cm.holiday_hours),0)::numeric holiday_hours,coalesce(sum(cm.war_hours),0)::numeric war_hours,coalesce(sum(cm.election_hours),0)::numeric election_hours,
      sum(sick_hours) sick_hours,sum(other_absence_hours) other_absence_hours,0::numeric outside_standard_hours,coalesce(sum(cm.retroactive_hours),0)::numeric retroactive_hours,
      sum(paid_hours) paid_hours,sum(allocated_cost) employer_cost,count(*) employee_rows,
      count(*) filter(where employee_match_status in ('MISSING','UNRESOLVED') or row_status in ('MISSING','ERROR')) unresolved_rows,
      coalesce(sum(cm.excluded_hours),0)::numeric excluded_hours,coalesce(sum(cm.retroactive_amount),0)::numeric retroactive_amount,coalesce(sum(cm.deductions),0)::numeric deductions
    from payroll_base b left join lateral (
      select
        coalesce(sum(c.quantity) filter(where lower(c.component_key) like '%reinforce%' or lower(c.component_label) like '%תגבור%'),0)::numeric reinforcement_hours,
        coalesce(sum(c.quantity) filter(where c.original_component->>'monthly_summary_bucket'='HOLIDAY' or lower(c.component_key) like '%holiday%' or lower(c.component_label) like '%חג%'),0)::numeric holiday_hours,
        coalesce(sum(c.quantity) filter(where lower(c.component_key) like '%war%' or lower(c.component_label) like '%מלחמה%'),0)::numeric war_hours,
        coalesce(sum(c.quantity) filter(where lower(c.component_key) like '%election%' or lower(c.component_label) like '%בחירות%'),0)::numeric election_hours,
        coalesce(sum(c.quantity) filter(where c.component_category='RETROACTIVE'),0)::numeric retroactive_hours,
        coalesce(sum(c.amount) filter(where c.component_category='RETROACTIVE'),0)::numeric retroactive_amount,
        coalesce(sum(c.amount) filter(where c.component_category='DEDUCTION'),0)::numeric deductions,
        coalesce(sum(c.quantity) filter(where lower(c.component_label) like '%נקיון%' or lower(c.component_label) like '%ניקיון%' or lower(c.component_label) like '%השתלמות%' or lower(c.component_label) like '%אבל%' or lower(c.component_label) like '%חודש קדם%' or lower(c.component_label) like '%שמחה%'),0)::numeric excluded_hours
      from public.payroll_enrichment_components c where c.payroll_record_id=b.payroll_record_id
    ) cm on true
    group by 1,2
  ), components as (
    select r.payroll_month,r.employee_id,r.daycare_id,
      coalesce(sum(c.quantity) filter(where c.component_category='PAID_HOURS'),0)::numeric component_hours,
      coalesce(sum(c.quantity) filter(where lower(c.component_key) like '%reinforce%' or lower(c.component_label) like '%תגבור%'),0)::numeric reinforcement_hours,
      coalesce(sum(c.quantity) filter(where c.original_component->>'monthly_summary_bucket'='HOLIDAY' or lower(c.component_key) like '%holiday%' or lower(c.component_label) like '%חג%'),0)::numeric holiday_hours,
      coalesce(sum(c.quantity) filter(where lower(c.component_key) like '%war%' or lower(c.component_label) like '%מלחמה%'),0)::numeric war_hours,
      coalesce(sum(c.quantity) filter(where lower(c.component_key) like '%election%' or lower(c.component_label) like '%בחירות%'),0)::numeric election_hours,
      coalesce(sum(c.quantity) filter(where c.component_category='RETROACTIVE'),0)::numeric retroactive_hours,
      coalesce(sum(c.amount) filter(where c.component_category='DEDUCTION'),0)::numeric deductions,
      coalesce(sum(c.amount) filter(where c.component_category='RETROACTIVE'),0)::numeric retroactive_amount,
      coalesce(sum(c.quantity) filter(where lower(c.component_label) like '%נקיון%' or lower(c.component_label) like '%ניקיון%' or lower(c.component_label) like '%השתלמות%' or lower(c.component_label) like '%אבל%' or lower(c.component_label) like '%חודש קדם%' or lower(c.component_label) like '%שמחה%'),0)::numeric excluded_hours,
      count(*) filter(where c.component_category in ('EARNING','DEDUCTION','EMPLOYER_CONTRIBUTION','RETROACTIVE')) component_count
    from payroll_base r join public.payroll_enrichment_components c on c.payroll_record_id=r.payroll_record_id
    group by r.payroll_month,r.employee_id,r.daycare_id
  ), detail as (
    select d.daycare_id,d.daycare_name,c.reporting_month,
      coalesce(s.caregiver_positions,0) caregiver_positions,
      coalesce(s.caregiver_positions*s.monthly_hours_per_fte,0) work_standard_hours,
      coalesce(s.caregiver_positions*c.holiday_hours,0) holiday_complement_standard_hours,
      coalesce(s.caregiver_positions*(s.monthly_hours_per_fte+c.holiday_hours),0) total_standard_hours,
      coalesce(p.regular_hours,0) regular_hours,coalesce(p.overtime_hours,0) overtime_hours,
      coalesce(p.vacation_hours,0) vacation_hours,coalesce(p.reinforcement_hours,0) reinforcement_hours,
      coalesce(p.holiday_hours,0) recognized_holiday_hours,coalesce(p.war_hours,0) war_hours,coalesce(p.election_hours,0) election_hours,
      coalesce(p.sick_hours,0) sick_hours,coalesce(p.other_absence_hours,0) other_absence_hours,
      coalesce(p.retroactive_hours,0) retroactive_hours,
      coalesce(p.regular_hours,0)+coalesce(p.overtime_hours,0)+coalesce(p.vacation_hours,0)+coalesce(p.reinforcement_hours,0)+coalesce(p.holiday_hours,0)+least(coalesce(p.war_hours,0)+coalesce(p.election_hours,0),greatest(coalesce(s.caregiver_positions*(coalesce(s.monthly_hours_per_fte,0)+coalesce(c.holiday_hours,0)),0)-(coalesce(p.regular_hours,0)+coalesce(p.vacation_hours,0)+coalesce(p.reinforcement_hours,0)+coalesce(p.holiday_hours,0)),0)) recognized_hours,
      coalesce(p.paid_hours,0) paid_hours,coalesce(p.employer_cost,0) actual_employer_cost,
      case when coalesce(p.paid_hours,0)>0 then round(p.employer_cost/p.paid_hours,2) end actual_cost_per_paid_hour,
      case when coalesce(p.regular_hours,0)+coalesce(p.overtime_hours,0)+coalesce(p.vacation_hours,0)+coalesce(p.reinforcement_hours,0)+coalesce(p.holiday_hours,0)>0 then round(p.employer_cost/nullif(coalesce(p.regular_hours,0)+coalesce(p.overtime_hours,0)+coalesce(p.vacation_hours,0)+coalesce(p.reinforcement_hours,0)+coalesce(p.holiday_hours,0),0),2) end actual_cost_per_recognized_hour,
      case when coalesce(p.regular_hours+p.overtime_hours+p.reinforcement_hours,0)>0 then round(p.employer_cost/(p.regular_hours+p.overtime_hours+p.reinforcement_hours),2) end actual_cost_per_work_hour,
      greatest((coalesce(p.regular_hours,0)+coalesce(p.overtime_hours,0)+coalesce(p.vacation_hours,0)+coalesce(p.reinforcement_hours,0)+coalesce(p.holiday_hours,0)+least(coalesce(p.war_hours,0)+coalesce(p.election_hours,0),greatest(coalesce(s.caregiver_positions*(coalesce(s.monthly_hours_per_fte,0)+coalesce(c.holiday_hours,0)),0)-(coalesce(p.regular_hours,0)+coalesce(p.vacation_hours,0)+coalesce(p.reinforcement_hours,0)+coalesce(p.holiday_hours,0)),0)))-coalesce(s.caregiver_positions*(coalesce(s.monthly_hours_per_fte,0)+coalesce(c.holiday_hours,0)),0),0) outside_standard_hours,
      round(coalesce(s.caregiver_positions,0)*(coalesce(s.monthly_hours_per_fte,0)+coalesce(c.holiday_hours,0))*coalesce(s.budget_hourly_cost,0),2) budget_employer_cost,
      c.quality calendar_quality,coalesce(p.unresolved_rows,0) unresolved_payroll_rows,
      case when c.calendar_work_hours=0 then 'MISSING_CALENDAR' when p.reporting_month is null then 'MISSING_PAYROLL' when p.unresolved_rows>0 then 'UNRESOLVED_PAYROLL' else 'OK' end quality_status
    from scoped_daycares d join calendar c on c.daycare_id=d.daycare_id
    left join staffing s on s.daycare_id=c.daycare_id and s.reporting_month=c.reporting_month
    left join payroll p on p.daycare_id=c.daycare_id and p.reporting_month=c.reporting_month
  ), employee_detail as (
    select e.employee_id,e.first_name,e.last_name,e.employee_code,x.employment_id,x.employment_start_date,x.employment_end_date,
      t.employee_pay_term_id,t.pay_type,t.base_pay,t.estimated_employment_percentage,t.caregiver_certificate_status,t.has_degree,t.is_class_manager,
      p.payroll_month,p.regular_hours,p.overtime_hours,p.vacation_hours,p.paid_hours,p.employer_cost,p.actual_net,p.actual_gross,
      coalesce(cm.component_hours,0) component_hours,coalesce(cm.reinforcement_hours,0) reinforcement_hours,coalesce(cm.holiday_hours,0) holiday_hours,
      coalesce(cm.war_hours,0) war_hours,coalesce(cm.election_hours,0) election_hours,coalesce(p.sick_hours,0) sick_hours,coalesce(p.other_absence_hours,0) other_absence_hours,
      coalesce(cm.excluded_hours,0) excluded_hours,coalesce(cm.retroactive_hours,0) retroactive_hours,coalesce(cm.deductions,0) deductions,coalesce(cm.retroactive_amount,0) retroactive_amount,
      case when coalesce(p.paid_hours,0)>0 then round(p.employer_cost/p.paid_hours,2) end actual_cost_per_paid_hour,
      case when coalesce(p.regular_hours+p.overtime_hours+p.vacation_hours,0)>0 then round(p.employer_cost/(p.regular_hours+p.overtime_hours+p.vacation_hours),2) end actual_cost_per_work_hour,
      round(coalesce(p.employer_cost,0)-coalesce(cm.retroactive_amount,0),2) adjusted_current_month_cost,
      case when cm.component_count>0 then 'EXACT_COMPONENTS' else 'NO_COMPONENT_EVIDENCE' end component_quality
    from public.employees e join public.employments x on x.employee_id=e.employee_id
    left join public.employee_pay_terms t on t.employee_id=e.employee_id and t.valid_from<=p_to_month and (t.valid_to is null or t.valid_to>=p_from_month)
    left join payroll_base p on p.employee_id=e.employee_id
    left join components cm on cm.employee_id=e.employee_id and cm.payroll_month=p.payroll_month and cm.daycare_id=p.daycare_id
    where p_employee_id is null or e.employee_id=p_employee_id
  ), canonical_actuals as (
    select public.portal_mcp_budget_actuals(p_from_month,p_to_month) data
  ), attribution as (
    select p_from_month payroll_month,
      round(
        (select coalesce(sum(pr.employer_cost),0)
         from public.payroll_records pr
         where pr.payroll_month between p_from_month and p_to_month
           and (pr.row_kind='SPLIT' or not exists(select 1 from public.payroll_records child where child.parent_payroll_record_id=pr.payroll_record_id)))
        -
        (select coalesce(sum((row_value->>'amount')::numeric),0)
         from canonical_actuals ca cross join lateral jsonb_array_elements(coalesce(ca.data->'rows','[]'::jsonb)) row_value
         where row_value->>'source_type_code'='PAYROLL'
           and coalesce((row_value->>'analytical_only')::boolean,false)=false),
        2) payroll_attribution_difference
  )
  select jsonb_build_object(
    'report_id',p_report_id,'period',jsonb_build_object('from_month',p_from_month,'to_month',p_to_month),
    'filters',jsonb_build_object('daycare_ids',p_daycare_ids,'employee_id',p_employee_id,'mode',p_mode),
    'summary',jsonb_build_object('daycare_months',coalesce((select jsonb_agg(to_jsonb(x) order by x.reporting_month,x.daycare_name) from detail x), '[]'::jsonb),
      'totals',jsonb_build_object('work_standard_hours',coalesce((select sum(work_standard_hours) from detail),0),'holiday_complement_standard_hours',coalesce((select sum(holiday_complement_standard_hours) from detail),0),'total_standard_hours',coalesce((select sum(total_standard_hours) from detail),0),'recognized_hours',coalesce((select sum(recognized_hours) from detail),0),'paid_hours',coalesce((select sum(paid_hours) from detail),0),'outside_standard_hours',coalesce((select sum(outside_standard_hours) from detail),0),'retroactive_hours',coalesce((select sum(retroactive_hours) from detail),0),'budget_employer_cost',coalesce((select sum(budget_employer_cost) from detail),0),'actual_employer_cost',coalesce((select sum(actual_employer_cost) from detail),0)),
      'utilization',case when coalesce((select sum(total_standard_hours) from detail),0)>0 then round((select sum(recognized_hours) from detail)/(select sum(total_standard_hours) from detail)*100,2) else null end,
      'quality',jsonb_build_object('calendar',coalesce((select jsonb_agg(distinct calendar_quality) from detail),'[]'::jsonb),'unresolved_payroll_rows',coalesce((select sum(unresolved_payroll_rows) from detail),0),'payroll_hours_are_verified_attendance',false,'budget_rate_is_actual_hourly_cost',false)),
    'detail',case when p_mode in ('detailed','audit') then jsonb_build_object('employee_breakdown',coalesce((select jsonb_agg(to_jsonb(y) order by y.payroll_month,y.last_name,y.first_name) from employee_detail y),'[]'::jsonb),'classrooms_and_staffing',coalesce((select jsonb_agg(to_jsonb(x) order by x.reporting_month,x.daycare_name) from detail x),'[]'::jsonb)) else '{}'::jsonb end,
    'reconciliation',jsonb_build_object('canonical_payroll_attribution','payroll_allocations with parent/split exclusion','payroll_attribution_difference_by_month',coalesce((select jsonb_agg(to_jsonb(a) order by a.payroll_month) from attribution a),'[]'::jsonb),'canonical_expenses','budget actual provider remains the canonical expense source','attendance_warning','Payroll hours are not verified attendance','retroactive_adjustment','Exact RETROACTIVE components are reported separately; adjusted current-month cost is shown per employee; no silent current-month restatement')
  ) into result;
  return result;
end $$;

revoke all on function public.portal_mcp_workforce_reports(text,date,date,uuid[],uuid,text) from public,anon;
grant execute on function public.portal_mcp_workforce_reports(text,date,date,uuid[],uuid,text) to authenticated;

comment on function public.portal_mcp_workforce_reports(text,date,date,uuid[],uuid,text) is
  'R06/R07/R08 shared canonical read-only workforce report provider; payroll hours are not attendance and budget rates are not actual hourly cost.';
