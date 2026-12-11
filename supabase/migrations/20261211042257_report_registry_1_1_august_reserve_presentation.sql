DO $r$
DECLARE n integer;
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.report_registry_revisions WHERE registry_name='REPORT_REGISTRY' AND registry_version='1.0.0' AND lifecycle_status='ACTIVE') OR (SELECT count(*) FROM public.report_registry_entries WHERE registry_name='REPORT_REGISTRY' AND registry_version='1.0.0' AND lifecycle_status='ACTIVE')<>8 THEN RAISE EXCEPTION 'Registry baseline changed'; END IF;
 UPDATE public.report_registry_revisions SET lifecycle_status='RETIRED' WHERE registry_name='REPORT_REGISTRY' AND registry_version='1.0.0' AND lifecycle_status='ACTIVE';
 INSERT INTO public.report_registry_revisions(registry_name,registry_version,lifecycle_status,effective_at) VALUES('REPORT_REGISTRY','1.1.0','ACTIVE',now());
 INSERT INTO public.report_registry_entries(registry_name,registry_version,report_id,report_number,hebrew_name,aliases,tool_name,fixed_parameters,supported_modes,mandatory_protocol,presentation_rules,interpretation_rules,authorization_policy,lifecycle_status)
 SELECT registry_name,'1.1.0',report_id,report_number,hebrew_name,aliases,tool_name,fixed_parameters,supported_modes,
 CASE WHEN report_id IN ('R02','R03','R04') THEN mandatory_protocol||jsonb_build_object('august_reserve','Mandatory server-calculated August reserve section; preserve original profit or cashflow; present amount earmarked and balance after earmark. No client recalculation.') ELSE mandatory_protocol END,
 CASE WHEN report_id IN ('R02','R03','R04') THEN presentation_rules||jsonb_build_array('עתודה לחודש אוגוסט: present August reserve and profit/balance after reserve. Parent tuition only; 1/12; exclude Ganon (12 payments) before Snif consolidation. R02 uses known parent tuition due as a planning proxy, not a full forecast; R04 is an informational cash earmark, not a cash payment.') ELSE presentation_rules END,
 CASE WHEN report_id IN ('R02','R03','R04') THEN interpretation_rules||jsonb_build_array('Reserve is managerial earmarking, not an expense, bank transfer or change in revenue. No automatic August release; period after-reserve balance is not full-year economic profit. Preserve missing planned-parent-charge data as null.') ELSE interpretation_rules END,
 authorization_policy,lifecycle_status FROM public.report_registry_entries WHERE registry_name='REPORT_REGISTRY' AND registry_version='1.0.0';
 GET DIAGNOSTICS n=ROW_COUNT;
 IF n<>8 THEN RAISE EXCEPTION 'Expected eight registry entries'; END IF;
END
$r$;
