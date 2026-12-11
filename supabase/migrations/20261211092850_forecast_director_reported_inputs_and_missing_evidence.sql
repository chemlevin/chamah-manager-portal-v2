-- Public schema-only replay variant. Exact executed migration and private data remain in the protected Production migration history. Do not reapply to Production.
ALTER TABLE private.financial_forecast_management_inputs ADD COLUMN IF NOT EXISTS director_declarations jsonb NOT NULL DEFAULT '{}'::jsonb;
-- Private production management declarations omitted from public source; restore through authorized private data process.

ALTER TABLE private.financial_forecast_bank_snapshots ADD COLUMN IF NOT EXISTS director_input_status text NOT NULL DEFAULT 'UNREVIEWED' CHECK(director_input_status IN ('UNREVIEWED','DIRECTOR_REPORTED_FOR_MANAGEMENT'));
-- Private production snapshot data updates omitted from public source; restore through authorized private data process.

CREATE FUNCTION private.portal_forecast_management_input_status_v1(p_start date,p_as_of date,p_unit uuid)
RETURNS jsonb LANGUAGE sql STABLE SET search_path TO 'pg_catalog','public','private','pg_temp' AS $f$
WITH inputs AS (SELECT director_declarations FROM private.financial_forecast_management_inputs WHERE school_year_start=p_start AND as_of_month=p_as_of),
snapshots AS (SELECT snapshot_date,count(*) FILTER(WHERE director_input_status='DIRECTOR_REPORTED_FOR_MANAGEMENT') director_reported_count,count(*) FILTER(WHERE verification_status='VERIFIED') bank_verified_count,sum(actual_balance) FILTER(WHERE director_input_status='DIRECTOR_REPORTED_FOR_MANAGEMENT') director_reported_total FROM private.financial_forecast_bank_snapshots s JOIN public.bank_accounts b USING(bank_account_id) WHERE b.lifecycle_status='ACTIVE' AND snapshot_date IN (p_start,(p_as_of+interval '1 month')::date) GROUP BY 1),
prior_payroll AS (SELECT count(*) n FROM public.payroll_records WHERE payroll_month=(p_start-interval '1 month')::date),
internal_tx AS (SELECT t.bank_transaction_id,t.amount,t.transaction_date, max(c.source_classification->>'extended_description') extended_description FROM public.bank_transactions t JOIN public.bank_accounts b USING(bank_account_id) JOIN public.bank_transaction_contexts c USING(bank_transaction_id) WHERE b.lifecycle_status='ACTIVE' AND t.transaction_date>=p_start AND t.transaction_date<(p_as_of+interval '1 month')::date AND c.source_classification->>'resolution_type'='INTERNAL_TRANSFER_INFORMATION_ONLY' GROUP BY 1,2,3),
dest AS (SELECT *,substring(extended_description from '[0-9]{9}$') destination_account FROM internal_tx),
scope AS (SELECT *,CASE WHEN destination_account IS NULL THEN 'DESTINATION_NOT_RECORDED' WHEN EXISTS(SELECT 1 FROM public.bank_accounts b WHERE b.lifecycle_status='ACTIVE' AND regexp_replace(coalesce(b.source_account_number,b.account_identifier_masked,''),'[^0-9]','','g') LIKE '%'||destination_account) THEN 'DESTINATION_ACCOUNT_IN_SCOPE_NOT_MATCHED' ELSE 'DESTINATION_ACCOUNT_NOT_IN_ACTIVE_REGISTER' END destination_status FROM dest)
SELECT CASE WHEN p_unit IS NOT NULL THEN NULL ELSE jsonb_build_object('director_declarations',(SELECT director_declarations FROM inputs),
 'snapshot_status',coalesce((SELECT jsonb_agg(to_jsonb(s) ORDER BY snapshot_date) FROM snapshots s),'[]'::jsonb),
 'prior_work_month_payroll_present',(SELECT n>0 FROM prior_payroll),
 'transfer_destination_status',coalesce((SELECT jsonb_agg(to_jsonb(x) ORDER BY destination_status) FROM (SELECT destination_status,count(*) movements,sum(amount) net FROM scope GROUP BY 1) x),'[]'::jsonb),
 'classification_is_not_payment_matching',true,'required_next_evidence','Prior work month payroll; receiving-account scope and matching credits for internal transfers; bank closing statement after pending payments; remaining credit/payment reconciliation. No invented balance or bank verification.') END;
$f$;
REVOKE ALL ON FUNCTION private.portal_forecast_management_input_status_v1(date,date,uuid) FROM PUBLIC,anon,authenticated,service_role;
DO $patch$ DECLARE src text; BEGIN
 SELECT pg_get_functiondef('public.portal_mcp_financial_forecast_report(text,text,date,uuid,text,text,text)'::regprocedure) INTO src;
 IF md5(src)<>'86a0983b1d01c89bcba3e078ca1145ea' THEN RAISE EXCEPTION 'Unexpected RPC version'; END IF;
 src:=replace(src,'''classified_bank_bridge'',private.portal_forecast_bank_classified_bridge_v1','''management_input_status'',private.portal_forecast_management_input_status_v1(yr_start,p_as_of_month,p_allocation_unit_id),''classified_bank_bridge'',private.portal_forecast_bank_classified_bridge_v1');
 IF strpos(src,'portal_forecast_management_input_status_v1')=0 THEN RAISE EXCEPTION 'Patch failed'; END IF;
 EXECUTE src;
END $patch$;
