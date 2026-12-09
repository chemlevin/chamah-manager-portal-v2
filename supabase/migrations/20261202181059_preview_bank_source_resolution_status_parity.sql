-- The source row is durably written only during Commit, so use the canonical
-- COMMITTED status accepted by the isolated Preview constraint.
do $$
declare definition text;
begin
  select pg_get_functiondef('private.portal_mcp_apply_bank_source_file(jsonb)'::regprocedure)
    into definition;
  definition:=replace(definition,'''REGISTERED''','''COMMITTED''');
  execute definition;
end
$$;
