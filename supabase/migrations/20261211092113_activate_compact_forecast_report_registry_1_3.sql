DO $activate$ BEGIN
 IF (SELECT count(*) FROM public.report_registry_entries WHERE registry_name='REPORT_REGISTRY' AND registry_version='1.3.0')<>10 THEN RAISE EXCEPTION 'Incomplete registry'; END IF;
 IF (SELECT count(*) FROM public.report_registry_entries a JOIN public.report_registry_entries b ON a.registry_name=b.registry_name AND a.report_id=b.report_id WHERE a.registry_version='1.2.0' AND b.registry_version='1.3.0' AND a.report_number<=8 AND (to_jsonb(a)-'registry_version'-'created_at')=(to_jsonb(b)-'registry_version'-'created_at'))<>8 THEN RAISE EXCEPTION 'Prior reports differ'; END IF;
 UPDATE public.report_registry_revisions SET lifecycle_status='RETIRED' WHERE registry_name='REPORT_REGISTRY' AND registry_version='1.2.0' AND lifecycle_status='ACTIVE';
 IF NOT FOUND THEN RAISE EXCEPTION 'Unexpected active registry'; END IF;
 UPDATE public.report_registry_revisions SET lifecycle_status='ACTIVE',effective_at=now() WHERE registry_name='REPORT_REGISTRY' AND registry_version='1.3.0' AND lifecycle_status='DRAFT';
 IF NOT FOUND THEN RAISE EXCEPTION 'Draft registry missing'; END IF;
END $activate$;
