-- Governed activation after live provider verification.
update public.report_registry_entries
set lifecycle_status='ACTIVE'
where registry_name='REPORT_REGISTRY'
  and registry_version='1.0.0'
  and report_id in ('R06','R07','R08');
