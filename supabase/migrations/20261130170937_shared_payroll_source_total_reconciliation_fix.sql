-- Forward-only correction: source totals must count each payroll fact once,
-- even when different employees have the same employer-cost amount.
do $$
declare definition text; needle text:='coalesce((select sum(distinct employer_cost) from matched where rule_match_count=1),0)'; replacement text:='coalesce((select sum(employer_cost) from (select distinct payroll_record_id,employer_cost from matched where rule_match_count=1) source_facts),0)';
begin
  select pg_get_functiondef('public.portal_mcp_budget_actuals_resolved_v1(date,date)'::regprocedure) into definition;
  if position(needle in definition)=0 then raise exception 'Expected shared payroll source-total expression not found'; end if;
  execute replace(definition,needle,replacement);
end $$;
