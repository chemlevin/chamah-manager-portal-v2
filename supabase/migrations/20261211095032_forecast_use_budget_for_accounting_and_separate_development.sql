-- Public schema-only replay variant. Exact executed migration and private data remain in the protected Production migration history. Do not reapply to Production.
DO $patch$
DECLARE src text;
BEGIN
 SELECT pg_get_functiondef('private.portal_financial_forecast_engine_v1(date,date,date,uuid,text,text,text,jsonb,jsonb)'::regprocedure) INTO src;
 IF md5(src)<>'adb92af1c456433edf22b665a9d9b552' THEN RAISE EXCEPTION 'Unexpected engine version'; END IF;
 src:=replace(src,'WHERE h.payroll_to_date<>0 AND u.unit_type<>''DEVELOPMENT''','WHERE h.payroll_to_date<>0 AND h.category_code LIKE ''CAT-PAYROLL-%'' AND u.unit_type<>''DEVELOPMENT''');
 src:=replace(src,'round(coalesce(sum(projected_amount) FILTER(WHERE expense_basis=''PAYROLL_HISTORICAL_AVERAGE'' OR category_code LIKE ''CAT-PAYROLL-%''),0),2) modeled_payroll,','round(coalesce(sum(CASE WHEN expense_basis=''PAYROLL_HISTORICAL_AVERAGE'' OR f.category_code LIKE ''CAT-PAYROLL-%'' THEN projected_amount ELSE projected_amount*coalesce(least(1,greatest(0,h.payroll_to_date/nullif(h.actual_to_date,0))),0) END),0),2) modeled_payroll,');
 src:=replace(src,'SELECT allocation_unit_id,reporting_month,round(sum(projected_amount),2) modeled_expense,','SELECT f.allocation_unit_id,f.reporting_month,round(sum(projected_amount),2) modeled_expense,');
 src:=replace(src,'FILTER(WHERE category_code=''CAT-OVERHEAD-DAYCARES'')','FILTER(WHERE f.category_code=''CAT-OVERHEAD-DAYCARES'')');
 src:=replace(src,'FILTER(WHERE category_code=''CAT-DEVELOPMENT'')','FILTER(WHERE f.category_code=''CAT-DEVELOPMENT'')');
 src:=replace(src,'FROM plan_future GROUP BY 1,2'||chr(10)||'), tuition','FROM plan_future f LEFT JOIN hist_by_category h ON h.allocation_unit_id=f.allocation_unit_id AND h.category_code=f.category_code GROUP BY 1,2'||chr(10)||'), tuition');
 IF strpos(src,'h.category_code LIKE ''CAT-PAYROLL-%'' AND u.unit_type')=0 OR strpos(src,'FROM plan_future f LEFT JOIN hist_by_category')=0 THEN RAISE EXCEPTION 'Patch incomplete'; END IF;
 EXECUTE src;
 SELECT pg_get_functiondef('private.portal_forecast_management_bridge_v1(date,date,uuid,text,text,jsonb,jsonb,jsonb)'::regprocedure) INTO src;
 IF md5(src)<>'c56bb0eb68b04307f5e833e2f9093777' THEN RAISE EXCEPTION 'Unexpected bridge version'; END IF;
 src:=replace(src,'''recognized_development'',p->''development_recognized_to_date'',','''recognized_development'',p->''development_recognized_to_date'',''future_budgeted_development'',p->''forecast_budgeted_development'',''annual_office_operating_expense'',(p->>''actual_office_operating_expenses'')::numeric+(p->>''forecast_office_operating_expenses'')::numeric,');
 IF strpos(src,'''future_budgeted_development''')=0 THEN RAISE EXCEPTION 'Bridge patch incomplete'; END IF;
 EXECUTE src;
END $patch$;
-- Private production data-specific verification omitted from public source; restore through authorized private data process.

