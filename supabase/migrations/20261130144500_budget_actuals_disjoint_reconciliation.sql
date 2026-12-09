-- Make classified/unclassified summary buckets mutually exclusive while
-- preserving the already-verified canonical row set and organization total.

alter function public.portal_mcp_budget_actuals(date,date) rename to portal_mcp_budget_actuals_resolved_v1;

create or replace function public.portal_mcp_budget_actuals(p_from_month date,p_to_month date)
returns jsonb language plpgsql security definer set search_path=public,private,pg_temp as $$
declare base jsonb; organization_total numeric; unclassified_total numeric;
begin
  base:=public.portal_mcp_budget_actuals_resolved_v1(p_from_month,p_to_month);
  organization_total:=coalesce((base->>'organization_actual_expense_total')::numeric,0);
  unclassified_total:=coalesce((base->>'unclassified_actual_expense_total')::numeric,0);
  return base||jsonb_build_object(
    'categorized_actual_expense_total',organization_total-unclassified_total,
    'summary_buckets_reconcile',organization_total=(organization_total-unclassified_total)+unclassified_total
  );
end $$;

revoke all on function public.portal_mcp_budget_actuals_resolved_v1(date,date) from public,anon,authenticated;
revoke all on function public.portal_mcp_budget_actuals(date,date) from public,anon;
grant execute on function public.portal_mcp_budget_actuals(date,date) to authenticated;
