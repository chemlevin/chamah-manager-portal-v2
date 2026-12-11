-- A missing canonical quantity source is unknown, not zero.  Keep the rule
-- visible, return no fabricated annual amount, and let the report's existing
-- BLOCKED_MISSING_QUANTITY status expose the issue.
do $repair$
declare
  fn text;
  revised text;
begin
  select pg_get_functiondef(
    'public.portal_mcp_monthly_expense_report(date,date,uuid)'::regprocedure
  ) into fn;

  revised := replace(
    fn,
    $$select r.rule_key,u.daycare_id,count(distinct ce.child_id)::numeric quantity from rules r$$,
    $$select r.rule_key,u.daycare_id,case when count(ce.*)=0 then null else count(distinct ce.child_id)::numeric end quantity from rules r$$
  );
  revised := replace(
    revised,
    $$select c.*,round(coalesce(c.quantity,0)*(c.recognition->>'annual_amount_per_unit')::numeric,2) annual_budget_amount,$$,
    $$select c.*,case when c.quantity is null then null else round(c.quantity*(c.recognition->>'annual_amount_per_unit')::numeric,2) end annual_budget_amount,$$
  );

  if revised = fn
     or position($$select r.rule_key,u.daycare_id,count(distinct ce.child_id)::numeric quantity$$ in revised)>0
     or position($$round(coalesce(c.quantity,0)*(c.recognition->>'annual_amount_per_unit')::numeric,2) annual_budget_amount$$ in revised)>0 then
    raise exception 'Monthly expense recognition missing-quantity repair did not match the deployed function';
  end if;

  execute revised;
end
$repair$;

revoke all on function public.portal_mcp_monthly_expense_report(date,date,uuid) from public,anon;
grant execute on function public.portal_mcp_monthly_expense_report(date,date,uuid) to authenticated;
