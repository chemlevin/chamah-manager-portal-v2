DO $registry$
DECLARE n integer;
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.report_registry_revisions WHERE registry_name='REPORT_REGISTRY' AND registry_version='1.1.0' AND lifecycle_status='ACTIVE')
 OR (SELECT count(*) FROM public.report_registry_entries WHERE registry_name='REPORT_REGISTRY' AND registry_version='1.1.0' AND lifecycle_status='ACTIVE')<>8
 OR EXISTS(SELECT 1 FROM public.report_registry_revisions WHERE registry_name='REPORT_REGISTRY' AND registry_version='1.2.0') THEN RAISE EXCEPTION 'Unexpected registry baseline'; END IF;
 INSERT INTO public.report_registry_revisions(registry_name,registry_version,lifecycle_status,effective_at) VALUES('REPORT_REGISTRY','1.2.0','DRAFT',now());
 INSERT INTO public.report_registry_entries(registry_name,registry_version,report_id,report_number,hebrew_name,aliases,tool_name,fixed_parameters,supported_modes,mandatory_protocol,presentation_rules,interpretation_rules,authorization_policy,lifecycle_status)
 SELECT registry_name,'1.2.0',report_id,report_number,hebrew_name,aliases,tool_name,fixed_parameters,supported_modes,mandatory_protocol,presentation_rules,interpretation_rules,authorization_policy,lifecycle_status FROM public.report_registry_entries WHERE registry_name='REPORT_REGISTRY' AND registry_version='1.1.0';
 GET DIAGNOSTICS n=ROW_COUNT;
 IF n<>8 THEN RAISE EXCEPTION 'Expected eight preserved reports'; END IF;
 INSERT INTO public.report_registry_entries(registry_name,registry_version,report_id,report_number,hebrew_name,aliases,tool_name,fixed_parameters,supported_modes,mandatory_protocol,presentation_rules,interpretation_rules,authorization_policy,lifecycle_status)
 VALUES
 ('REPORT_REGISTRY','1.2.0','R09',9,'עתודה ותזרים',ARRAY['דוח עתודה','תחזית תזרים','עתודת אוגוסט','cashflow forecast','liquidity forecast'],'get_financial_forecast_report','{"report_id":"R09"}',ARRAY['summary','detailed','audit'],
 '{"access":"Director only. Server registry and RPC authorization required.","calculation":"Use portal_mcp_financial_forecast_report only; no client-side recalculation.","parameters":"school_year and completed as_of_month (first of month) required; balance_basis ZERO or ACTUAL; scenario BASE CONSERVATIVE OPTIMISTIC.","default_mode":"summary","quality":"PREVIEW forecast. Preserve unknowns; no inferred actual bank balances or commitment coverage."}',
 '["Present forecast August income by source and expense, required reserve and cumulative target, monthly managerial cashflow, actual bank coverage and missing obligations.","Never label the 1/12 reference reserve as cash actually held. Never label incomplete cashflow as available cash."]',
 '["Parent tuition in daycare is collected in 11 payments, Ganon in 12. State funding is projected only from explicit known entitlements; no assumed unapproved retro.","August payroll paid next September is separate. Distinguish operational forecast from cash timing. No duplicate overhead."]',
 '{"server_side":true,"current_roles":["DIRECTOR"],"default_decision":"DENY"}','ACTIVE'),
 ('REPORT_REGISTRY','1.2.0','R10',10,'רווחיות שנתית של המעונות',ARRAY['רווחיות שנתית','תחזית רווחיות','annual profitability','profit forecast'],'get_financial_forecast_report','{"report_id":"R10"}',ARRAY['summary','detailed','audit'],
 '{"access":"Director only. Server registry and RPC authorization required.","calculation":"Use portal_mcp_financial_forecast_report only; no client-side recalculation.","parameters":"school_year and completed as_of_month (first of month) required; scenario BASE CONSERVATIVE OPTIMISTIC.","default_mode":"summary","quality":"PREVIEW forecast. Annual final profit is unknown until commitments, annual tariff basis and other missing inputs are resolved."}',
 '["Separate actual results from projected known components. Show daycare profitability, office costs, recognized development and development payments separately.","Annual final profit must remain unknown if incomplete; no double deduction of August reserve."]',
 '["The annual forecast includes August. Reserve is not an additional annual expense. Internal overhead eliminated in consolidated result. Development paid is not deducted again from recognized expense."]',
 '{"server_side":true,"current_roles":["DIRECTOR"],"default_decision":"DENY"}','ACTIVE');
END
$registry$;
