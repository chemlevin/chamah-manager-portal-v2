-- Forward-only authorization correction found by live Director-role readback.
-- Rebuild only the two just-added functions, changing the action to the
-- established DATA.READ permission used by canonical operational reads.
do $$
declare
  fn regprocedure;
  definition text;
begin
  foreach fn in array array[
    'public.portal_mcp_budget_actuals(date,date)'::regprocedure,
    'public.portal_mcp_preview_employee_budget_allocation(uuid,uuid,uuid,numeric,date,date)'::regprocedure
  ] loop
    definition := pg_get_functiondef(fn);
    if position('OPERATIONAL.READ' in definition)=0 then
      raise exception 'Expected authorization marker missing from %',fn;
    end if;
    execute replace(definition,'OPERATIONAL.READ','DATA.READ');
  end loop;
end $$;
