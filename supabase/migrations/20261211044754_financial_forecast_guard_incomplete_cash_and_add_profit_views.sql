DO $patch$
DECLARE src text; old_src text;
BEGIN
 SELECT pg_get_functiondef('private.portal_financial_forecast_engine_v1(date,date,date,uuid,text,text,text,jsonb,jsonb)'::regprocedure) INTO src;
 IF md5(src)<>'38249e802753db937c43e68212a4f954' THEN RAISE EXCEPTION 'Engine changed'; END IF;
 old_src:=src;
 src:=replace(src,'sum(average_payroll) modeled_payroll,sum(average_overhead) modeled_overhead,','round(sum(average_payroll),2) modeled_payroll,round(sum(average_overhead),2) modeled_overhead,');
 src:=replace(src,'sum(development_paid) filter(where row_type=''ACTUAL'') actual_development_paid,','sum(development_paid) filter(where row_type=''ACTUAL'') actual_development_paid,
 sum(known_income-expense) filter(where row_type=''ACTUAL'') actual_result_after_internal_overhead,
 sum(known_income-coalesce(expense,0)) filter(where row_type=''FORECAST'' AND unit_type=''DAYCARE'') forecast_daycare_result_after_internal_overhead,
 CASE WHEN unit_type=''DAYCARE'' THEN sum(known_income-coalesce(expense,0)) END projected_daycare_result_after_internal_overhead,');
 src:=replace(src,'''zero_basis_as_of'',(select zero_opening_running_balance from cf where reporting_month=p_as_of),
 ''zero_basis_min_future_balance'',(select min(zero_opening_running_balance) from cf where reporting_month>p_as_of),
 ''zero_basis_end_balance'',(select zero_opening_running_balance from cf where reporting_month=p_end),','''zero_basis_as_of'',case when p_cash->''totals''->>''complete''=''true'' then (select round(zero_opening_running_balance,2) from cf where reporting_month=p_as_of) end,
 ''zero_basis_min_future_balance'',case when p_cash->''totals''->>''complete''=''true'' then (select round(min(zero_opening_running_balance),2) from cf where reporting_month>p_as_of) end,
 ''zero_basis_end_balance'',case when p_cash->''totals''->>''complete''=''true'' then (select round(zero_opening_running_balance,2) from cf where reporting_month=p_end) end,
 ''partial_known_zero_basis_as_of'',(select round(zero_opening_running_balance,2) from cf where reporting_month=p_as_of),
 ''cash_projection_status'',case when p_cash->''totals''->>''complete''=''true'' then ''MODELED_NOT_BANK_VERIFIED'' else ''BLOCKED_INCOMPLETE_ACTUAL_CASHFLOW'' end,');
 src:=replace(src,'''cashflow_months'',(select coalesce(jsonb_agg(to_jsonb(z) order by reporting_month),''[]'') from cf z),','''cashflow_months'',(select coalesce(jsonb_agg((to_jsonb(z)-''zero_opening_running_balance'')||jsonb_build_object(''income'',round(income,2),''expense'',round(expense,2),''monthly_net'',round(monthly_net,2),''partial_known_running_balance'',round(zero_opening_running_balance,2),''zero_opening_running_balance'',case when p_cash->''totals''->>''complete''=''true'' then round(zero_opening_running_balance,2) end) order by reporting_month),''[]'') from cf z),');
 src:=replace(src,'''economic_history_complete'',p_economic->''totals''->''complete'',''cash_history_complete'',p_cash->''totals''->''complete'',','''economic_history_complete'',p_economic->''totals''->''complete'',''cash_history_complete'',p_cash->''totals''->''complete'',
 ''cash_source_coverage'',p_cash->''quality''->''source_coverage'',');
 src:=replace(src,'''actual_organization_result'',actual_external_income-actual_external_expense,','''actual_organization_result'',actual_external_income-actual_external_expense,
 ''actual_period_budget_income'',(select sum(budget_income) from h where unit_type=''DAYCARE''),
 ''actual_period_budget_daycare_expenses'',(select sum(budget_expense) from h where unit_type=''DAYCARE''),
 ''annual_approved_budget_income'',null,''annual_approved_budget_expense'',null,');
 src:=replace(src,'''monthly_actual_and_forecast'',CASE WHEN p_mode IN (''detailed'',''audit'')','''historical_income_and_expense_lines'',CASE WHEN p_mode IN (''detailed'',''audit'') THEN (select coalesce(jsonb_agg(to_jsonb(x) order by reporting_month,unit_name),''[]'') from h x) END,
 ''monthly_actual_and_forecast'',CASE WHEN p_mode IN (''detailed'',''audit'')');
 IF src=old_src OR strpos(src,'BLOCKED_INCOMPLETE_ACTUAL_CASHFLOW')=0 OR strpos(src,'actual_result_after_internal_overhead')=0 OR strpos(src,'historical_income_and_expense_lines')=0 THEN RAISE EXCEPTION 'Patch incomplete'; END IF;
 EXECUTE src;
END
$patch$;
