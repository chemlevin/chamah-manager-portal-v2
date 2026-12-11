CREATE FUNCTION private.portal_forecast_bank_classified_bridge_v1(p_start date,p_as_of date,p_unit uuid,e jsonb)
RETURNS jsonb LANGUAGE sql STABLE SET search_path TO 'pg_catalog','public','private','pg_temp' AS $f$
WITH tx AS (
 SELECT t.bank_transaction_id,t.amount,t.movement_type,
 coalesce(string_agg(DISTINCT c.source_classification->>'resolution_type',','),'NONE') resolution,
 coalesce(string_agg(DISTINCT c.budget_category_label,','),'') cat,
 bool_and(coalesce(c.budget_month<p_start,false)) all_prior
 FROM public.bank_transactions t JOIN public.bank_accounts b USING(bank_account_id)
 LEFT JOIN public.bank_transaction_contexts c USING(bank_transaction_id)
 WHERE p_unit IS NULL AND b.lifecycle_status='ACTIVE' AND t.transaction_date>=p_start AND t.transaction_date<(p_as_of+interval '1 month')::date
 GROUP BY 1,2,3
), buckets AS (
 SELECT *,CASE
 WHEN resolution='INTERNAL_TRANSFER_INFORMATION_ONLY' THEN 'INTERNAL_TRANSFER'
 WHEN resolution='OFFSET_PAIR' THEN 'OFFSET_PAIR'
 WHEN amount<0 AND (resolution IN ('PRIOR_YEAR_INFORMATION_ONLY','HISTORICAL_DEBT_INFORMATION_ONLY','PRIOR_YEAR_PARENT_REFUND_INFORMATION_ONLY') OR all_prior) THEN 'PRIOR_YEAR'
 WHEN amount<0 AND (resolution IN ('PAYROLL_INFORMATION_ONLY','PENSION_INFORMATION_ONLY','PAYROLL_AND_BENEFITS_INFORMATION_ONLY','PAYROLL_TAX_INFORMATION_ONLY','NATIONAL_INSURANCE_INFORMATION_ONLY') OR (resolution='NONE' AND (cat='שכר צוות' OR movement_type='שכר'))) THEN 'PAYROLL'
 WHEN amount>0 AND resolution='INFORMATION_ONLY' THEN 'OTHER_INFO_CREDIT'
 WHEN amount>0 THEN 'OTHER_CREDIT'
 WHEN resolution IN ('PARENT_REFUND_INFORMATION_ONLY','PARENT_MASAV_INFORMATION_ONLY') OR cat='החזרות מס״ב' THEN 'PARENT_REFUNDS_RETURNS'
 ELSE 'OTHER_DEBIT' END bucket FROM tx
), sums AS (
 SELECT count(*) n,coalesce(sum(amount),0) bank_net,
 coalesce(sum(amount) FILTER(WHERE amount>0),0) credits,
 coalesce(sum(-amount) FILTER(WHERE bucket='PAYROLL'),0) payroll_cash,
 coalesce(sum(-amount) FILTER(WHERE bucket='PRIOR_YEAR'),0) prior_cash,
 coalesce(sum(-amount) FILTER(WHERE bucket='INTERNAL_TRANSFER'),0) internal_net_out,
 coalesce(sum(-amount) FILTER(WHERE bucket='PARENT_REFUNDS_RETURNS'),0) refunds,
 coalesce(sum(-amount) FILTER(WHERE bucket='OTHER_DEBIT'),0) other_debits,
 coalesce(sum(-amount) FILTER(WHERE bucket='OFFSET_PAIR' AND amount<0),0) offset_debits,
 coalesce(sum(amount) FILTER(WHERE bucket='OTHER_INFO_CREDIT'),0) info_credits FROM buckets
), vals AS (
 SELECT *, (e->'totals'->>'external_income')::numeric economic_income,
 (e->'totals'->>'external_expense')::numeric economic_expense,
 (e->'totals'->>'payroll')::numeric economic_payroll FROM sums
), calc AS (
 SELECT *,economic_income-economic_expense profit,credits-economic_income credit_diff,
 economic_payroll-payroll_cash payroll_diff,economic_expense-economic_payroll-other_debits other_diff
 FROM vals
)
SELECT CASE WHEN p_unit IS NOT NULL OR n=0 THEN NULL ELSE jsonb_build_object(
 'status','BANK_AGGREGATE_BRIDGE_BALANCED_NOT_TRANSACTION_MATCHED',
 'scope','NETWORK_ONLY','bank_rows',n,'economic_profit',profit,'raw_bank_net',bank_net,
 'bank_credit_minus_economic_income',credit_diff,'information_only_credit_subset',info_credits,'remaining_credit_difference_unmatched',credit_diff-info_credits,
 'economic_payroll',economic_payroll,'bank_payroll_classified',payroll_cash,'payroll_difference',payroll_diff,
 'prior_year_bank_payments_nonpayroll_or_explicit_prior_classification',-prior_cash,'internal_net_outflow',-internal_net_out,
 'parent_refunds_and_returns_bank_outflow',-refunds,'economic_other_expense',economic_expense-economic_payroll,'other_bank_debits',other_debits,
 'other_expense_difference_unmatched',other_diff,'offset_pair_debits',-offset_debits,
 'computed_bank_net',profit+credit_diff+payroll_diff-prior_cash-internal_net_out-refunds+other_diff-offset_debits,
 'arithmetic_residual',bank_net-(profit+credit_diff+payroll_diff-prior_cash-internal_net_out-refunds+other_diff-offset_debits),
 'classification_basis','One transaction once; existing resolution_type, budget_month and legacy payroll label; prior-year classification takes precedence. Gross bank receipts compared to economic income; timing and exact receipt/payroll obligation matches not asserted.',
 'mixed_period_or_unclassified_debits_remain_in_other','true'::boolean,'does_not_change_financial_results',true) END FROM calc;
$f$;
REVOKE ALL ON FUNCTION private.portal_forecast_bank_classified_bridge_v1(date,date,uuid,jsonb) FROM PUBLIC,anon,authenticated,service_role;
DO $patch$ DECLARE src text; BEGIN
 SELECT pg_get_functiondef('public.portal_mcp_financial_forecast_report(text,text,date,uuid,text,text,text)'::regprocedure) INTO src;
 IF md5(src)<>'acc595c6d9dfc75a779375eca1196c34' THEN RAISE EXCEPTION 'Unexpected RPC version'; END IF;
 src:=replace(src,'''expanded_staffing_retro_information'',private.portal_expanded_staffing_retro_info_v1','''classified_bank_bridge'',private.portal_forecast_bank_classified_bridge_v1(yr_start,p_as_of_month,p_allocation_unit_id,e),''expanded_staffing_retro_information'',private.portal_expanded_staffing_retro_info_v1');
 IF strpos(src,'portal_forecast_bank_classified_bridge_v1')=0 THEN RAISE EXCEPTION 'Patch failed'; END IF;
 EXECUTE src;
END $patch$;
