-- Isolated Preview was behind Production's source-row lineage shape.
alter table public.canonical_source_rows
  add column if not exists source_system text,
  add column if not exists source_file text,
  add column if not exists reporting_month date;
