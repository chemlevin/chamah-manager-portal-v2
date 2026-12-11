-- Legacy canonical daycares may not carry an opened_on value.  Absence of an
-- opening date must not silently remove an otherwise not-closed daycare from
-- historical reporting.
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
    $$from public.daycares d where d.opened_on<=((p_to_month+interval '1 month')::date-1) and$$,
    $$from public.daycares d where (d.opened_on is null or d.opened_on<=((p_to_month+interval '1 month')::date-1)) and$$
  );

  if revised = fn
     or position($$where d.opened_on<=((p_to_month+interval '1 month')::date-1)$$ in revised)>0 then
    raise exception 'Monthly expense report null daycare opening-date repair did not match the deployed function';
  end if;

  execute revised;
end
$repair$;

revoke all on function public.portal_mcp_monthly_expense_report(date,date,uuid) from public,anon;
grant execute on function public.portal_mcp_monthly_expense_report(date,date,uuid) to authenticated;
