
CREATE TABLE IF NOT EXISTS private.financial_forecast_bank_snapshots (
  bank_account_id uuid NOT NULL REFERENCES public.bank_accounts(bank_account_id),
  snapshot_date date NOT NULL,
  actual_balance numeric(18,2) NOT NULL,
  restricted_amount numeric(18,2) CHECK(restricted_amount>=0),
  verification_status text NOT NULL CHECK(verification_status IN ('DRAFT','VERIFIED')),
  source_reference text NOT NULL CHECK(length(btrim(source_reference))>0),
  verified_by uuid,
  verified_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY(bank_account_id,snapshot_date),
  CHECK(verification_status<>'VERIFIED' OR (verified_by IS NOT NULL AND verified_at IS NOT NULL))
);
ALTER TABLE private.financial_forecast_bank_snapshots ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.financial_forecast_bank_snapshots FROM PUBLIC, anon, authenticated, service_role;
COMMENT ON TABLE private.financial_forecast_bank_snapshots IS 'Verified actual opening balances only. No inferred or zero balances. A governed write contract is required before client ingestion.';

CREATE OR REPLACE FUNCTION private.portal_financial_forecast_engine_v1(
 p_start date,p_as_of date,p_end date,p_unit uuid,p_balance_basis text,p_scenario text,p_mode text,
 p_economic jsonb,p_cash jsonb
) RETURNS jsonb
LANGUAGE sql STABLE SET search_path TO 'pg_catalog','public','private','pg_temp'
AS $f$
WITH settings AS (
 SELECT (extract(year from age(p_as_of,p_start))*12+extract(month from age(p_as_of,p_start))+1)::int elapsed,
 (p_as_of+interval '1 month')::date next_month,
 (p_end+interval '1 month')::date after_year,
 CASE WHEN p_unit IS NULL THEN NULL ELSE private.portal_reporting_unit_v1(p_unit,p_as_of) END scoped_unit
), h_all AS MATERIALIZED (
 SELECT x.* FROM jsonb_to_recordset(p_economic->'months') x(
 reporting_month date,allocation_unit_id uuid,unit_name text,unit_type text,known_income numeric,external_income numeric,
 known_expense numeric,internal_expense numeric,internal_income numeric,payroll numeric,bank_payment numeric,
 budget_income numeric,budget_expense numeric,august_reserve numeric,income_complete boolean,expense_complete boolean,expenses jsonb)
), h AS MATERIALIZED (
 SELECT h.* FROM h_all h CROSS JOIN settings s WHERE s.scoped_unit IS NULL OR h.allocation_unit_id=s.scoped_unit
), c AS MATERIALIZED (
 SELECT x.* FROM jsonb_to_recordset(p_cash->'months') x(reporting_month date,allocation_unit_id uuid,external_income numeric,
 known_income numeric,known_expense numeric,internal_expense numeric,payroll numeric,bank_payment numeric,income_complete boolean,expense_complete boolean)
 CROSS JOIN settings s WHERE s.scoped_unit IS NULL OR x.allocation_unit_id=s.scoped_unit
), units AS (
 SELECT allocation_unit_id,max(unit_name) unit_name,max(unit_type) unit_type FROM h GROUP BY 1
), hm AS (
 SELECT h.*, coalesce((select sum((e->>'known_actual')::numeric) from jsonb_array_elements(h.expenses) e
  where h.unit_type='OFFICE' and e->>'category_code'='CAT-DEVELOPMENT'),0) office_development,
 coalesce((select sum((e->>'bank_payment')::numeric) from jsonb_array_elements(h.expenses) e
  where h.unit_type='OFFICE' and e->>'category_code'='CAT-DEVELOPMENT'),0) office_development_paid
 FROM h
), hist_lines AS MATERIALIZED (
 SELECT h.reporting_month,h.allocation_unit_id,h.unit_type,e.category,e.category_code,e."group" line_group,
 coalesce(e.known_actual,0) actual, e.budget,coalesce(e.payroll,0) payroll,coalesce(e.internal_amount,0) internal_amount
 FROM h CROSS JOIN LATERAL jsonb_to_recordset(h.expenses) e(category text,category_code text,"group" text,known_actual numeric,budget numeric,payroll numeric,internal_amount numeric)
), lines_agg AS (
 SELECT allocation_unit_id,unit_type,category,category_code,line_group,
 sum(actual) actual_to_date,sum(payroll) payroll_to_date,sum(internal_amount) overhead_to_date,
 sum(actual)/(select elapsed from settings) average_actual,
 sum(payroll)/(select elapsed from settings) average_payroll,
 sum(internal_amount)/(select elapsed from settings) average_overhead,
 sum(budget)/(select elapsed from settings) average_budget,
 max(actual) max_observed
 FROM hist_lines GROUP BY 1,2,3,4,5
), lines_model AS MATERIALIZED (
 SELECT *,
 CASE WHEN unit_type='DEVELOPMENT' OR (unit_type='OFFICE' AND category_code='CAT-DEVELOPMENT') THEN NULL
 WHEN line_group='CASHFLOW_ONLY' THEN 0::numeric
 WHEN payroll_to_date<>0 OR coalesce(category_code,'') LIKE 'CAT-PAYROLL-%' OR line_group='INTERNAL_OVERHEAD' THEN round(average_actual,2)
 WHEN p_scenario='OPTIMISTIC' THEN round(average_actual,2)
 WHEN p_scenario='CONSERVATIVE' THEN round(greatest(average_actual,coalesce(average_budget,average_actual),max_observed),2)
 ELSE round(greatest(average_actual,coalesce(average_budget,average_actual)),2) END forecast_monthly_expense
 FROM lines_agg
), expense_model AS (
 SELECT allocation_unit_id,sum(forecast_monthly_expense) modeled_expense,
 sum(average_payroll) modeled_payroll,sum(average_overhead) modeled_overhead,
 sum(average_actual) historical_average_expense
 FROM lines_model GROUP BY 1
), tuition AS MATERIALIZED (
 SELECT x.*,d.daycare_code,d.allocation_unit_id,private.portal_reporting_unit_v1(d.allocation_unit_id,p_as_of) unit
 FROM private.portal_tuition_child_month_v1(p_start,p_as_of) x LEFT JOIN public.daycares d USING(daycare_id)
), cohort AS MATERIALIZED (
 SELECT x.* FROM tuition x CROSS JOIN settings s
 WHERE x.reporting_month=p_as_of AND (s.scoped_unit IS NULL OR x.unit=s.scoped_unit)
), collection_rate AS (
 SELECT daycare_id, least(1::numeric,greatest(0::numeric,sum(parent_matched-parent_refunds)/nullif(sum(parent_due),0))) rate
 FROM tuition WHERE parent_due_verified AND NOT coalesce(source_daycare_mismatch,false)
 AND NOT ('UNRESOLVED_ADJUSTMENT_CLASSIFICATION'=ANY(issues)) GROUP BY 1
), entitlement AS MATERIALIZED (
 SELECT g.child_id,g.daycare_id,
 CASE WHEN count(distinct a->>'full_entitlement_amount')=1 AND count(*) FILTER(WHERE a->>'full_entitlement_amount' ~ '^[0-9]+([.][0-9]+)?$')=count(*)
 THEN max((a->>'full_entitlement_amount')::numeric) END monthly_entitlement,
 CASE WHEN count(distinct a->>'grade')=1 THEN max(a->>'grade') END grade,
 count(*) n
 FROM public.government_funding_records g
 CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(g.source_payload->'entitlement_month_allocations')='array' THEN g.source_payload->'entitlement_month_allocations' ELSE '[]'::jsonb END) a
 WHERE g.financial_posting_status='POSTED' AND lower(g.source_system) IN ('tamat_reports','tama_government_funding')
 AND g.funding_month=p_as_of AND a->>'entitlement_month'=p_as_of::text AND g.child_id IS NOT NULL
 GROUP BY 1,2
), welfare AS MATERIALIZED (
 SELECT g.child_id,g.daycare_id,
 CASE WHEN g.source_payload->>'end_date' ~ '^\d{4}-\d{2}-\d{2}$' AND pg_input_is_valid(g.source_payload->>'end_date','date') THEN (g.source_payload->>'end_date')::date END end_date,
 sum(g.amount) amount
 FROM public.government_funding_records g
 WHERE g.financial_posting_status='POSTED' AND g.source_system='welfare_reports' AND g.funding_month=p_as_of
 GROUP BY 1,2,3
), child_model AS MATERIALIZED (
 SELECT x.child_id,x.daycare_id,x.daycare_code,x.unit,x.tariff,x.parent_installments,x.age_group_code,
 CASE WHEN x.parent_due_verified AND NOT coalesce(x.source_daycare_mismatch,false) AND NOT ('UNRESOLVED_ADJUSTMENT_CLASSIFICATION'=ANY(x.issues)) THEN x.parent_due END verified_current_charge,
 cr.rate collection_rate, g.grade,g.monthly_entitlement,
 CASE WHEN x.daycare_code='DC-GANON' THEN 0::numeric ELSE g.monthly_entitlement END tamat_monthly_known,
 coalesce((SELECT sum(w.amount) FROM welfare w WHERE w.child_id=x.child_id AND w.daycare_id=x.daycare_id AND w.end_date>=p_end),0) welfare_august_known,
 x.parent_due_verified,x.complete,x.issues,
 (x.classroom_id IS NOT NULL AND NOT ('MISSING_OR_AMBIGUOUS_MONTHLY_PLACEMENT'=ANY(x.issues))) active_placement
 FROM cohort x LEFT JOIN entitlement g USING(child_id,daycare_id) LEFT JOIN collection_rate cr USING(daycare_id)
), future_months AS (
 SELECT gs::date mo FROM settings s CROSS JOIN LATERAL generate_series(s.next_month,p_end,interval '1 month') gs
), child_future AS MATERIALIZED (
 SELECT m.mo,x.child_id,x.unit,x.daycare_code,x.active_placement,x.tariff,x.parent_installments,
 CASE WHEN x.parent_installments=11 AND extract(month from m.mo)=8 THEN 0::numeric
 WHEN x.active_placement AND x.verified_current_charge IS NOT NULL AND x.parent_installments IN (11,12)
 THEN round(x.verified_current_charge * CASE WHEN p_scenario='OPTIMISTIC' THEN 1::numeric ELSE x.collection_rate END,2) END parent_collectible,
 CASE WHEN x.parent_installments=11 AND extract(month from m.mo)=8 THEN 0::numeric WHEN x.active_placement AND x.parent_installments IN (11,12) THEN x.verified_current_charge END parent_charge,
 CASE WHEN x.active_placement THEN x.tamat_monthly_known END tamat_known,
 CASE WHEN x.active_placement THEN coalesce((select sum(w.amount) from welfare w where w.child_id=x.child_id and w.daycare_id=x.daycare_id and w.end_date>=m.mo),0) END welfare_known
 FROM child_model x CROSS JOIN future_months m
), income_model AS (
 SELECT mo,unit,sum(coalesce(parent_collectible,0)) parent_collectible,
 sum(coalesce(parent_charge,0)) known_parent_charge,
 sum(coalesce(tamat_known,0)) tamat_known,sum(coalesce(welfare_known,0)) welfare_known,
 count(*) filter(where parent_collectible is null) missing_parent_projection,
 count(*) filter(where tamat_known is null) missing_tamat_projection,
 count(*) filter(where not active_placement) unverified_placement_count
 FROM child_future GROUP BY 1,2
), future AS MATERIALIZED (
 SELECT m.mo reporting_month,u.allocation_unit_id,u.unit_name,u.unit_type,
 coalesce(i.parent_collectible,0) parent_tuition,coalesce(i.known_parent_charge,0) parent_charge,
 coalesce(i.tamat_known,0) tamat,coalesce(i.welfare_known,0) welfare,
 coalesce(i.parent_collectible,0)+coalesce(i.tamat_known,0)+coalesce(i.welfare_known,0) external_income,
 CASE WHEN u.unit_type='DAYCARE' THEN coalesce(e.modeled_overhead,0) ELSE 0 END internal_expense,
 CASE WHEN u.unit_type='DEVELOPMENT' THEN NULL ELSE e.modeled_expense END expense_forecast,
 CASE WHEN u.unit_type='DEVELOPMENT' THEN 0 ELSE e.modeled_payroll END payroll_forecast,
 i.missing_parent_projection,i.missing_tamat_projection,i.unverified_placement_count,
 'PROJECTED_KNOWN_COMPONENTS_NOT_APPROVED_BUDGET' basis
 FROM future_months m CROSS JOIN units u LEFT JOIN expense_model e USING(allocation_unit_id)
 LEFT JOIN income_model i ON i.mo=m.mo AND i.unit=u.allocation_unit_id
), all_months AS MATERIALIZED (
 SELECT reporting_month,allocation_unit_id,unit_name,unit_type,'ACTUAL' row_type,external_income,known_income,
 known_expense expense,internal_expense,payroll,office_development,
 CASE WHEN unit_type='DEVELOPMENT' THEN known_expense ELSE office_development END development_expense,
 CASE WHEN unit_type='DEVELOPMENT' THEN bank_payment ELSE office_development_paid END development_paid
 FROM hm UNION ALL
 SELECT reporting_month,allocation_unit_id,unit_name,unit_type,'FORECAST',external_income,external_income,
 expense_forecast,internal_expense,payroll_forecast,0,CASE WHEN unit_type='DEVELOPMENT' THEN NULL ELSE 0 END,NULL FROM future
), yearly_units AS (
 SELECT allocation_unit_id,unit_name,unit_type,
 sum(external_income) filter(where row_type='ACTUAL') actual_income,
 sum(expense) filter(where row_type='ACTUAL') actual_expenses,
 sum(internal_expense) filter(where row_type='ACTUAL') actual_internal_overhead,
 sum(external_income) filter(where row_type='FORECAST') forecast_income,
 sum(expense) filter(where row_type='FORECAST') forecast_known_expenses,
 sum(internal_expense) filter(where row_type='FORECAST') forecast_internal_overhead,
 sum(development_expense) filter(where row_type='ACTUAL') actual_development_recognized,
 sum(development_paid) filter(where row_type='ACTUAL') actual_development_paid,
 sum(external_income-coalesce(expense,0)+coalesce(internal_expense,0)) filter(where row_type='ACTUAL') actual_external_result,
 sum(external_income-coalesce(expense,0)+coalesce(internal_expense,0)) projected_known_external_result
 FROM all_months GROUP BY 1,2,3
), yearly_split AS (
 SELECT
 coalesce(sum(external_income) filter(where row_type='ACTUAL'),0) actual_external_income,
 coalesce(sum(expense-coalesce(internal_expense,0)) filter(where row_type='ACTUAL'),0) actual_external_expense,
 coalesce(sum(external_income) filter(where row_type='FORECAST'),0) forecast_known_income,
 coalesce(sum(expense-coalesce(internal_expense,0)) filter(where row_type='FORECAST'),0) forecast_known_external_expense,
 coalesce(sum(external_income-coalesce(expense,0)+coalesce(internal_expense,0)) filter(where row_type='ACTUAL' and unit_type='DAYCARE'),0) actual_daycare_profit_before_office,
 coalesce(sum(external_income-coalesce(expense,0)+coalesce(internal_expense,0)) filter(where row_type='FORECAST' and unit_type='DAYCARE'),0) forecast_daycare_profit_before_office,
 coalesce(sum(expense-office_development) filter(where row_type='ACTUAL' and unit_type='OFFICE'),0) actual_office_operating_expenses,
 coalesce(sum(expense) filter(where row_type='FORECAST' and unit_type='OFFICE'),0) forecast_office_operating_expenses,
 coalesce(sum(development_expense) filter(where row_type='ACTUAL'),0) development_recognized_to_date,
 coalesce(sum(development_paid) filter(where row_type='ACTUAL'),0) development_bank_paid_to_date,
 coalesce(sum(internal_expense) filter(where row_type='ACTUAL'),0) actual_eliminated_overhead
 FROM all_months
), august AS (
 SELECT f.allocation_unit_id,f.unit_name,f.unit_type,f.expense_forecast,f.parent_tuition,f.tamat,f.welfare,f.external_income,
 f.expense_forecast-f.external_income AS funding_gap,
 CASE WHEN f.expense_forecast IS NOT NULL THEN greatest(0,f.expense_forecast-f.external_income) END target_reserve
 FROM future f WHERE reporting_month=p_end
), august_total AS (
 SELECT sum(expense_forecast) known_august_expense_including_internal,sum(external_income) known_august_income,
 sum(parent_tuition) ganon_and_other_12_payment_parent_income,sum(tamat) tamat,sum(welfare) welfare,
 greatest(0,sum(coalesce(expense_forecast,0)-coalesce(f.internal_expense,0)-external_income)) target_reserve
 FROM future f WHERE f.reporting_month=p_end
), cf_month AS (
 SELECT reporting_month, sum(external_income) income,sum(known_expense- coalesce(internal_expense,0)) expense,
 'R04_MANAGERIAL_NOT_BANK_VERIFIED' basis FROM c GROUP BY 1
 UNION ALL
 SELECT f.reporting_month,sum(f.external_income),sum(coalesce(f.expense_forecast,0)-coalesce(f.internal_expense,0)-coalesce(f.payroll_forecast,0)
 + CASE WHEN f.reporting_month=(select next_month from settings) THEN coalesce((select h.payroll from h where h.reporting_month=p_as_of and h.allocation_unit_id=f.allocation_unit_id),0) ELSE coalesce(f.payroll_forecast,0) END),
 'FORECAST_SAME_MONTH_INCOME_AND_NONPAYROLL_PAYROLL_PLUS_ONE_MONTH'
 FROM future f GROUP BY 1
), cf AS (
 SELECT *,income-expense monthly_net,sum(income-expense) over(order by reporting_month) zero_opening_running_balance FROM cf_month
), bank AS (
 SELECT count(*) active_accounts,count(s.bank_account_id) verified_accounts,
 CASE WHEN count(*)>0 AND count(s.bank_account_id)=count(*) THEN sum(s.actual_balance) END verified_balance,
 CASE WHEN count(*)>0 AND count(s.restricted_amount)=count(*) THEN sum(s.restricted_amount) END restricted_amount
 FROM public.bank_accounts a LEFT JOIN private.financial_forecast_bank_snapshots s
 ON s.bank_account_id=a.bank_account_id AND s.snapshot_date=(select next_month from settings) AND s.verification_status='VERIFIED'
 WHERE a.lifecycle_status='ACTIVE'
), commitment AS (
 SELECT (select count(*) from public.payment_requests where status='APPROVED') approved_payment_requests,
 (select coalesce(sum(amount),0) from public.payment_requests where status='APPROVED') known_approved_requests,
 (select count(*) from public.budget_actual_facts where lifecycle_status='APPROVED' and entry_type='EXPENSE' and settlement_status IN ('UNSETTLED','UNKNOWN')) unsettled_facts,
 (select coalesce(sum(amount),0) from public.budget_actual_facts where lifecycle_status='APPROVED' and entry_type='EXPENSE' and settlement_status IN ('UNSETTLED','UNKNOWN')) known_unsettled_facts
), child_history AS (
 SELECT child_id,sum(parent_matched-parent_refunds) received_parent,sum(tamat) posted_tamat,sum(welfare) posted_welfare,
 sum(parent_due) known_parent_due,sum(tariff) known_tariff_to_date FROM tuition GROUP BY 1
), child_future_totals AS (
 SELECT child_id,sum(parent_collectible) known_future_parent,sum(parent_charge) known_future_parent_charges,sum(tamat_known) known_future_tamat,sum(welfare_known) known_future_welfare
 FROM child_future GROUP BY 1
), child_annual AS (
 SELECT x.*,h.received_parent,h.posted_tamat,h.posted_welfare,h.known_parent_due,h.known_tariff_to_date,
 f.known_future_parent,f.known_future_parent_charges,f.known_future_tamat,f.known_future_welfare,
 h.received_parent+coalesce(f.known_future_parent,0) projected_known_parent,
 h.posted_tamat+h.posted_welfare+coalesce(f.known_future_tamat,0)+coalesce(f.known_future_welfare,0) projected_known_state,
 CASE WHEN x.parent_installments=12 AND x.daycare_code='DC-GANON' THEN x.tariff*12 END annual_tariff_confirmed_12_payment,
 x.tariff*12 annual_tariff_reference_if_economic_monthly,
 CASE WHEN x.parent_installments=11 THEN x.tariff*11 END annual_tariff_reference_if_installment
 FROM child_model x LEFT JOIN child_history h USING(child_id) LEFT JOIN child_future_totals f USING(child_id)
), child_quality AS (
 SELECT count(*) child_rows,count(*) filter(where active_placement) known_active_placements,
 count(*) filter(where tamat_monthly_known IS NOT NULL and daycare_code<>'DC-GANON') known_tamat_children,
 count(*) filter(where tamat_monthly_known>0) positive_tamat_children,
 count(*) filter(where tamat_monthly_known IS NULL and daycare_code<>'DC-GANON') missing_tamat_children,
 count(*) filter(where verified_current_charge IS NULL) missing_verified_parent_charges,
 count(*) filter(where NOT active_placement) unverified_placement_children,
 count(*) filter(where tariff IS NULL) missing_tariff_children
 FROM child_model
)
SELECT jsonb_build_object(
 'engine_version','FINANCIAL_FORECAST_ENGINE_V1_PREVIEW','as_of_month',p_as_of,'school_year_start',p_start,'school_year_end_month',p_end,
 'scope_unit',p_unit,'scenario',p_scenario,'balance_basis',p_balance_basis,'mode',p_mode,
 'assumptions',jsonb_build_object('parent_forecast','LATEST_VERIFIED_CHILD_CHARGE_TIMES_OBSERVED_COLLECTION_RATIO; 11_PAYMENT_PARENT_ZERO_AUGUST; 12_PAYMENT_GANON_CONTINUES',
 'tamat_forecast','LATEST_EXPLICIT_FULL_MONTH_ENTITLEMENT_ONLY; NO_UNAPPROVED_GRADE_UPLIFT',
 'welfare_forecast','LATEST_POSTED_CHILD_AMOUNT_WITH_END_DATE',
 'expenses','AVERAGE_HISTORICAL_PAYROLL; BASE_MAX_AVERAGE_ACTUAL_OR_BUDGET_NONPAYROLL; CONSERVATIVE_INCLUDES_MAX_OBSERVED; OPTIMISTIC_AVERAGE_ACTUAL',
 'future_development','UNKNOWN_NOT_ZERO; HISTORICAL_PAID_AND_RECOGNIZED_SEPARATE',
 'annual_tariff','NOT_RESOLVED_FOR_11_PAYMENT_DAYCARES; BOTH_REFERENCE_BASES_ONLY',
 'forecast_retro_and_parent_refunds','NOT_QUANTIFIED; NO_UNAPPROVED_GRADE_CHANGE_REVENUE',
 'august_special_payroll_and_activity','NOT_YET_MODELED; MONTHLY_AVERAGE_PROXY',
 'cashflow','R04_MANAGERIAL_PROXY; FUTURE_PAYROLL_PAID_NEXT_MONTH; INCOME_AND_NONPAYROLL_SAME_MONTH_ASSUMPTION',
 'commitments','KNOWN_SOURCE_TOTALS_SHOWN_SEPARATELY_NOT_DEDUCTED_TWICE; NOT_RECONCILED_TO_FORECAST',
 'source_lineage','R03/R04; canonical child-month tuition provider; posted government entitlement; no source writes'),
 'quality',(select to_jsonb(q) from child_quality q)||jsonb_build_object(
 'economic_history_complete',p_economic->'totals'->'complete','cash_history_complete',p_cash->'totals'->'complete',
 'bank_coverage_verified',false,'commitment_register_complete',false,'forecast_complete',false,
 'forecast_retro_net',null,'actual_reserved_amount',null,'actual_free_cash',null,
 'as_of_is_closed_month_input',true),
 'R10',(select to_jsonb(y)||jsonb_build_object(
 'actual_operating_profit_before_development',actual_daycare_profit_before_office-actual_office_operating_expenses,
 'actual_organization_result',actual_external_income-actual_external_expense,
 'forecast_year_daycare_profit_before_office',actual_daycare_profit_before_office+forecast_daycare_profit_before_office,
 'forecast_year_operating_profit_before_development',actual_daycare_profit_before_office+forecast_daycare_profit_before_office-actual_office_operating_expenses-forecast_office_operating_expenses,
 'forecast_year_known_result_after_recognized_development',actual_external_income-actual_external_expense+forecast_known_income-forecast_known_external_expense,
 'forecast_year_final_profit',null,
 'units',(select coalesce(jsonb_agg(to_jsonb(u) order by unit_name),'[]') from yearly_units u)) from yearly_split y),
 'R09',jsonb_build_object(
 'august',(select to_jsonb(a)||jsonb_build_object('known_august_expense_consolidated',a.known_august_expense_including_internal-coalesce((select sum(internal_expense) from future where reporting_month=p_end),0),'monthly_target',round(a.target_reserve/11,2),'target_accumulated_by_as_of',round(a.target_reserve*least(11,(select elapsed from settings))/11,2),'units',(select coalesce(jsonb_agg(to_jsonb(u) order by unit_name),'[]') from august u)) from august_total a),
 'legacy_calculated_reserve_reference',(select sum(august_reserve) from h),
 'actual_reserve_held',null,'actual_reserve_shortfall',null,'required_remaining_monthly_contribution',null,
 'bank',(select to_jsonb(b)||jsonb_build_object('snapshot_date',(select next_month from settings),'selected_opening_balance',CASE WHEN p_balance_basis='ZERO' THEN 0::numeric WHEN p_unit IS NULL THEN verified_balance END,'available_bank_balance',CASE WHEN p_unit IS NULL AND verified_balance IS NOT NULL AND restricted_amount IS NOT NULL THEN verified_balance-restricted_amount END) from bank b),
 'known_commitments',(select to_jsonb(k) from commitment k),
 'cashflow_months',(select coalesce(jsonb_agg(to_jsonb(z) order by reporting_month),'[]') from cf z),
 'zero_basis_as_of',(select zero_opening_running_balance from cf where reporting_month=p_as_of),
 'zero_basis_min_future_balance',(select min(zero_opening_running_balance) from cf where reporting_month>p_as_of),
 'zero_basis_end_balance',(select zero_opening_running_balance from cf where reporting_month=p_end),
 'august_payroll_due_next_september',(select sum(payroll_forecast) from future where reporting_month=p_end),
 'actual_free_cash_for_new_investments',null,
 'status','INDICATIVE_FORECAST_NOT_VERIFIED_AVAILABLE_CASH'),
 'monthly_actual_and_forecast',CASE WHEN p_mode IN ('detailed','audit') THEN (select coalesce(jsonb_agg(to_jsonb(m) order by reporting_month,unit_name),'[]') from all_months m) END,
 'forecast_expense_categories',CASE WHEN p_mode IN ('detailed','audit') THEN (select coalesce(jsonb_agg(to_jsonb(l) order by allocation_unit_id,category),'[]') from lines_model l) END,
 'forecast_income_months',CASE WHEN p_mode IN ('detailed','audit') THEN (select coalesce(jsonb_agg(to_jsonb(i) order by mo,unit),'[]') from income_model i) END,
 'child_annual_detail',CASE WHEN p_mode='audit' THEN (select coalesce(jsonb_agg(to_jsonb(x) order by child_id),'[]') from child_annual x) END,
 'reconciliation',jsonb_build_object('economic_actual_expected_balance',CASE WHEN p_unit IS NULL THEN p_economic->'totals'->'balance' END,'economic_actual_computed_balance',(select actual_external_income-actual_external_expense from yearly_split),
 'economic_actual_difference',CASE WHEN p_unit IS NULL THEN (select actual_external_income-actual_external_expense from yearly_split)-(p_economic->'totals'->>'balance')::numeric END,
 'cash_actual_expected_balance',CASE WHEN p_unit IS NULL THEN p_cash->'totals'->'balance' END,
 'cash_actual_computed_balance',(select sum(income-expense) from cf where reporting_month<=p_as_of),
 'cash_actual_difference',CASE WHEN p_unit IS NULL THEN (select sum(income-expense) from cf where reporting_month<=p_as_of)-(p_cash->'totals'->>'balance')::numeric END)
);
$f$;
REVOKE ALL ON FUNCTION private.portal_financial_forecast_engine_v1(date,date,date,uuid,text,text,text,jsonb,jsonb) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.portal_mcp_financial_forecast_report(
 p_report_id text,p_school_year text,p_as_of_month date,p_allocation_unit_id uuid DEFAULT NULL,
 p_balance_basis text DEFAULT 'ZERO',p_scenario text DEFAULT 'BASE',p_mode text DEFAULT 'summary'
) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO 'pg_catalog','public','private','pg_temp'
AS $f$
DECLARE yr_start date; yr_end date; e jsonb; c jsonb; j jsonb;
BEGIN
 PERFORM private.portal_require_action('DATA.READ');
 IF NOT EXISTS(SELECT 1 FROM public.portal_role_assignments ra JOIN public.portal_roles r USING(role_code)
 WHERE ra.user_id=auth.uid() AND ra.role_code='DIRECTOR' AND r.is_active AND ra.revoked_at IS NULL AND ra.valid_from<=now() AND (ra.valid_until IS NULL OR ra.valid_until>now()))
 THEN RAISE EXCEPTION 'Director authorization required' USING ERRCODE='42501'; END IF;
 IF p_report_id IS NULL OR p_report_id NOT IN ('R09','R10') OR p_balance_basis IS NULL OR p_balance_basis NOT IN ('ZERO','ACTUAL')
 OR p_scenario IS NULL OR p_scenario NOT IN ('BASE','CONSERVATIVE','OPTIMISTIC') OR p_mode IS NULL OR p_mode NOT IN ('summary','detailed','audit')
 THEN RAISE EXCEPTION 'Invalid forecast request' USING ERRCODE='22023'; END IF;
 SELECT start_date,date_trunc('month',end_date)::date INTO yr_start,yr_end FROM public.school_years
 WHERE school_year_code=p_school_year OR school_year_code='SY-'||p_school_year;
 IF yr_start IS NULL OR extract(month from yr_start)<>9 OR yr_end<>(yr_start+interval '11 months')::date
 OR p_as_of_month IS NULL OR p_as_of_month<>date_trunc('month',p_as_of_month)::date OR p_as_of_month NOT BETWEEN yr_start AND yr_end
 OR p_as_of_month>=date_trunc('month',current_date)::date
 THEN RAISE EXCEPTION 'Expected a completed school-year month, September-August' USING ERRCODE='22023'; END IF;
 IF p_allocation_unit_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.allocation_units WHERE allocation_unit_id=p_allocation_unit_id)
 THEN RAISE EXCEPTION 'Unknown allocation unit' USING ERRCODE='22023'; END IF;
 e:=public.portal_mcp_monthly_financial_report(yr_start,p_as_of_month,NULL,'profit_loss','detailed');
 c:=public.portal_mcp_monthly_financial_report(yr_start,p_as_of_month,NULL,'cashflow','summary');
 j:=private.portal_financial_forecast_engine_v1(yr_start,p_as_of_month,yr_end,p_allocation_unit_id,p_balance_basis,p_scenario,p_mode,e,c);
 RETURN (j-'R09'-'R10')||jsonb_build_object('report_id',p_report_id,'report',j->p_report_id);
END
$f$;
REVOKE ALL ON FUNCTION public.portal_mcp_financial_forecast_report(text,text,date,uuid,text,text,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.portal_mcp_financial_forecast_report(text,text,date,uuid,text,text,text) TO authenticated,service_role;
COMMENT ON FUNCTION public.portal_mcp_financial_forecast_report(text,text,date,uuid,text,text,text) IS 'Director-only read-only R09/R10 preview. Shared forecast engine; missing actual liquidity, commitments and unapproved adjustments remain explicit. Not yet an active report registry route.';

