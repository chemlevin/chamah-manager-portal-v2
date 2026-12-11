-- Public schema-only replay variant. Exact executed migration and private data remain in the protected Production migration history. Do not reapply to Production.
CREATE TABLE private.financial_forecast_management_inputs (
 school_year_start date NOT NULL, as_of_month date NOT NULL, reported_on date NOT NULL,
 cycle_balance numeric NOT NULL CHECK(cycle_balance>=0),
 pending_payments_low numeric NOT NULL CHECK(pending_payments_low>=0),
 pending_payments_high numeric NOT NULL CHECK(pending_payments_high>=pending_payments_low),
 risk_low numeric NOT NULL CHECK(risk_low>=0),risk_high numeric NOT NULL CHECK(risk_high>=risk_low),
 source_reference text NOT NULL, PRIMARY KEY(school_year_start,as_of_month)
);
ALTER TABLE private.financial_forecast_management_inputs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.financial_forecast_management_inputs FROM PUBLIC,anon,authenticated,service_role;
-- Private production management input seed omitted from public source; restore through authorized private data process.

CREATE FUNCTION private.portal_forecast_management_bridge_v1(p_start date,p_as_of date,p_unit uuid,p_scenario text,p_report text,j jsonb,e jsonb,c jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO 'pg_catalog','public','private','pg_temp' AS $f$
DECLARE ep numeric; cp numeric; ei numeric; ee numeric; ci numeric; ce numeric; bc numeric; bd numeric; bn numeric; ob numeric; cb numeric; oc int; cc int; ac int; verified int; change numeric; ri numeric; pay numeric; risk numeric; m private.financial_forecast_management_inputs%rowtype; aug jsonb; p jsonb; liquidity numeric; fci numeric; fce numeric; fni numeric; fne numeric; projection numeric; bridge jsonb; summary jsonb; closing_date date;
BEGIN
 aug:=j->'R09'->'august'; p:=j->'R10'; closing_date:=(p_as_of+interval '1 month')::date;
 ep:=(p->>'actual_organization_result')::numeric;
 fni:=(p->>'forecast_known_income')::numeric; fne:=(p->>'forecast_known_external_expense')::numeric;
 SELECT sum((x->>'income')::numeric),sum((x->>'expense')::numeric) INTO fci,fce FROM jsonb_array_elements(j->'R09'->'cashflow_months') x WHERE (x->>'reporting_month')::date>p_as_of;
 bridge:=jsonb_build_object('economic_result_to_date',ep,'annual_known_economic_result',(p->>'forecast_year_known_result_after_recognized_development')::numeric,'future_economic_income',fni,'future_economic_expense',fne,'future_economic_net',fni-fne,'future_managerial_cash_income',fci,'future_managerial_cash_expense',fce,'future_managerial_cash_net',fci-fce,'future_timing_difference',(fci-fce)-(fni-fne),'august_already_in_annual_profit',true,'reserve_is_not_expense',true);
 IF p_unit IS NULL THEN
  ei:=(e->'totals'->>'external_income')::numeric; ee:=(e->'totals'->>'external_expense')::numeric; ci:=(c->'totals'->>'external_income')::numeric; ce:=(c->'totals'->>'external_expense')::numeric; cp:=ci-ce;
  SELECT count(*) INTO ac FROM public.bank_accounts WHERE lifecycle_status='ACTIVE';
  SELECT count(*),sum(s.actual_balance) INTO oc,ob FROM private.financial_forecast_bank_snapshots s JOIN public.bank_accounts b USING(bank_account_id) WHERE b.lifecycle_status='ACTIVE' AND s.snapshot_date=p_start;
  SELECT count(*),sum(s.actual_balance),count(*) FILTER(WHERE verification_status='VERIFIED') INTO cc,cb,verified FROM private.financial_forecast_bank_snapshots s JOIN public.bank_accounts b USING(bank_account_id) WHERE b.lifecycle_status='ACTIVE' AND s.snapshot_date=closing_date;
  IF oc<>ac OR ac=0 THEN ob:=NULL; END IF; IF cc<>ac OR ac=0 THEN cb:=NULL; END IF;
  change:=cb-ob;
  SELECT coalesce(sum(t.amount) FILTER(WHERE t.amount>0),0),coalesce(sum(-t.amount) FILTER(WHERE t.amount<0),0) INTO bc,bd FROM public.bank_transactions t JOIN public.bank_accounts b USING(bank_account_id) WHERE b.lifecycle_status='ACTIVE' AND t.transaction_date>=p_start AND t.transaction_date<closing_date;
  bn:=bc-bd;
  bridge:=bridge||jsonb_build_object('economic_income',ei,'economic_expense',ee,'managerial_cash_income',ci,'managerial_cash_expense',ce,'managerial_partial_cash_net',cp,'income_timing_adjustment',ci-ei,'expense_timing_adjustment',ee-ce,'managerial_cash_complete',coalesce((c->'totals'->>'complete')::boolean,false),'imported_bank_credit',bc,'imported_bank_debit',bd,'imported_bank_net',bn,'bank_vs_managerial_income_difference',bc-ci,'bank_vs_managerial_outflow_difference',bd-ce,'bank_vs_economic_unexplained_net',bn-ep,'director_reported_opening_balance',ob,'director_reported_closing_balance',cb,'director_reported_bank_change',change,'snapshot_vs_imported_movements',change-bn,'economic_to_reported_bank_difference',change-ep,'snapshot_status',CASE WHEN cc=ac AND verified=ac AND ac>0 THEN 'VERIFIED_CLOSING_ONLY' ELSE 'DIRECTOR_REPORTED_DRAFT_OR_MISSING' END,'status','UNRECONCILED_CLASSIFICATION_AND_TIMING','bank_difference_is_not_assumed_expense',true);
  SELECT * INTO m FROM private.financial_forecast_management_inputs WHERE school_year_start=p_start AND as_of_month=p_as_of;
  IF FOUND THEN
   pay:=CASE p_scenario WHEN 'OPTIMISTIC' THEN m.pending_payments_low WHEN 'CONSERVATIVE' THEN m.pending_payments_high ELSE (m.pending_payments_low+m.pending_payments_high)/2 END;
   risk:=CASE p_scenario WHEN 'OPTIMISTIC' THEN m.risk_low WHEN 'CONSERVATIVE' THEN m.risk_high ELSE (m.risk_low+m.risk_high)/2 END;
   liquidity:=m.cycle_balance-pay-ob-(aug->>'target_accumulated_by_as_of')::numeric-risk;
  END IF;
 END IF;
 IF p_report='R09' THEN
  summary:=jsonb_build_object('actual_economic_result',ep,'bank_change_to_closed_month',change,'august_expense',aug->'known_august_expense_consolidated','august_income',aug->'known_august_income','august_reserve_required',aug->'target_reserve','monthly_reserve_target',aug->'monthly_target','accumulated_reserve_target',aug->'target_accumulated_by_as_of','reported_cycle_balance',m.cycle_balance,'reported_on',m.reported_on,'estimated_pending_payments',pay,'prior_year_opening_excluded',ob,'estimated_current_year_cash_after_pending',m.cycle_balance-pay-ob,'risk_reserve_assumption',risk,'indicative_cash_after_reserves',liquidity,'verified_free_cash',NULL,'annual_known_economic_result',p->'forecast_year_known_result_after_recognized_development','status','ESTIMATE_ONLY_NOT_SPENDABLE_CONFIRMED','cycle_basis',m.source_reference,'unreconciled_difference',change-ep);
 ELSE
  summary:=jsonb_build_object('daycare_profit_before_office',p->'actual_daycare_profit_before_office','office_operating_expense',p->'actual_office_operating_expenses','operating_profit_before_development',p->'actual_operating_profit_before_development','recognized_development',p->'development_recognized_to_date','actual_organization_result',p->'actual_organization_result','annual_income_known', (p->>'actual_external_income')::numeric+fni,'annual_expense_known',(p->>'actual_external_expense')::numeric+fne,'annual_profit_before_development',p->'forecast_year_operating_profit_before_development','annual_known_result',p->'forecast_year_known_result_after_recognized_development','final_annual_profit',p->'forecast_year_final_profit','risk_reserve_information_only',risk,'bank_change_to_closed_month',change,'unreconciled_difference',change-ep,'status','PARTIAL_FORECAST_NOT_FINAL');
 END IF;
 RETURN jsonb_build_object('management_summary',summary,'profit_to_cash_bridge',bridge);
END
$f$;
REVOKE ALL ON FUNCTION private.portal_forecast_management_bridge_v1(date,date,uuid,text,text,jsonb,jsonb,jsonb) FROM PUBLIC,anon,authenticated,service_role;
DO $patch$
DECLARE src text;
BEGIN
 SELECT pg_get_functiondef('public.portal_mcp_financial_forecast_report(text,text,date,uuid,text,text,text)'::regprocedure) INTO src;
 IF md5(src)<>'38599c4dea322f530f4a0117ead7e8cc' THEN RAISE EXCEPTION 'Unexpected RPC version'; END IF;
 src:=replace(src,'''report'',(j->p_report_id)||jsonb_build_object','''report'',(j->p_report_id)||private.portal_forecast_management_bridge_v1(yr_start,p_as_of_month,p_allocation_unit_id,p_scenario,p_report_id,j,e,c)||jsonb_build_object');
 IF strpos(src,'portal_forecast_management_bridge_v1')=0 THEN RAISE EXCEPTION 'Patch failed'; END IF;
 EXECUTE src;
END
$patch$;
INSERT INTO public.report_registry_revisions(registry_name,registry_version,lifecycle_status) VALUES('REPORT_REGISTRY','1.3.0','DRAFT');
INSERT INTO public.report_registry_entries(registry_name,registry_version,report_id,report_number,hebrew_name,aliases,tool_name,fixed_parameters,supported_modes,mandatory_protocol,presentation_rules,interpretation_rules,authorization_policy,lifecycle_status)
SELECT registry_name,'1.3.0',report_id,report_number,hebrew_name,aliases,tool_name,fixed_parameters,supported_modes,
 CASE WHEN report_id IN ('R09','R10') THEN mandatory_protocol||jsonb_build_object('default_display','management_summary only; selected daycare summary in R10; one internal retro info row; detail and profit_to_cash_bridge only on explicit request','quality','Do not present indicative liquidity or annual partial forecast as confirmed; bank bridge unresolved and annual missing inputs remain explicit.') ELSE mandatory_protocol END,
 CASE report_id WHEN 'R09' THEN '["Default concise: August expense, income, total reserve, monthly reserve and accrued target; current-year cash after pending payments, separate risk reserve, indicative remaining cash and one brief status. Show no monthly series or transaction details unless asked.","Expanded staffing retro one separate Director-only information row; recognized zero. Never present cash estimate as verified or deduct August reserve twice."]'::jsonb WHEN 'R10' THEN '["Default concise: daycare profit to date and annual projection by daycare; office, development, organization actual result and known annual result; one brief quality status. No transaction details or monthly series unless asked.","Expanded staffing retro one separate Director-only information row; recognized zero. Compare to R09 using shared profit_to_cash_bridge only when requested; reserve is not expense."]'::jsonb ELSE presentation_rules END,
 interpretation_rules,authorization_policy,lifecycle_status FROM public.report_registry_entries WHERE registry_name='REPORT_REGISTRY' AND registry_version='1.2.0';
