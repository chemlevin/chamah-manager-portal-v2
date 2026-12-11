CREATE OR REPLACE FUNCTION private.sync_government_funding_allocations()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'pg_catalog', 'public', 'private'
AS $function$
declare
  x jsonb;
  v_entitlement_month date;
  v_posting_month date;
  v_daycare_id uuid;
  v_account_id uuid;
begin
  if lower(coalesce(new.source_system,'')) in ('tama_government_funding','tamat_reports') then
    if new.financial_posting_status<>'POSTED' or new.child_id is null or jsonb_typeof(new.source_payload->'entitlement_month_allocations') is distinct from 'array' then
      delete from public.government_funding_allocations where government_funding_record_id=new.government_funding_record_id;
      return new;
    end if;
    -- Derived projection only. Preserve original receipt and source payload; remove obsolete component months.
    delete from public.government_funding_allocations a where a.government_funding_record_id=new.government_funding_record_id and not exists(select 1 from jsonb_array_elements(new.source_payload->'entitlement_month_allocations') AS component(value) where (component.value->>'entitlement_month')::date=a.entitlement_month);
    v_posting_month:=new.funding_month; v_daycare_id:=new.daycare_id; v_account_id:=new.child_month_account_id;
    if v_account_id is null then raise exception 'Rule 72: missing receipt account' using errcode='22023';end if;
  else
  if new.child_id is null
     or jsonb_typeof(new.source_payload->'entitlement_month_allocations') <> 'array' then
    return new;
  end if;

  v_posting_month := new.funding_month;

  select b.daycare_id into v_daycare_id
  from public.daycare_billing_records b
  where b.child_id=new.child_id and b.billing_month=v_posting_month;

  v_daycare_id := coalesce(v_daycare_id,new.daycare_id);
  if v_daycare_id is null then
    raise exception 'Cannot resolve daycare for government funding record %, posting month %',
      new.government_funding_record_id,v_posting_month;
  end if;

  insert into public.child_month_accounts(
    child_id,daycare_id,account_month,daycare_assignment_basis,source_payload
  ) values (
    new.child_id,v_daycare_id,v_posting_month,
    case when exists(
      select 1 from public.daycare_billing_records b
      where b.child_id=new.child_id and b.billing_month=v_posting_month
    ) then 'BILLING_RECORD' else 'GOVERNMENT_FUNDING_SOURCE' end,
    jsonb_build_object(
      'government_funding_record_id',new.government_funding_record_id,
      'posting_model','POST_IN_REPORT_MONTH_WITH_ENTITLEMENT_DETAIL'
    )
  )
  on conflict (child_id,account_month) do update
  set source_payload=public.child_month_accounts.source_payload || excluded.source_payload,
      updated_at=now(),
      row_version=public.child_month_accounts.row_version+1
  returning child_month_account_id,daycare_id into v_account_id,v_daycare_id;

  end if;

  for x in select value from jsonb_array_elements(new.source_payload->'entitlement_month_allocations')
  loop
    v_entitlement_month := (x->>'entitlement_month')::date;

    insert into public.government_funding_allocations(
      government_funding_record_id,child_month_account_id,child_id,daycare_id,
      posting_month,entitlement_month,grade,full_entitlement_amount,previously_received_amount,
      adjustment_amount,source_system,source_record_id,source_payload
    ) values (
      new.government_funding_record_id,v_account_id,new.child_id,v_daycare_id,
      v_posting_month,v_entitlement_month,nullif(x->>'grade',''),
      coalesce((x->>'full_entitlement_amount')::numeric,0),
      coalesce((x->>'previously_received_amount')::numeric,0),
      (x->>'adjustment_amount')::numeric,
      coalesce(new.source_system,'government_funding'),
      coalesce(new.source_record_id,new.government_funding_record_id::text) || ':' || to_char(v_entitlement_month,'YYYY-MM'),
      x || jsonb_build_object(
        'posting_month',v_posting_month,
        'posting_model','POST_IN_REPORT_MONTH_WITH_ENTITLEMENT_DETAIL'
      )
    )
    on conflict (government_funding_record_id,entitlement_month) do update
    set child_month_account_id=excluded.child_month_account_id,
        child_id=excluded.child_id,
        daycare_id=excluded.daycare_id,
        posting_month=excluded.posting_month,
        grade=excluded.grade,
        full_entitlement_amount=excluded.full_entitlement_amount,
        previously_received_amount=excluded.previously_received_amount,
        adjustment_amount=excluded.adjustment_amount,
        source_payload=excluded.source_payload,
        updated_at=now(),
        row_version=public.government_funding_allocations.row_version+1;
  end loop;
  return new;
end;
$function$
;