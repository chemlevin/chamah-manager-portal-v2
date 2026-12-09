-- role_resolution and rule_defs both exposed role_code through rr.*, r.*.
-- Select only the needed rule columns so the resolved canonical role remains
-- unambiguous throughout the analytical allocation pipeline.
do $repair$
declare
  fn text;
  revised text;
begin
  select pg_get_functiondef(
    'public.portal_mcp_budget_actuals_resolved_v1(date,date)'::regprocedure
  ) into fn;

  revised := replace(
    fn,
    $$select rr.*,r.*,count(*) over(partition by rr.payroll_record_id) rule_match_count$$,
    $$select rr.*,r.calculation_rule_id,r.rule_key,r.rule_number,r.effective_from,r.effective_to,r.definition,r.target_category_code,count(*) over(partition by rr.payroll_record_id) rule_match_count$$
  );

  if revised = fn or position($$select rr.*,r.*,$$ in revised)>0 then
    raise exception 'Shared payroll role ambiguity repair did not match the deployed function';
  end if;

  execute revised;
end
$repair$;

revoke all on function public.portal_mcp_budget_actuals_resolved_v1(date,date) from public,anon;
grant execute on function public.portal_mcp_budget_actuals_resolved_v1(date,date) to authenticated;
