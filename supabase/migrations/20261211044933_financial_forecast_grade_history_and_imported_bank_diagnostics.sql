DO $patch$
DECLARE src text; old_src text;
BEGIN
 SELECT pg_get_functiondef('private.portal_financial_forecast_engine_v1(date,date,date,uuid,text,text,text,jsonb,jsonb)'::regprocedure) INTO src;
 IF md5(src)<>'a11789f33961cbb7bcae8a0039a0edf9' THEN RAISE EXCEPTION 'Engine changed'; END IF;
 old_src:=src;
 src:=replace(src,'known_expense numeric,internal_expense numeric,internal_income numeric,payroll numeric,bank_payment numeric,','parent_tuition numeric,tamat numeric,welfare numeric,parent_other numeric,adjustments numeric,government_other numeric,
 known_expense numeric,internal_expense numeric,internal_income numeric,payroll numeric,bank_payment numeric,');
 src:=replace(src,'), commitment AS (', '), imported_bank AS (
 SELECT a.bank_account_id,a.display_name,count(t.bank_transaction_id) imported_rows,min(t.transaction_date) first_imported_date,max(t.transaction_date) last_imported_date,
 sum(t.amount) imported_net_movements
 FROM public.bank_accounts a LEFT JOIN public.bank_transactions t ON t.bank_account_id=a.bank_account_id
 AND t.transaction_date>=p_start AND t.transaction_date<(select next_month from settings)
 WHERE a.lifecycle_status=''ACTIVE'' AND p_unit IS NULL GROUP BY 1,2
), grades_month AS (
 SELECT g.funding_month reporting_month,g.child_id,g.daycare_id,
 CASE WHEN count(distinct nullif(g.source_payload->>''grade'',''''))=1 THEN min(nullif(g.source_payload->>''grade'','''')) END grade,
 sum(g.amount) posted_amount
 FROM public.government_funding_records g CROSS JOIN settings s
 LEFT JOIN public.daycares d ON d.daycare_id=g.daycare_id
 WHERE g.financial_posting_status=''POSTED'' AND lower(g.source_system) IN (''tama_government_funding'',''tamat_reports'')
 AND g.funding_month BETWEEN p_start AND p_as_of AND g.child_id IS NOT NULL
 AND (s.scoped_unit IS NULL OR private.portal_reporting_unit_v1(d.allocation_unit_id,g.funding_month)=s.scoped_unit)
 GROUP BY 1,2,3
), grade_trend AS (
 SELECT g.reporting_month,count(*) source_child_unit_rows,count(*) filter(where g.grade IS NOT NULL) known_grade_rows,
 count(*) filter(where g.posted_amount>0) positive_posted_rows,sum(g.posted_amount) posted_receipts,
 count(*) filter(where prior.grade IS NOT NULL AND g.grade IS NOT NULL AND g.grade<>prior.grade) changed_grade_rows
 FROM grades_month g LEFT JOIN grades_month prior ON prior.child_id=g.child_id AND prior.daycare_id=g.daycare_id AND prior.reporting_month=(g.reporting_month-interval ''1 month'')::date
 GROUP BY 1
), commitment AS (');
 src:=replace(src,'''bank'',(select to_jsonb(b)||jsonb_build_object(','''imported_bank_movements'',CASE WHEN p_unit IS NULL THEN jsonb_build_object(''basis'',''RAW_IMPORTED_MOVEMENTS_NOT_CERTIFIED_BANK_COVERAGE'',''partial_net'',(select sum(imported_net_movements) from imported_bank),''accounts'',(select coalesce(jsonb_agg(to_jsonb(x) order by display_name),''[]'') from imported_bank x)) END,
 ''bank'',(select to_jsonb(b)||jsonb_build_object(');
 src:=replace(src,'''selected_opening_balance'',CASE WHEN p_balance_basis=''ZERO'' THEN 0::numeric WHEN p_unit IS NULL THEN verified_balance END,','''selected_reference_date'',CASE WHEN p_balance_basis=''ZERO'' THEN p_start ELSE (select next_month from settings) END,''selected_reference_balance'',CASE WHEN p_balance_basis=''ZERO'' THEN 0::numeric WHEN p_unit IS NULL THEN verified_balance END,');
 src:=replace(src,'''forecast_income_months'',CASE WHEN p_mode IN (''detailed'',''audit'')','''grade_history'',(select coalesce(jsonb_agg(to_jsonb(x) order by reporting_month),''[]'') from grade_trend x),
 ''forecast_income_months'',CASE WHEN p_mode IN (''detailed'',''audit'')');
 src:=replace(src,'''child_annual_detail'',CASE WHEN p_mode=''audit''','''current_cohort_annual_projection'',(select jsonb_build_object(''basis'',''CURRENT_COHORT_ONLY; HISTORICAL_RECEIPT_MONTH_PLUS_FUTURE_KNOWN_COMPONENTS; NOT_R03_ECONOMIC_TOTAL'',''children'',count(*),''known_parent_received_to_date'',sum(received_parent),''known_state_posted_to_date'',sum(posted_tamat+posted_welfare),''known_parent_projected_annual'',sum(projected_known_parent),''known_state_projected_annual'',sum(projected_known_state),''known_future_parent_charges'',sum(known_future_parent_charges),''confirmed_annual_tariff'',null,''annual_tariff_reference_if_12_monthly'',sum(annual_tariff_reference_if_economic_monthly),''unapproved_future_grade_refunds'',null) from child_annual),
 ''child_annual_detail'',CASE WHEN p_mode=''audit''');
 IF src=old_src OR strpos(src,'grade_trend AS')=0 OR strpos(src,'current_cohort_annual_projection')=0 OR strpos(src,'RAW_IMPORTED_MOVEMENTS_NOT_CERTIFIED_BANK_COVERAGE')=0 THEN RAISE EXCEPTION 'Patch incomplete'; END IF;
 EXECUTE src;
END
$patch$;
