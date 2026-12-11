-- Restrict six existing RPCs without changing implementation or existing named-role access.
do $hardening$
declare
  signature text;
  target regprocedure;
  auth_before boolean;
  service_before boolean;
begin
  foreach signature in array array['public.portal_mcp_commit_daycare_import(uuid,uuid)',
    'public.portal_mcp_operational_catalog()',
    'public.portal_mcp_preview_daycare_import(jsonb,text,text)',
    'public.portal_mcp_preview_operational_changes_age_enrichment_base(jsonb,text,jsonb,text)',
    'public.portal_mcp_request_daycare_import_approval(uuid,text)',
    'public.portal_mcp_search_daycares(text,integer,integer)'] loop
    target := to_regprocedure(signature);
    if target is null then raise exception 'Expected RPC missing: %', signature; end if;
    auth_before := has_function_privilege('authenticated', target, 'EXECUTE');
    service_before := has_function_privilege('service_role', target, 'EXECUTE');
    if auth_before then execute format('GRANT EXECUTE ON FUNCTION %s TO authenticated', signature); end if;
    if service_before then execute format('GRANT EXECUTE ON FUNCTION %s TO service_role', signature); end if;
    execute format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon', signature);
    if has_function_privilege('anon', target, 'EXECUTE')
       or auth_before is distinct from has_function_privilege('authenticated', target, 'EXECUTE')
       or service_before is distinct from has_function_privilege('service_role', target, 'EXECUTE') then
      raise exception 'Unexpected privilege change: %', signature;
    end if;
  end loop;
end
$hardening$;
