-- Historical monthly reporting must be driven by effective dates, not current
-- lifecycle labels.  This forward migration repairs the already-deployed
-- reporting function without rewriting the prior migration.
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
    $$from public.daycares d where d.lifecycle_status='ACTIVE' and (p_allocation_unit_id is null or d.allocation_unit_id=p_allocation_unit_id)$$,
    $$from public.daycares d where d.opened_on<=((p_to_month+interval '1 month')::date-1) and (d.closed_on is null or d.closed_on>=p_from_month) and (p_allocation_unit_id is null or d.allocation_unit_id=p_allocation_unit_id)$$
  );
  revised := replace(
    revised,
    $$left join public.classrooms c on c.daycare_id=u.daycare_id and c.lifecycle_status='ACTIVE' left join public.monthly_enrollment me$$,
    $$left join public.classrooms c on c.daycare_id=u.daycare_id and c.effective_from<=((m.reporting_month+interval '1 month')::date-1) and (c.effective_to is null or c.effective_to>=m.reporting_month) left join public.monthly_enrollment me$$
  );
  revised := replace(
    revised,
    $$left join public.child_enrollments ce on ce.daycare_id=u.daycare_id and ce.status='ACTIVE' and daterange$$,
    $$left join public.child_enrollments ce on ce.daycare_id=u.daycare_id and coalesce(ce.status,'') not in ('CANCELLED','REJECTED','DRAFT') and daterange$$
  );

  if revised = fn
     or position($$d.lifecycle_status='ACTIVE'$$ in revised)>0
     or position($$c.lifecycle_status='ACTIVE'$$ in revised)>0
     or position($$ce.status='ACTIVE'$$ in revised)>0 then
    raise exception 'Monthly expense recognition effective-date repair did not match the deployed function';
  end if;

  execute revised;
end
$repair$;

revoke all on function public.portal_mcp_monthly_expense_report(date,date,uuid) from public,anon;
grant execute on function public.portal_mcp_monthly_expense_report(date,date,uuid) to authenticated;
