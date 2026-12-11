-- Public schema-only replay variant. Exact executed migration and private data remain in the protected Production migration history. Do not reapply to Production.
CREATE TABLE private.financial_forecast_transfer_designations (
 bank_transaction_id uuid PRIMARY KEY REFERENCES public.bank_transactions(bank_transaction_id),
 source_amount numeric NOT NULL CHECK(source_amount<0),
 source_transaction_date date NOT NULL,
 designation text NOT NULL CHECK(designation IN ('OUTSIDE_DAYCARE_OPERATING_SCOPE','DONATION_OUTSIDE_DAYCARE_SCOPE')),
 source_reference text NOT NULL,
 recorded_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE private.financial_forecast_transfer_designations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.financial_forecast_transfer_designations FROM PUBLIC,anon,authenticated,service_role;
COMMENT ON TABLE private.financial_forecast_transfer_designations IS 'Director-confirmed cash scope only; not an economic expense or emergency reserve. Future reserve transfers require explicit separate designation and verified reserve account coverage; never infer from an internal transfer.';
-- Private production transaction designations omitted from public source; restore through authorized private data process.

DO $patch$
DECLARE src text; oldsrc text;
BEGIN
 SELECT pg_get_functiondef('private.portal_forecast_bank_classified_bridge_v1(date,date,uuid,jsonb)'::regprocedure) INTO src;
 oldsrc:=src;
 src:=replace(src,'SELECT *,CASE'||chr(10)||' WHEN resolution=''INTERNAL_TRANSFER_INFORMATION_ONLY'' THEN ''INTERNAL_TRANSFER''','SELECT tx.*,CASE'||chr(10)||' WHEN d.designation=''DONATION_OUTSIDE_DAYCARE_SCOPE'' THEN ''DONATION_OUTSIDE_SCOPE'''||chr(10)||' WHEN d.designation=''OUTSIDE_DAYCARE_OPERATING_SCOPE'' THEN ''INTERNAL_TRANSFER'''||chr(10)||' WHEN resolution=''INTERNAL_TRANSFER_INFORMATION_ONLY'' THEN ''INTERNAL_TRANSFER''');
 src:=replace(src,'ELSE ''OTHER_DEBIT'' END bucket FROM tx','ELSE ''OTHER_DEBIT'' END bucket FROM tx LEFT JOIN private.financial_forecast_transfer_designations d ON d.bank_transaction_id=tx.bank_transaction_id AND d.source_amount=tx.amount');
 src:=replace(src,'coalesce(sum(-amount) FILTER(WHERE bucket=''INTERNAL_TRANSFER''),0) internal_net_out,','coalesce(sum(-amount) FILTER(WHERE bucket=''INTERNAL_TRANSFER''),0) internal_net_out,'||chr(10)||' coalesce(sum(-amount) FILTER(WHERE bucket=''DONATION_OUTSIDE_SCOPE''),0) donation_out,');
 src:=replace(src,'''internal_net_outflow'',-internal_net_out,','''internal_net_outflow'',-internal_net_out,''donation_outside_daycare_scope'',-donation_out,''designated_transfers_are_not_reserves'',true,');
 src:=replace(src,'-prior_cash-internal_net_out-refunds','-prior_cash-internal_net_out-donation_out-refunds');
 IF src=oldsrc OR strpos(src,'DONATION_OUTSIDE_SCOPE')=0 OR strpos(src,'-internal_net_out-donation_out-refunds')=0 THEN RAISE EXCEPTION 'Bridge patch incomplete'; END IF;
 EXECUTE src;
 SELECT pg_get_functiondef('private.portal_forecast_management_input_status_v1(date,date,uuid)'::regprocedure) INTO src;
 oldsrc:=src;
 src:=replace(src,'scope AS (SELECT *,CASE WHEN destination_account IS NULL','scope AS (SELECT dest.*,CASE WHEN d.designation=''OUTSIDE_DAYCARE_OPERATING_SCOPE'' THEN ''DIRECTOR_CONFIRMED_OUTSIDE_DAYCARE_SCOPE_NOT_RESERVE'' WHEN d.designation=''DONATION_OUTSIDE_DAYCARE_SCOPE'' THEN ''DIRECTOR_CONFIRMED_DONATION_OUTSIDE_DAYCARE_SCOPE'' WHEN destination_account IS NULL');
 src:=replace(src,'END destination_status FROM dest)','END destination_status FROM dest LEFT JOIN private.financial_forecast_transfer_designations d ON d.bank_transaction_id=dest.bank_transaction_id AND d.source_amount=dest.amount AND d.source_transaction_date=dest.transaction_date)');
 src:=replace(src,'Prior work month payroll; receiving-account scope and matching credits for internal transfers; bank closing statement after pending payments; remaining credit/payment reconciliation. No invented balance or bank verification.','Prior work month payroll; bank closing statement after pending payments; remaining credit/payment reconciliation. Director-designated transfers outside daycare scope are not added back or counted as reserve. Receiving account statements remain necessary only for consolidated organization-wide cash verification.');
 IF src=oldsrc OR strpos(src,'DIRECTOR_CONFIRMED_DONATION_OUTSIDE_DAYCARE_SCOPE')=0 THEN RAISE EXCEPTION 'Status patch incomplete'; END IF;
 EXECUTE src;
END $patch$;
-- Private production management declarations omitted from public source; restore through authorized private data process.

