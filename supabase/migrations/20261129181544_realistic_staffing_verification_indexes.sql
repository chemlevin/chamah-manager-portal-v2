create index if not exists staffing_baseline_consumption_result_idx
  on public.staffing_baseline_budget_consumption(calculation_result_id);
create index if not exists staffing_baseline_consumption_run_idx
  on public.staffing_baseline_budget_consumption(recalculation_run_id);
