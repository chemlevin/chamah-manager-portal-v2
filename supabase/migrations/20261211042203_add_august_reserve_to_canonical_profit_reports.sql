
CREATE OR REPLACE FUNCTION private.portal_august_reserve_rate_v1(p_daycare_code text,p_economic_month date)
RETURNS numeric LANGUAGE sql IMMUTABLE
SET search_path TO 'pg_catalog','pg_temp'
AS $f$
 SELECT CASE WHEN p_daycare_code IN ('DC-ASHKELON','DC-MAHANE','DC-MERKAZI','DC-NEOT','DC-SNIF')
   AND extract(month from p_economic_month)<>8 THEN 1::numeric/12 ELSE 0::numeric END
$f$;
COMMENT ON FUNCTION private.portal_august_reserve_rate_v1(text,date) IS 'Director instruction December 2026: 11 parent payments cover 12 months; reserve 1/12 of parent tuition (not government or other charges). Ganon pays 12 and is exempt. Reserve is a managerial earmark, not an expense or actual transfer. No automatic August release.';
REVOKE ALL ON FUNCTION private.portal_august_reserve_rate_v1(text,date) FROM PUBLIC;
DO $patch$
DECLARE src text; n integer;
BEGIN
 SELECT pg_get_functiondef('private.portal_daycare_budget_report_with_plan_v1(date,date,uuid,jsonb)'::regprocedure) INTO src;
 IF md5(src)<>'625bd12fd09edb7550f6b115c8d581d7' THEN RAISE EXCEPTION 'Budget source changed'; END IF;
 IF strpos(src,'m.tuition_revenue budget_revenue,m.tuition_payment_count,')=0 OR strpos(src,'FROM monthly_in m LEFT JOIN LATERAL')=0 THEN RAISE EXCEPTION 'Budget anchors missing'; END IF;
 src:=replace(src,'m.tuition_revenue budget_revenue,m.tuition_payment_count,','m.tuition_revenue budget_revenue,m.tuition_payment_count,
 CASE WHEN private.portal_august_reserve_rate_v1(m.daycare_code,m.mo)=0 THEN 0 ELSE charges.parent_due END august_reserve_parent_due,
 CASE WHEN private.portal_august_reserve_rate_v1(m.daycare_code,m.mo)=0 THEN 0 WHEN charges.parent_due IS NOT NULL THEN round(charges.parent_due*private.portal_august_reserve_rate_v1(m.daycare_code,m.mo),2) END august_reserve,
 CASE WHEN private.portal_august_reserve_rate_v1(m.daycare_code,m.mo)=0 THEN ''NOT_APPLICABLE'' WHEN charges.parent_due IS NULL THEN ''MISSING_PARENT_CHARGE_PLAN'' ELSE ''KNOWN_PARENT_CHARGE_PROXY'' END august_reserve_status,');
 src:=replace(src,'FROM monthly_in m LEFT JOIN LATERAL','FROM monthly_in m
 LEFT JOIN LATERAL (SELECT CASE WHEN count(*)>0 AND count(s.parent_tuition_due)=count(*) THEN sum(s.parent_tuition_due) END parent_due FROM public.child_month_financial_summary s WHERE s.daycare_id=m.daycare_id AND s.account_month=m.mo) charges ON true
 LEFT JOIN LATERAL');
 src:=replace(src,'bool_and(m.revenue_complete) revenue_complete','bool_and(m.revenue_complete) revenue_complete,
 CASE WHEN count(m.august_reserve)=count(*) THEN sum(m.august_reserve) END august_reserve,
 CASE WHEN count(m.august_reserve_parent_due)=count(*) THEN sum(m.august_reserve_parent_due) END august_reserve_parent_due,
 CASE WHEN count(m.august_reserve)<>count(*) THEN ''MISSING_PARENT_CHARGE_PLAN'' WHEN bool_and(m.august_reserve_status=''NOT_APPLICABLE'') THEN ''NOT_APPLICABLE'' ELSE ''KNOWN_PARENT_CHARGE_PROXY'' END august_reserve_status');
 src:=replace(src,'END expected_profit,
 CASE WHEN e.revenue_complete','END expected_profit,
 CASE WHEN e.revenue_complete AND x.blocked_count=0 AND e.total_payroll_budget=x.payroll_expense_amount AND e.total_payroll_budget=e.base_payroll_budget+e.holiday_payroll_budget THEN e.budget_revenue-x.known_expenses-e.august_reserve END expected_profit_after_august_reserve,
 CASE WHEN e.revenue_complete');
 src:=replace(src,'CASE WHEN count(expected_profit)=count(*) THEN sum(expected_profit) END expected_profit,
 sum(known_expenses)','CASE WHEN count(expected_profit)=count(*) THEN sum(expected_profit) END expected_profit,
 CASE WHEN count(august_reserve)=count(*) THEN sum(august_reserve) END august_reserve,
 CASE WHEN count(expected_profit_after_august_reserve)=count(*) THEN sum(expected_profit_after_august_reserve) END expected_profit_after_august_reserve,
 sum(known_expenses)');
 src:=replace(src,'''expected_profit'',CASE WHEN count(expected_profit)=count(*) THEN sum(expected_profit) END,','''expected_profit'',CASE WHEN count(expected_profit)=count(*) THEN sum(expected_profit) END,
 ''august_reserve'',CASE WHEN count(august_reserve)=count(*) THEN sum(august_reserve) END,
 ''expected_profit_after_august_reserve'',CASE WHEN count(expected_profit_after_august_reserve)=count(*) THEN sum(expected_profit_after_august_reserve) END,
 ''august_reserve_basis'',''KNOWN_PARENT_TUITION_DUE_PROXY_NOT_FULL_FORECAST'',');
 IF strpos(src,'expected_profit_after_august_reserve')=0 OR strpos(src,'KNOWN_PARENT_TUITION_DUE_PROXY_NOT_FULL_FORECAST')=0 THEN RAISE EXCEPTION 'Budget patch incomplete'; END IF;
 EXECUTE src;

 SELECT pg_get_functiondef('private.portal_monthly_financial_assemble_v1(date,date,uuid,text,jsonb,jsonb)'::regprocedure) INTO src;
 IF md5(src)<>'6b2c28e9815493aa771afb8f71355029' THEN RAISE EXCEPTION 'Financial source changed'; END IF;
 IF strpos(src,'select mo,unit,source_type,economic_month,cash_month,sum(amount) amount from inc group by 1,2,3,4,5')=0 THEN RAISE EXCEPTION 'Income source anchor missing'; END IF;
 src:=replace(src,'budget_expenses numeric,revenue_complete boolean)','budget_expenses numeric,revenue_complete boolean,august_reserve numeric)');
 src:=replace(src,'select mo,unit,source_type,economic_month,cash_month,sum(amount) amount from inc group by 1,2,3,4,5','select i.mo,i.unit,i.source_type,i.economic_month,i.cash_month,sum(i.amount) amount,
 sum(case when i.source_type=''PARENT_TUITION'' then i.amount*private.portal_august_reserve_rate_v1(d.daycare_code,i.economic_month) else 0 end) reserve_amount,
 sum(case when i.source_type=''PARENT_TUITION'' and private.portal_august_reserve_rate_v1(d.daycare_code,i.economic_month)>0 then i.amount else 0 end) reserve_parent_base
 from inc i left join lateral (select d.daycare_code from public.daycares d where d.allocation_unit_id=i.allocation_unit_id order by d.daycare_code limit 1) d on true group by 1,2,3,4,5');
 src:=replace(src,'select mo,unit,sum(amount) amount,','select mo,unit,sum(amount) amount,round(sum(reserve_amount),2) august_reserve,sum(reserve_parent_base) august_reserve_parent_base,');
 src:=replace(src,'coalesce(i.parent_tuition,0) parent_tuition,','case when u.allocation_unit_type=''DAYCARE'' then b.august_reserve else 0 end budget_august_reserve,
 coalesce(i.august_reserve,0) august_reserve,coalesce(i.august_reserve_parent_base,0) august_reserve_parent_base,
 coalesce(i.parent_tuition,0) parent_tuition,');
 src:=replace(src,'budget_income-budget_expense budget_balance','budget_income-budget_expense budget_balance,
 case when expense_complete and income_complete then external_income+internal_income-known_expense-august_reserve end balance_after_august_reserve,
 budget_income-budget_expense-budget_august_reserve budget_balance_after_august_reserve');
 src:=replace(src,'coalesce(sum(payroll),0) payroll,','coalesce(sum(august_reserve),0) august_reserve,coalesce(sum(august_reserve_parent_base),0) august_reserve_parent_base,
 case when count(budget_august_reserve)=count(*) then sum(budget_august_reserve) end budget_august_reserve,
 coalesce(sum(payroll),0) payroll,');
 src:=replace(src,'''known_balance'',known_income-known_expense,','''known_balance'',known_income-known_expense,
 ''balance_after_august_reserve'',case when complete then known_income-known_expense-august_reserve end,
 ''budget_balance_after_august_reserve'',case when budget_complete then known_budget_income-known_budget_expense-budget_august_reserve end,');
 src:=replace(src,'''report_version'',''FINANCIAL_REPORT_V1''','''report_version'',''FINANCIAL_REPORT_V1'',''august_reserve_basis'',''PARENT_TUITION_ONLY_1_OF_12_EXCLUDES_GANON_NO_AUTO_RELEASE'',''august_reserve_is_expense'',false');
 IF strpos(src,'balance_after_august_reserve')=0 OR strpos(src,'reserve_parent_base')=0 THEN RAISE EXCEPTION 'Financial patch incomplete'; END IF;
 EXECUTE src;
 UPDATE public.daycare_school_years s SET tuition_payment_count=12,
 notes=coalesce(s.notes,'')||' | Director Dec 2026: Ganon 12 payments; no August reserve.',
 row_version=s.row_version+1,updated_at=now()
 FROM public.daycares d,public.school_years y
 WHERE s.daycare_id=d.daycare_id AND s.school_year_id=y.school_year_id
 AND d.daycare_code='DC-GANON' AND y.school_year_code='SY-2026-2027' AND s.row_version=3 AND s.tuition_payment_count=11;
 GET DIAGNOSTICS n=ROW_COUNT;
 IF n<>1 THEN RAISE EXCEPTION 'Ganon settings changed'; END IF;
END
$patch$;

