-- REPORT_REGISTRY_V1: canonical versioned report definitions and read-only routing.
-- This migration is intentionally additive and contains no business-data changes.

create table if not exists public.report_registry_revisions (
  registry_name text not null,
  registry_version text not null,
  lifecycle_status text not null check (lifecycle_status in ('DRAFT','ACTIVE','RETIRED')),
  effective_at timestamptz not null default timezone('utc', now()),
  created_at timestamptz not null default timezone('utc', now()),
  primary key (registry_name, registry_version)
);

create table if not exists public.report_registry_entries (
  registry_name text not null,
  registry_version text not null,
  report_id text not null,
  report_number integer not null check (report_number between 1 and 999),
  hebrew_name text not null,
  aliases text[] not null default '{}',
  tool_name text not null,
  fixed_parameters jsonb not null default '{}'::jsonb,
  supported_modes text[] not null,
  mandatory_protocol jsonb not null,
  presentation_rules jsonb not null,
  interpretation_rules jsonb not null,
  authorization_policy jsonb not null,
  lifecycle_status text not null check (lifecycle_status in ('ACTIVE','INACTIVE','RETIRED')),
  created_at timestamptz not null default timezone('utc', now()),
  primary key (registry_name, registry_version, report_id),
  foreign key (registry_name, registry_version)
    references public.report_registry_revisions(registry_name, registry_version)
    on delete restrict,
  unique (registry_name, registry_version, report_number)
);

create index if not exists report_registry_entries_tool_idx
  on public.report_registry_entries(registry_name, registry_version, tool_name, lifecycle_status);

alter table public.report_registry_revisions enable row level security;
alter table public.report_registry_entries enable row level security;

drop policy if exists report_registry_director_read on public.report_registry_revisions;
create policy report_registry_director_read on public.report_registry_revisions
  for select to authenticated
  using ((public.portal_my_authorization()->'roles') ? 'DIRECTOR');

drop policy if exists report_registry_entries_director_read on public.report_registry_entries;
create policy report_registry_entries_director_read on public.report_registry_entries
  for select to authenticated
  using ((public.portal_my_authorization()->'roles') ? 'DIRECTOR');

revoke all on public.report_registry_revisions, public.report_registry_entries from public, anon, authenticated;
grant select on public.report_registry_revisions, public.report_registry_entries to authenticated;

insert into public.report_registry_revisions (registry_name, registry_version, lifecycle_status, effective_at)
values ('REPORT_REGISTRY', '1.0.0', 'ACTIVE', timezone('utc', now()))
on conflict (registry_name, registry_version) do update
set lifecycle_status = excluded.lifecycle_status;

insert into public.report_registry_entries (
  registry_name, registry_version, report_id, report_number, hebrew_name, aliases, tool_name,
  fixed_parameters, supported_modes, mandatory_protocol, presentation_rules,
  interpretation_rules, authorization_policy, lifecycle_status
)
values
('REPORT_REGISTRY','1.0.0','R01',1,'דוח גבייה',array['גבייה','דוח גביה','collection report','tuition collection'],'get_tuition_collection_status','{}','{"summary","gaps","missing","classes","detail"}',
 '{"month_range":"from_month and to_month are required month-start dates; to_month must not precede from_month.","default_mode":"summary","quality":"Preserve source quality warnings, missing data, reconciliation gaps, and unsupported scope; never infer or relabel unexplained differences.","calculation":"Use the designated canonical report tool and existing calculation protocol. No independent calculations or silent fallback.","access":"Server-side authorization is required at listing and execution time; deny by default."}',
 '["Separate expected tuition, verified charges, matched payments, welfare/TAMAT receipts, shortfall, surplus, and missing-data quality."]',
 '["Do not label unexplained differences as parent debt.","Gaps include only calculable nonzero child positions; incomplete children remain in missing."]',
 '{"current_roles":["DIRECTOR"],"default_decision":"DENY","server_side":true,"future_dimensions":["report_level","role_level","daycare_scope","detail_level"]}','ACTIVE'),
('REPORT_REGISTRY','1.0.0','R02',2,'דוח תקציב',array['תקציב','budget report','monthly budget'],'get_monthly_budget_report','{}','{"summary","detailed","audit"}',
 '{"month_range":"from_month and to_month are required month-start dates; to_month must not precede from_month.","default_mode":"summary","quality":"Preserve source quality warnings, missing data, reconciliation gaps, and unsupported scope; never infer or relabel unexplained differences.","calculation":"Use the designated canonical report tool and existing calculation protocol. No independent calculations or silent fallback.","access":"Server-side authorization is required at listing and execution time; deny by default."}',
 '["Present planned daycare budget by month and unit, including occupancy/tariffs, staffing standards, payroll plan, annual staffing, planned expenses, and period totals."]',
 '["Exclude actuals and cashflow; do not present planned values as realized financial results."]',
 '{"current_roles":["DIRECTOR"],"default_decision":"DENY","server_side":true,"future_dimensions":["report_level","role_level","daycare_scope","detail_level"]}','ACTIVE'),
('REPORT_REGISTRY','1.0.0','R03',3,'דוח רווח והפסד',array['רווח והפסד','רוה״פ','profit and loss','P&L','profit_loss'],'get_monthly_financial_report','{"report_type":"profit_loss"}','{"summary","detailed","audit"}',
 '{"month_range":"from_month and to_month are required month-start dates; to_month must not precede from_month.","default_mode":"summary","quality":"Preserve source quality warnings, missing data, reconciliation gaps, and unsupported scope; never infer or relabel unexplained differences.","calculation":"Use the designated canonical report tool and existing calculation protocol. No independent calculations or silent fallback.","access":"Server-side authorization is required at listing and execution time; deny by default."}',
 '["Present monthly unit totals, income sources, expenses, completeness, and reconciliation using the existing canonical providers."]',
 '["Interpret as managerial profit and loss; do not duplicate bank income or imply accounting-system completeness."]',
 '{"current_roles":["DIRECTOR"],"default_decision":"DENY","server_side":true,"future_dimensions":["report_level","role_level","daycare_scope","detail_level"]}','ACTIVE'),
