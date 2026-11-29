alter table public.daycare_annual_staffing_baselines alter column approval_id drop not null;
comment on column public.daycare_annual_staffing_baselines.approval_id is
  'Optional row-local approval reference; authoritative exact approval is the governed operational batch approval/audit that committed the row.';
