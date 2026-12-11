-- Public schema-only replay variant. Exact executed migration and private data remain in the protected Production migration history. Do not reapply to Production.
DO $patch$
DECLARE src text; p1 int; p2 int;
BEGIN
 SELECT pg_get_functiondef('private.portal_financial_forecast_engine_v1(date,date,date,uuid,text,text,text,jsonb,jsonb)'::regprocedure) INTO src;
 IF md5(src)<>'dd43b96318323fa985bf9f75fc3cf01d' THEN RAISE EXCEPTION 'Unexpected engine version'; END IF;
 p1:=strpos(src,'), lines_model AS MATERIALIZED (');p2:=strpos(src,'), tuition AS MATERIALIZED (');
 IF p1=0 OR p2<=p1 THEN RAISE EXCEPTION 'Expense CTE not found'; END IF;
 src:=substr(src,1,p1-1)||$model$), budget_plan_raw AS MATERIALIZED (
 SELECT p.*,private.portal_reporting_unit_v1(p.allocation_unit_id,p.reporting_month) report_unit,b.budget_category_code category_code,b.display_name category
 FROM private.portal_expense_budget_plan_v2(p_start,p_end,NULL) p
 JOIN public.budget_categories b USING(budget_category_id)
), budget_plan AS MATERIALIZED (
 SELECT p.*,CASE WHEN p.budget_status='CALCULATED' THEN p.budget_amount
 WHEN p.reporting_month>p_as_of AND p.budget_status='BLOCKED_MISSING_INPUT' THEN prior.budget_amount END plan_amount,
 CASE WHEN p.budget_status='CALCULATED' THEN p.annual_budget_amount
 WHEN p.reporting_month>p_as_of AND p.budget_status='BLOCKED_MISSING_INPUT' THEN prior.annual_budget_amount END plan_annual_amount,
 CASE WHEN p.budget_status='CALCULATED' THEN 'RULE_CALCULATED'
 WHEN p.reporting_month>p_as_of AND p.budget_status='BLOCKED_MISSING_INPUT' AND prior.budget_amount IS NOT NULL THEN 'LATEST_CALCULATED_BUDGET_REFERENCE'
 WHEN p.budget_status='NO_FIXED_BUDGET' THEN 'NO_FIXED_BUDGET' ELSE 'MISSING_BUDGET_INPUT' END forecast_basis
 FROM budget_plan_raw p LEFT JOIN LATERAL (
 SELECT h.budget_amount,h.annual_budget_amount FROM budget_plan_raw h
 WHERE h.allocation_unit_id=p.allocation_unit_id AND h.daycare_id IS NOT DISTINCT FROM p.daycare_id AND h.budget_category_id=p.budget_category_id AND h.report_group=p.report_group AND h.rule_numbers IS NOT DISTINCT FROM p.rule_numbers
 AND h.reporting_month<=p_as_of AND h.budget_status='CALCULATED' AND h.budget_amount IS NOT NULL
 ORDER BY h.reporting_month DESC LIMIT 1) prior ON true
 JOIN units u ON u.allocation_unit_id=p.report_unit
), plan_grouped AS (
 SELECT report_unit allocation_unit_id,category_code,max(category) category,reporting_month,
 CASE WHEN count(plan_amount)=count(*) THEN sum(plan_amount) END amount,
 bool_or(plan_annual_amount IS NOT NULL) annual_category,
 bool_or(forecast_basis='LATEST_CALCULATED_BUDGET_REFERENCE') uses_budget_reference,
 bool_or(forecast_basis='MISSING_BUDGET_INPUT') missing_input
 FROM budget_plan GROUP BY 1,2,4
), plan_year AS (
 SELECT allocation_unit_id,category_code,bool_or(annual_category) annual_category,
 sum(amount) year_budget,sum(amount) FILTER(WHERE reporting_month>p_as_of) future_budget,
 count(*) FILTER(WHERE amount IS NULL) unknown_months
 FROM plan_grouped GROUP BY 1,2
), hist_by_category AS (
 SELECT allocation_unit_id,category_code,max(category) category,sum(actual) actual_to_date,
 sum(budget) budget_to_date,sum(payroll) payroll_to_date,
 bool_or(line_group='CASHFLOW_ONLY') cashflow_only FROM hist_lines GROUP BY 1,2
), payroll_model AS (
 SELECT h.allocation_unit_id,h.category_code,h.category,
 round(h.payroll_to_date/(select elapsed from settings),2) monthly_payroll
 FROM hist_by_category h JOIN units u USING(allocation_unit_id)
 WHERE h.payroll_to_date<>0 AND u.unit_type<>'DEVELOPMENT' AND NOT coalesce(h.cashflow_only,false)
), plan_future AS MATERIALIZED (
 SELECT p.allocation_unit_id,p.category_code,p.category,p.reporting_month,p.amount,
 p.uses_budget_reference,p.missing_input,CASE WHEN coalesce(h.cashflow_only,false) THEN NULL
 WHEN p.amount IS NULL THEN NULL
 WHEN y.annual_category AND y.unknown_months=0 AND y.future_budget>0 THEN
 greatest(0,y.year_budget-coalesce(h.actual_to_date,0))*p.amount/y.future_budget
 ELSE p.amount END projected_amount,
 CASE WHEN p.amount IS NULL OR coalesce(h.cashflow_only,false) THEN NULL
 WHEN p.category_code LIKE 'CAT-PAYROLL-%' THEN 'BUDGET_PAYROLL_NO_ACTUAL_REFERENCE'
 WHEN p.uses_budget_reference THEN 'LATEST_CALCULATED_BUDGET_REFERENCE' ELSE 'RULE_CALCULATED' END expense_basis
 FROM plan_grouped p JOIN plan_year y USING(allocation_unit_id,category_code)
 LEFT JOIN hist_by_category h USING(allocation_unit_id,category_code)
 WHERE p.reporting_month>p_as_of
 AND NOT EXISTS(SELECT 1 FROM payroll_model s WHERE s.allocation_unit_id=p.allocation_unit_id AND s.category_code IS NOT DISTINCT FROM p.category_code)
 UNION ALL
 SELECT s.allocation_unit_id,s.category_code,s.category,m.mo::date,p.amount,false,false,s.monthly_payroll,'PAYROLL_HISTORICAL_AVERAGE'
 FROM payroll_model s CROSS JOIN LATERAL generate_series((select next_month from settings),p_end,interval '1 month') m(mo)
 LEFT JOIN plan_grouped p ON p.allocation_unit_id=s.allocation_unit_id AND p.category_code IS NOT DISTINCT FROM s.category_code AND p.reporting_month=m.mo::date
), lines_model AS MATERIALIZED (
 SELECT coalesce(h.allocation_unit_id,f.allocation_unit_id) allocation_unit_id,u.unit_type,
 coalesce(h.category,f.category) category,coalesce(h.category_code,f.category_code) category_code,
 coalesce(h.actual_to_date,0) actual_to_date,h.budget_to_date,
 f.future_budget_known,f.projected_future_expense,
 CASE WHEN f.expense_basis='PAYROLL_HISTORICAL_AVERAGE' THEN f.expense_basis
 WHEN f.projected_future_expense IS NULL THEN 'ACTUAL_ONLY_NO_CALCULATED_FUTURE_BUDGET'
 WHEN f.missing_input THEN 'PARTIAL_BUDGET'
 WHEN f.uses_budget_reference THEN 'BUDGET_RULE_WITH_LATEST_BUDGET_REFERENCE'
 ELSE 'BUDGET_RULE' END forecast_basis
 FROM hist_by_category h FULL JOIN (
 SELECT allocation_unit_id,category_code,max(category) category,sum(amount) future_budget_known,
 round(sum(projected_amount),2) projected_future_expense,bool_or(uses_budget_reference) uses_budget_reference,bool_or(missing_input) missing_input,
 max(expense_basis) expense_basis
 FROM plan_future GROUP BY 1,2) f
 ON h.allocation_unit_id=f.allocation_unit_id AND h.category_code=f.category_code
 JOIN units u ON u.allocation_unit_id=coalesce(h.allocation_unit_id,f.allocation_unit_id)
), expense_model AS (
 SELECT allocation_unit_id,reporting_month,round(sum(projected_amount),2) modeled_expense,
 round(coalesce(sum(projected_amount) FILTER(WHERE expense_basis='PAYROLL_HISTORICAL_AVERAGE' OR category_code LIKE 'CAT-PAYROLL-%'),0),2) modeled_payroll,
 round(coalesce(sum(projected_amount) FILTER(WHERE category_code='CAT-OVERHEAD-DAYCARES'),0),2) modeled_overhead,
 round(coalesce(sum(projected_amount) FILTER(WHERE category_code='CAT-DEVELOPMENT'),0),2) modeled_development
 FROM plan_future GROUP BY 1,2
$model$||substr(src,p2);
 src:=replace(src,'LEFT JOIN expense_model e USING(allocation_unit_id)','LEFT JOIN expense_model e ON e.allocation_unit_id=u.allocation_unit_id AND e.reporting_month=m.mo');
 src:=replace(src,'CASE WHEN u.unit_type=''DEVELOPMENT'' THEN NULL ELSE e.modeled_expense END expense_forecast,','e.modeled_expense expense_forecast,');
 src:=replace(src,'CASE WHEN u.unit_type=''DEVELOPMENT'' THEN 0 ELSE e.modeled_payroll END payroll_forecast,','coalesce(e.modeled_payroll,0) payroll_forecast, CASE WHEN u.unit_type=''OFFICE'' THEN coalesce(e.modeled_development,0) ELSE 0 END office_development_forecast,');
 src:=replace(src,'PROJECTED_KNOWN_COMPONENTS_NOT_APPROVED_BUDGET','BUDGET_ONLY_NONPAYROLL_PAYROLL_ACTUAL_AVERAGE_PARTIAL_FORECAST');
 src:=replace(src,'expense_forecast,internal_expense,payroll_forecast,0,CASE WHEN unit_type=''DEVELOPMENT'' THEN NULL ELSE 0 END,NULL FROM future','expense_forecast,internal_expense,payroll_forecast,office_development_forecast,CASE WHEN unit_type=''DEVELOPMENT'' THEN expense_forecast ELSE office_development_forecast END,NULL FROM future');
 src:=replace(src,'coalesce(sum(expense) filter(where row_type=''FORECAST'' and unit_type=''OFFICE''),0) forecast_office_operating_expenses,','coalesce(sum(expense-office_development) filter(where row_type=''FORECAST'' and unit_type=''OFFICE''),0) forecast_office_operating_expenses,coalesce(sum(development_expense) filter(where row_type=''FORECAST''),0) forecast_budgeted_development,');
 src:=replace(src,'''AVERAGE_HISTORICAL_PAYROLL; BASE_MAX_AVERAGE_ACTUAL_OR_BUDGET_NONPAYROLL; CONSERVATIVE_INCLUDES_MAX_OBSERVED; OPTIMISTIC_AVERAGE_ACTUAL''','''PAYROLL_HISTORICAL_AVERAGE; NONPAYROLL_CALCULATED_BUDGET_ONLY; ANNUAL_BUDGET_REMAINING_NET_OF_ACTUAL; BLOCKED_MISSING_INPUT_USES_LATEST_MATCHING_CALCULATED_BUDGET_NOT_ACTUAL; NO_BUDGET_ACTUAL_ONLY''');
 src:=replace(src,'''UNKNOWN_NOT_ZERO; HISTORICAL_PAID_AND_RECOGNIZED_SEPARATE''','''ONLY_CALCULATED_BUDGET_INCLUDED; OTHER_FUTURE_DEVELOPMENT_UNKNOWN; HISTORICAL_PAID_AND_RECOGNIZED_SEPARATE''');
 src:=replace(src,'''FINANCIAL_FORECAST_ENGINE_V1_PREVIEW''','''FINANCIAL_FORECAST_ENGINE_V2_BUDGET_AND_PAYROLL''');
 src:=replace(src,'''forecast_retro_net'',null','''unbudgeted_nonpayroll_future_unknown'',true,''forecast_retro_net'',null');
 IF strpos(src,'PAYROLL_HISTORICAL_AVERAGE')=0 OR strpos(src,'office_development_forecast')=0 OR strpos(src,'forecast_budgeted_development')=0 THEN RAISE EXCEPTION 'Patch incomplete'; END IF;
 EXECUTE src;
END $patch$;
-- Private production data-specific verification omitted from public source; restore through authorized private data process.