('REPORT_REGISTRY','1.0.0','R04',4,'דוח תזרים',array['תזרים','cash flow','cashflow','cash_flow'],'get_monthly_financial_report','{"report_type":"cashflow"}','{"summary","detailed","audit"}',
 '{"month_range":"from_month and to_month are required month-start dates; to_month must not precede from_month.","default_mode":"summary","quality":"Preserve source quality warnings, missing data, reconciliation gaps, and unsupported scope; never infer or relabel unexplained differences.","calculation":"Use the designated canonical report tool and existing calculation protocol. No independent calculations or silent fallback.","access":"Server-side authorization is required at listing and execution time; deny by default."}',
 '["Present managerial cashflow versus the existing budget, with monthly unit totals, income sources, completeness, reconciliation, and full evidence in audit mode."]',
 '["Interpret as cashflow; preserve original economic/payment months and do not convert it into profit and loss."]',
 '{"current_roles":["DIRECTOR"],"default_decision":"DENY","server_side":true,"future_dimensions":["report_level","role_level","daycare_scope","detail_level"]}','ACTIVE'),
('REPORT_REGISTRY','1.0.0','R05',5,'דוח הוצאות',array['הוצאות','expense report','monthly expenses'],'get_monthly_expense_report','{}','{"summary","detailed","audit"}',
 '{"month_range":"from_month and to_month are required month-start dates; to_month must not precede from_month.","default_mode":"summary","quality":"Preserve source quality warnings, missing data, reconciliation gaps, and unsupported scope; never infer or relabel unexplained differences.","calculation":"Use the designated canonical report tool and existing calculation protocol. No independent calculations or silent fallback.","access":"Server-side authorization is required at listing and execution time; deny by default."}',
 '["Keep annual budget, recognized expense, actual bank payment, and analytical payroll allocations as distinct measures."]',
 '["Do not double count measures or treat analytical payroll allocations as actual payments."]',
 '{"current_roles":["DIRECTOR"],"default_decision":"DENY","server_side":true,"future_dimensions":["report_level","role_level","daycare_scope","detail_level"]}','ACTIVE')
on conflict (registry_name, registry_version, report_id) do update set
  report_number=excluded.report_number, hebrew_name=excluded.hebrew_name, aliases=excluded.aliases,
  tool_name=excluded.tool_name, fixed_parameters=excluded.fixed_parameters, supported_modes=excluded.supported_modes,
  mandatory_protocol=excluded.mandatory_protocol, presentation_rules=excluded.presentation_rules,
  interpretation_rules=excluded.interpretation_rules, authorization_policy=excluded.authorization_policy,
  lifecycle_status=excluded.lifecycle_status;

create or replace function public.portal_mcp_list_reports()
returns jsonb
language sql
stable
security invoker
set search_path = public, pg_temp
as $function$
  with active_revision as (
    select registry_name, registry_version
    from public.report_registry_revisions
    where registry_name='REPORT_REGISTRY' and lifecycle_status='ACTIVE'
    order by effective_at desc, created_at desc
    limit 1
  )
  select jsonb_build_object(
    'registry','REPORT_REGISTRY',
    'version',ar.registry_version,
    'reports',coalesce(jsonb_agg(to_jsonb(e) - 'registry_name' - 'registry_version' order by e.report_number),'[]'::jsonb)
  )
  from active_revision ar
  left join public.report_registry_entries e
    on e.registry_name=ar.registry_name and e.registry_version=ar.registry_version and e.lifecycle_status='ACTIVE'
  where (public.portal_my_authorization()->'roles') ? 'DIRECTOR'
  group by ar.registry_version;
$function$;

create or replace function public.portal_mcp_resolve_report(p_selector text, p_arguments jsonb default '{}'::jsonb)
returns jsonb
language sql
stable
security invoker
set search_path = public, pg_temp
as $function$
  with active_revision as (
    select registry_name, registry_version
    from public.report_registry_revisions
    where registry_name='REPORT_REGISTRY' and lifecycle_status='ACTIVE'
    order by effective_at desc, created_at desc
    limit 1
  ), candidates as (
    select e.*
    from active_revision ar
    join public.report_registry_entries e using (registry_name, registry_version)
    where e.lifecycle_status='ACTIVE'
      and (
        e.tool_name=p_selector
        or lower(regexp_replace(btrim(p_selector),'[\\s_-]+',' ','g')) in (
          select lower(regexp_replace(btrim(x),'[\\s_-]+',' ','g')) from unnest(array[e.report_id::text,e.report_number::text,e.hebrew_name] || e.aliases) x
        )
      )
      and p_arguments @> e.fixed_parameters
  ), chosen as (
    select * from candidates where (public.portal_my_authorization()->'roles') ? 'DIRECTOR'
  )
  select case when (select count(*) from chosen)=1
    then jsonb_build_object('authorized',true,'report',(select to_jsonb(c) from chosen c) - 'registry_name' - 'registry_version')
    else jsonb_build_object('authorized',false,'reason','REPORT_ROUTE_DENIED') end;
$function$;

revoke all on function public.portal_mcp_list_reports(), public.portal_mcp_resolve_report(text,jsonb) from public, anon;
grant execute on function public.portal_mcp_list_reports(), public.portal_mcp_resolve_report(text,jsonb) to authenticated;


