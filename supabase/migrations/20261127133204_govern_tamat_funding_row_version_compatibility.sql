-- Preview/Production compatibility for governed funding updates.
-- Production already has this column; the statement is intentionally idempotent.
alter table public.government_funding_records
  add column if not exists row_version integer not null default 1
  check (row_version > 0);

create index if not exists government_funding_records_row_version_idx
  on public.government_funding_records(government_funding_record_id,row_version);

drop trigger if exists track120_bump_row_version on public.government_funding_records;
create trigger track120_bump_row_version
before update on public.government_funding_records
for each row execute function private.portal_bump_row_version();

notify pgrst, 'reload schema';
