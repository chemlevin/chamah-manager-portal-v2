DO $activate$
DECLARE n integer;
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.report_registry_revisions WHERE registry_name='REPORT_REGISTRY' AND registry_version='1.1.0' AND lifecycle_status='ACTIVE')
 OR NOT EXISTS(SELECT 1 FROM public.report_registry_revisions WHERE registry_name='REPORT_REGISTRY' AND registry_version='1.2.0' AND lifecycle_status='DRAFT')
 OR (SELECT count(*) FROM public.report_registry_entries WHERE registry_name='REPORT_REGISTRY' AND registry_version='1.2.0' AND lifecycle_status='ACTIVE')<>10
 OR (SELECT count(*) FROM public.report_registry_entries WHERE registry_name='REPORT_REGISTRY' AND registry_version='1.2.0' AND report_id IN ('R09','R10') AND tool_name='get_financial_forecast_report')<>2
 THEN RAISE EXCEPTION 'Forecast registry preconditions failed'; END IF;
 UPDATE public.report_registry_revisions SET lifecycle_status='RETIRED' WHERE registry_name='REPORT_REGISTRY' AND registry_version='1.1.0' AND lifecycle_status='ACTIVE';
 GET DIAGNOSTICS n=ROW_COUNT;
 IF n<>1 THEN RAISE EXCEPTION 'Unexpected old registry state'; END IF;
 UPDATE public.report_registry_revisions SET lifecycle_status='ACTIVE',effective_at=now() WHERE registry_name='REPORT_REGISTRY' AND registry_version='1.2.0' AND lifecycle_status='DRAFT';
 GET DIAGNOSTICS n=ROW_COUNT;
 IF n<>1 THEN RAISE EXCEPTION 'Unexpected new registry state'; END IF;
END
$activate$;
