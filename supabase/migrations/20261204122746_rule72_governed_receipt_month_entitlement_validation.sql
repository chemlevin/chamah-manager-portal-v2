CREATE OR REPLACE FUNCTION private.portal_rule72_components_v1(p_payload jsonb,p_month date,p_amount numeric)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO pg_catalog,private,pg_temp AS $f$
declare arr jsonb; x jsonb; mo date; amt numeric; grade text; total numeric:=0; seen date[]:='{}'; out_arr jsonb:='[]'; norm boolean; full_amt numeric; prev_amt numeric; start_month date; marker jsonb; m text;
begin
 if p_month is null or p_month<>date_trunc('month',p_month)::date or p_amount is null or p_amount::text !~ '^-?[0-9]+(\.[0-9]{1,2})?$' then raise exception 'Rule 72: invalid receipt month or amount' using errcode='22023';end if;
 norm:=jsonb_typeof(p_payload->'entitlement_month_allocations')='array';
 if norm then arr:=p_payload->'entitlement_month_allocations';
 elsif jsonb_typeof(p_payload->'entitlement_details')='array' then arr:=p_payload->'entitlement_details';
 else
   if p_amount=0 then return '[]'::jsonb;end if;
   if coalesce(p_payload->>'entitlement_month','')='' or nullif(trim(p_payload->>'grade'),'') is null then raise exception 'Rule 72: missing source entitlement month or grade' using errcode='22023';end if;
   arr:=jsonb_build_array(jsonb_build_object('entitlement_month',p_payload->>'entitlement_month','grade',p_payload->>'grade','entitlement_amount',p_amount));
 end if;
 if jsonb_array_length(arr)=0 and p_amount<>0 then raise exception 'Rule 72: missing entitlement components' using errcode='22023';end if;
 for x in select value from jsonb_array_elements(arr) loop
   if jsonb_typeof(x)<>'object' or coalesce(x->>'entitlement_month','') !~ '^[0-9]{4}-(0[1-9]|1[0-2])-01$' or coalesce(x->>'adjustment_amount',x->>'entitlement_amount','') !~ '^-?[0-9]+(\.[0-9]{1,2})?$' then raise exception 'Rule 72: invalid entitlement detail' using errcode='22023';end if;
   mo:=(x->>'entitlement_month')::date; amt:=coalesce(x->>'adjustment_amount',x->>'entitlement_amount')::numeric;grade:=nullif(trim(x->>'grade'),'');
   if mo>p_month or mo=any(seen) or (amt<>0 and grade is null) then raise exception 'Rule 72: duplicate/future entitlement month or missing source grade' using errcode='22023';end if;
   if coalesce(norm,false) then
     if coalesce(x->>'full_entitlement_amount','') !~ '^[0-9]+(\.[0-9]{1,2})?$' or coalesce(x->>'previously_received_amount','') !~ '^[0-9]+(\.[0-9]{1,2})?$' or x->>'adjustment_amount' is null then raise exception 'Rule 72: normalized entitlement requires original full and previous amounts' using errcode='22023';end if;
     full_amt:=(x->>'full_entitlement_amount')::numeric; prev_amt:=(x->>'previously_received_amount')::numeric;
     if full_amt-prev_amt<>amt then raise exception 'Rule 72: adjustment does not reconcile to full minus previous' using errcode='22023';end if;
   end if;
   if x ? 'posting_month' and (x->>'posting_month')::date is distinct from p_month then raise exception 'Rule 72: component must retain report posting month' using errcode='22023';end if;
   seen:=array_append(seen,mo); total:=total+amt;out_arr:=out_arr||jsonb_build_array(x||jsonb_build_object('entitlement_amount',amt,'posting_month',p_month));
 end loop;
 if total<>p_amount then raise exception 'Rule 72: entitlement total % differs from receipt %',total,p_amount using errcode='22023';end if;
 if jsonb_typeof(p_payload->'retro_months')='array' then
  for marker in select value from jsonb_array_elements(p_payload->'retro_months') loop
   m:=marker#>>'{}'; if m !~ '^[0-9]{4}-(0[1-9]|1[0-2])-01$' then raise exception 'Rule 72: invalid retro marker' using errcode='22023';end if;
   start_month:=least(start_month,m::date);
  end loop;
 end if;
 if start_month is not null then
  if start_month>p_month or exists(select 1 from generate_series(start_month,p_month,interval '1 month') g where not g::date=any(seen)) then raise exception 'Rule 72: incomplete source retro month range' using errcode='22023';end if;
 end if;
 return out_arr;
end $f$;
REVOKE ALL ON FUNCTION private.portal_rule72_components_v1(jsonb,date,numeric) FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION private.portal_rule72_posting_v1(p_new public.government_funding_records)
RETURNS public.government_funding_records LANGUAGE plpgsql SET search_path TO pg_catalog,public,private,pg_temp AS $f$
declare r public.government_funding_reports; authoritative text; comps jsonb; nid text; cid uuid; n int; place uuid; fallback uuid; report_name text; reason text; aid uuid; account_daycare uuid; bid text; b_uuid uuid; ekey text; eid uuid;
begin
 select * into r from public.government_funding_reports where government_funding_report_id=p_new.government_funding_report_id;
 if not found or p_new.funding_month is distinct from r.report_month or p_new.funding_month<>date_trunc('month',p_new.funding_month)::date then raise exception 'Rule 72: funding month must equal original report month' using errcode='22023';end if;
 if p_new.source_payload->>'report_month' is not null and (p_new.source_payload->>'report_month')::date is distinct from p_new.funding_month then raise exception 'Rule 72: source report month mismatch' using errcode='22023';end if;
 if p_new.source_payload->>'report_payment_month' is not null and (p_new.source_payload->>'report_payment_month')::date is distinct from p_new.funding_month then raise exception 'Rule 72: source payment month mismatch' using errcode='22023';end if;
 if p_new.source_payload->>'posting_month' is not null and (p_new.source_payload->>'posting_month')::date is distinct from p_new.funding_month then raise exception 'Rule 72: receipt cannot move to entitlement month' using errcode='22023';end if;
 if p_new.financial_posting_status in ('EVIDENCE_ONLY','SUPERSEDED') then p_new.child_month_account_id:=null;return p_new;end if;
 if p_new.amount is null then raise exception 'Rule 72: receipt amount is required' using errcode='22023';end if;
 if p_new.amount=0 then p_new.financial_posting_status:='EVIDENCE_ONLY';p_new.posting_status_reason:='RULE72_NO_FINANCIAL_MOVEMENT';p_new.child_month_account_id:=null;return p_new;end if;
 if nullif(trim(p_new.source_record_id),'') is null then raise exception 'Rule 72: stable source record identity required' using errcode='22023';end if;
 authoritative:=coalesce(nullif(p_new.source_payload->>'ministry_with_refund',''),nullif(p_new.source_payload->>'actual_receipt_amount',''),nullif(p_new.source_payload#>>'{original_values,0,numeric_values,ministry_with_refund,value}',''));
 if authoritative is null or authoritative !~ '^-?[0-9]+(\.[0-9]{1,2})?$' or authoritative::numeric<>p_new.amount then raise exception 'Rule 72: receipt must equal source ministry_with_refund' using errcode='22023';end if;
 comps:=private.portal_rule72_components_v1(p_new.source_payload,p_new.funding_month,p_new.amount);
 nid:=regexp_replace(coalesce(p_new.source_payload->>'national_id',''),'[[:space:]-]','','g');
 if nid ~ '^[0-9]{1,9}$' then
  nid:=lpad(nid,9,'0');select count(*),min(child_id::text)::uuid into n,cid from public.children where lpad(national_id,9,'0')=nid and national_id ~ '^[0-9]{1,9}$';
  if n<>1 then cid:=null;end if;
 else nid:=null;end if;
 if p_new.child_id is not null and p_new.child_id is distinct from cid then raise exception 'Rule 72: provided child conflicts with source national ID' using errcode='22023';end if;
 p_new.child_id:=cid;
 report_name:=nullif(trim(p_new.source_payload->>'report_daycare'),'');
 select count(*),min(d.daycare_id::text)::uuid into n,fallback from public.daycares d where (report_name is not null and (d.display_name=report_name or d.daycare_code=report_name or d.official_name=report_name)) or (r.institution_symbol is not null and d.institution_code=r.institution_symbol);
 if n<>1 then fallback:=null;end if;
 if cid is not null then
  select count(distinct f.daycare_id),min(f.daycare_id::text)::uuid into n,place from public.operational_period_relationship_facts f where f.relationship_type='CHILD_ENROLLMENT' and f.subject_id=cid and f.reporting_month=p_new.funding_month and f.relationship_status='COMMITTED' and f.daycare_id is not null;
  if n<>1 then place:=null;reason:='RULE72_MISSING_OR_AMBIGUOUS_MONTHLY_PLACEMENT';end if;
 else reason:='RULE72_UNRESOLVED_IDENTITY';end if;
 if place is null then
  if fallback is null then raise exception 'Rule 72: unresolved child/placement requires verified source report daycare' using errcode='22023';end if;
  place:=fallback;
 end if;
 -- Serialize identity checks within one logical report; allow distinct report installments.
 perform pg_advisory_xact_lock(hashtextextended('rule72:'||r.report_identity||':'||r.report_month::text||':'||coalesce(nid,p_new.source_record_id),0));
 if exists(select 1 from public.government_funding_records g join public.government_funding_reports h using(government_funding_report_id) where g.government_funding_record_id<>p_new.government_funding_record_id and g.financial_posting_status='POSTED' and lower(g.source_system) in ('tama_government_funding','tamat_reports') and h.report_identity=r.report_identity and h.report_month=r.report_month and h.institution_symbol is not distinct from r.institution_symbol and ((cid is not null and g.child_id=cid) or (nid is not null and regexp_replace(lpad(coalesce(g.source_payload->>'national_id',''),9,'0'),'[[:space:]-]','','g')=nid) or g.source_record_id=p_new.source_record_id)) then raise exception 'Rule 72: duplicate receipt in logical report' using errcode='23505';end if;
 p_new.daycare_id:=place;
 if cid is not null then
  insert into public.child_month_accounts(child_id,daycare_id,account_month,daycare_assignment_basis,source_payload)
  values(cid,place,p_new.funding_month,case when reason is null then 'BILLING_RECORD' else 'GOVERNMENT_FUNDING_SOURCE' end,jsonb_build_object('government_funding_record_id',p_new.government_funding_record_id,'posting_model','POST_IN_REPORT_MONTH'))
  on conflict(child_id,account_month) do nothing;
  select child_month_account_id,daycare_id into aid,account_daycare from public.child_month_accounts where child_id=cid and account_month=p_new.funding_month;
  if aid is null then raise exception 'Rule 72: missing report-month child account' using errcode='22023';end if;
  if account_daycare is distinct from place then reason:=coalesce(reason,'RULE72_CHILD_ACCOUNT_DAYCARE_MISMATCH');end if;
  p_new.child_month_account_id:=aid;
 else p_new.child_month_account_id:=null;end if;
 p_new.financial_posting_status:='POSTED';p_new.posting_status_reason:=coalesce(reason,'RULE72_VERIFIED_SOURCE_MOVEMENT');
 p_new.source_payload:=p_new.source_payload||jsonb_build_object('rule72_validation','RECONCILED','receipt_month',p_new.funding_month,'entitlement_details',comps,'rule72_resolution_reason',reason);
 if reason is not null then
  bid:=nullif(current_setting('private.rule72_batch_id',true),'');
  if bid is null then raise exception 'Rule 72: unresolved receipt requires governed batch and discrepancy evidence' using errcode='22023';end if;
  b_uuid:=bid::uuid;
  if b_uuid<>'00000000-0000-0000-0000-000000000000'::uuid then
   if not exists(select 1 from public.mcp_ingestion_batches b where b.batch_id=b_uuid and b.actor_user_id=auth.uid()) then raise exception 'Rule 72: invalid governed batch' using errcode='42501';end if;
   ekey:='rule72:'||p_new.government_funding_record_id::text||':'||reason;
   insert into public.operational_exceptions(stable_exception_key,idempotency_key,batch_id,source_system,source_record_id,source_file,reporting_month,entity_domain,exception_type,severity,status,reason_code,explanation,related_daycare_id,related_child_id,affected_entity_ids,original_source_payload,evidence_payload)
   values(ekey,ekey,b_uuid,p_new.source_system,p_new.source_record_id,r.source_file,p_new.funding_month,'CHILDREN',case when cid is null then 'UNRESOLVED_IDENTITY' else 'MISSING_RELATIONSHIP' end,'WARNING','OPEN',reason,'Rule 72: receipt preserved in report month and attributed to verified daycare; child identity or placement requires reconciliation.',place,cid,jsonb_build_array(jsonb_build_object('government_funding_record_id',p_new.government_funding_record_id)),p_new.source_payload,jsonb_build_object('report_id',r.government_funding_report_id,'receipt_amount',p_new.amount,'receipt_month',p_new.funding_month,'account_daycare_id',account_daycare))
   on conflict(stable_exception_key) do nothing returning exception_id into eid;
   if eid is not null then insert into public.operational_exception_history(exception_id,event_type,new_status,note,evidence_payload,actor_user_id) values(eid,'OPENED','OPEN','Rule 72 source-backed receipt retained',jsonb_build_object('batch_id',b_uuid),auth.uid());end if;
  end if;
 end if;
 return p_new;
end $f$;
REVOKE ALL ON FUNCTION private.portal_rule72_posting_v1(public.government_funding_records) FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION private.sync_government_funding_posting_account()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'pg_catalog', 'public', 'private'
AS $function$
declare
  v_account_id uuid;
  v_daycare_id uuid;
begin
  if lower(coalesce(new.source_system,'')) in ('tama_government_funding','tamat_reports') then
    return private.portal_rule72_posting_v1(new);
  end if;
  if new.financial_posting_status in ('EVIDENCE_ONLY','SUPERSEDED') then
    new.child_month_account_id := null;
    return new;
  end if;

  if new.child_id is null then
    new.financial_posting_status := 'PENDING_REVIEW';
    new.posting_status_reason := coalesce(new.posting_status_reason,'MISSING_CHILD_ID');
    new.child_month_account_id := null;
    return new;
  end if;

  select b.daycare_id into v_daycare_id
  from public.daycare_billing_records b
  where b.child_id=new.child_id and b.billing_month=new.funding_month;

  v_daycare_id := coalesce(v_daycare_id,new.daycare_id);
  if v_daycare_id is null then
    new.financial_posting_status := 'PENDING_REVIEW';
    new.posting_status_reason := coalesce(new.posting_status_reason,'MISSING_DAYCARE_CONTEXT');
    new.child_month_account_id := null;
    return new;
  end if;

  insert into public.child_month_accounts(
    child_id,daycare_id,account_month,daycare_assignment_basis,source_payload
  ) values (
    new.child_id,v_daycare_id,new.funding_month,
    case when exists(
      select 1 from public.daycare_billing_records b
      where b.child_id=new.child_id and b.billing_month=new.funding_month
    ) then 'BILLING_RECORD' else 'GOVERNMENT_FUNDING_SOURCE' end,
    jsonb_build_object(
      'government_funding_record_id',new.government_funding_record_id,
      'posting_model','POST_IN_REPORT_MONTH'
    )
  )
  on conflict (child_id,account_month) do update
  set source_payload=public.child_month_accounts.source_payload || excluded.source_payload,
      updated_at=now(),
      row_version=public.child_month_accounts.row_version+1
  returning child_month_account_id,daycare_id into v_account_id,v_daycare_id;

  new.daycare_id := v_daycare_id;
  new.child_month_account_id := v_account_id;
  new.financial_posting_status := 'POSTED';
  new.posting_status_reason := 'VERIFIED_CHILD_SOURCE_MOVEMENT';
  return new;
end;
$function$;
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
    delete from public.government_funding_allocations a where a.government_funding_record_id=new.government_funding_record_id and not exists(select 1 from jsonb_array_elements(new.source_payload->'entitlement_month_allocations') x where (x->>'entitlement_month')::date=a.entitlement_month);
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
$function$;
CREATE OR REPLACE FUNCTION private.portal_mcp_apply_generic_row(p_row jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'private', 'pg_temp'
AS $function$
declare
  v jsonb:=p_row->'values';
  rid uuid:=nullif(p_row->>'record_id','')::uuid;
  expected integer:=nullif(p_row->>'expected_row_version','')::integer;
  result jsonb;
  tx public.bank_transactions;
  already_allocated numeric;
begin
  if p_row->>'entity'='government_funding_records' then
    perform set_config('private.rule72_batch_id',coalesce(p_row->>'_batch_id',''),true);
  end if;
  if p_row->>'entity'<>'bank_transaction_contexts' then
    return private.portal_mcp_apply_generic_before_bank_context_resolution_v1(p_row);
  end if;

  -- Allow only governed, source-exact information-only context repair. No bank transaction or allocation is created.
  if rid is null then
    if not private.portal_is_authorized(auth.uid(),'OPERATIONS.WRITE') or not exists(select 1 from public.portal_role_assignments ra join public.portal_roles r using(role_code) where ra.user_id=auth.uid() and ra.role_code='DIRECTOR' and r.is_active and ra.revoked_at is null and ra.valid_from<=now() and (ra.valid_until is null or ra.valid_until>now())) then
      raise exception 'Director authorization required' using errcode='42501';
    end if;
    if nullif(p_row->>'_batch_id','') is null or nullif(p_row->>'_approval_id','') is null then raise exception 'Governed operational workflow required' using errcode='42501'; end if;
    if jsonb_typeof(v) is distinct from 'object' or exists(select 1 from jsonb_object_keys(v) k where k not in ('bank_transaction_id','source_record_id','classification_status','affects_budget','allocation_amount','source_classification')) or v->>'classification_status' is distinct from 'RESOLVED' or v->'affects_budget' is distinct from 'false'::jsonb or jsonb_typeof(v->'source_classification') is distinct from 'object' or length(trim(coalesce(v->'source_classification'->>'resolution_type','')))=0 or length(trim(coalesce(v->'source_classification'->>'evidence','')))=0 then
      raise exception 'Only source-backed information-only context creation is supported' using errcode='22023';
    end if;
    select * into tx from public.bank_transactions where bank_transaction_id=(v->>'bank_transaction_id')::uuid for update;
    if not found or nullif(v->>'source_record_id','') is null or tx.source_payload->>'source_record_id' is distinct from v->>'source_record_id' or coalesce((v->>'allocation_amount')::numeric,0)<=0 then
      raise exception 'Immutable bank source identity or amount mismatch' using errcode='22023';
    end if;
    if exists(select 1 from public.bank_transaction_contexts c where c.bank_transaction_id=tx.bank_transaction_id) then
      raise exception 'Bank context already exists; creation refused' using errcode='23505';
    end if;
    select coalesce(sum(a.allocation_amount),0) into already_allocated from public.bank_allocations a where a.bank_transaction_id=tx.bank_transaction_id;
    if already_allocated<0 or abs(tx.amount)-already_allocated is distinct from (v->>'allocation_amount')::numeric or (already_allocated>0 and v->'source_classification'->>'resolution_type' not in ('PRIOR_YEAR_INFORMATION_ONLY','PARENT_MASAV_INFORMATION_ONLY')) then
      raise exception 'Information-only context must reconcile the exact remaining original amount; mixed split requires supported source decision' using errcode='22023';
    end if;
    insert into public.bank_transaction_contexts(bank_transaction_id,context_index,source_record_id,allocation_amount,movement_type,classification_status,source_classification,affects_budget,created_by_user_id,updated_by_user_id)
    values(tx.bank_transaction_id,1,v->>'source_record_id',(v->>'allocation_amount')::numeric,tx.movement_type,'RESOLVED',(v->'source_classification')||jsonb_build_object('affects_budget',false,'source_fingerprint',tx.source_fingerprint,'source_record_id',v->>'source_record_id','transaction_date',tx.transaction_date,'reference_number',tx.reference_number,'governed_batch_id',p_row->>'_batch_id','approval_id',p_row->>'_approval_id'),false,auth.uid(),auth.uid())
    returning to_jsonb(bank_transaction_contexts.*) into result;
    return result;
  end if;
  if expected is null then
    raise exception 'bank_transaction_contexts is update-only and requires record_id and expected_row_version'
      using errcode='22023';
  end if;
  if jsonb_typeof(v)<>'object' or v='{}'::jsonb or exists(
    select 1 from jsonb_object_keys(v) key
    where key not in (
      'classification_status','allocation_unit_id','daycare_id',
      'budget_category_id','budget_month','movement_type',
      'allocation_amount','source_classification','affects_budget'
    )
  ) then
    raise exception 'Unsupported or empty field set' using errcode='22023';
  end if;
  if v ? 'source_classification' and jsonb_typeof(v->'source_classification')<>'object' then
    raise exception 'source_classification must be a JSON object' using errcode='22023';
  end if;

  update public.bank_transaction_contexts c
     set classification_status=case when v ? 'classification_status' then v->>'classification_status' else c.classification_status end,
         allocation_unit_id=case when v ? 'allocation_unit_id' then nullif(v->>'allocation_unit_id','')::uuid else c.allocation_unit_id end,
         daycare_id=case when v ? 'daycare_id' then nullif(v->>'daycare_id','')::uuid else c.daycare_id end,
         budget_category_id=case when v ? 'budget_category_id' then nullif(v->>'budget_category_id','')::uuid else c.budget_category_id end,
         budget_month=case when v ? 'budget_month' then nullif(v->>'budget_month','')::date else c.budget_month end,
         movement_type=case when v ? 'movement_type' then nullif(v->>'movement_type','') else c.movement_type end,
         allocation_amount=case when v ? 'allocation_amount' then (v->>'allocation_amount')::numeric else c.allocation_amount end,
         affects_budget=case when v ? 'affects_budget' then (v->>'affects_budget')::boolean else c.affects_budget end,
         source_classification=c.source_classification
           || case when v ? 'source_classification' then v->'source_classification' else '{}'::jsonb end
           || case when v ? 'affects_budget' then jsonb_build_object('affects_budget',(v->>'affects_budget')::boolean) else '{}'::jsonb end,
         updated_at=now(),
         updated_by_user_id=auth.uid(),
         row_version=c.row_version+1
   where c.bank_transaction_context_id=rid
     and c.row_version=expected
  returning to_jsonb(c.*) into result;

  if result is null then
    raise exception 'Concurrent update or missing record' using errcode='P0001';
  end if;

  if (result->>'classification_status')='RESOLVED'
     and not (result->>'affects_budget')::boolean then
    if nullif(result->>'allocation_unit_id','') is not null
       or nullif(result->>'daycare_id','') is not null
       or nullif(result->>'budget_category_id','') is not null then
      raise exception 'Information-only resolutions cannot retain budget allocation dimensions'
        using errcode='22023';
    end if;
    if exists(
      select 1 from public.bank_allocations a
      where a.bank_transaction_id=(result->>'bank_transaction_id')::uuid
    ) and not exists (
      select 1 from public.bank_transactions t
      where t.bank_transaction_id=(result->>'bank_transaction_id')::uuid
        and result->'source_classification'->>'resolution_type'='PRIOR_YEAR_INFORMATION_ONLY'
        and nullif(result->'source_classification'->>'evidence','') is not null
        and nullif(result->>'budget_month','')::date < make_date(extract(year from t.transaction_date)::int-case when extract(month from t.transaction_date)<9 then 1 else 0 end,9,1)
        and abs(t.amount)=(select coalesce(sum(a.allocation_amount),0) from public.bank_allocations a where a.bank_transaction_id=t.bank_transaction_id)
           +(select coalesce(sum(c.allocation_amount),0) from public.bank_transaction_contexts c where c.bank_transaction_id=t.bank_transaction_id and c.classification_status='RESOLVED' and not c.affects_budget)
    ) then
      raise exception 'Information-only resolution conflicts with an existing bank allocation'
        using errcode='22023';
    end if;
  elsif (result->>'classification_status')='RESOLVED'
        and (result->>'affects_budget')::boolean then
    if (nullif(result->>'allocation_unit_id','') is null and nullif(result->>'daycare_id','') is null)
       or nullif(result->>'budget_category_id','') is null
       or nullif(result->>'budget_month','') is null
       or nullif(result->>'movement_type','') is null then
      raise exception 'Budget-impacting resolutions require unit/daycare, category, month and movement type'
        using errcode='22023';
    end if;
  end if;

  if nullif(result->>'daycare_id','') is not null
     and nullif(result->>'allocation_unit_id','') is not null
     and not exists(
       select 1 from public.daycares d
       where d.daycare_id=(result->>'daycare_id')::uuid
         and d.allocation_unit_id=(result->>'allocation_unit_id')::uuid
     ) then
    raise exception 'daycare_id does not belong to allocation_unit_id' using errcode='22023';
  end if;

  return result;
end
$function$;
CREATE OR REPLACE FUNCTION private.portal_financial_income_movements_v1()
 RETURNS TABLE(economic_month date, cash_month date, allocation_unit_id uuid, source_type text, amount numeric, source_key text, quality_status text)
 LANGUAGE sql
 STABLE
 SET search_path TO 'pg_catalog', 'public', 'private', 'pg_temp'
AS $function$
with receipts as (
 select b.child_month_account_id,count(distinct coalesce(date_trunc('month',r.receipt_date)::date,r.reporting_month)) n,min(coalesce(date_trunc('month',r.receipt_date)::date,r.reporting_month)) mo
 from public.collection_receipts r join public.daycare_billing_records b using(daycare_billing_record_id) group by 1
), parent as (
 select s.account_month economic_month,case when r.n>1 then null else coalesce(r.mo,s.account_month) end cash_month,d.allocation_unit_id,v.source_type,v.amount,s.child_month_account_id::text source_key,case when r.n>1 then 'AMBIGUOUS_PARENT_PAYMENT_MONTH' when r.mo is null and v.amount<>0 then 'APPROVED_MATCHED_REPORT_MONTH_NO_RECEIPT' else 'APPROVED_MATCHED_REPORT_MONTH' end quality_status
 from public.child_month_financial_summary s join public.daycares d using(daycare_id) left join receipts r using(child_month_account_id)
 cross join lateral (values('PARENT_TUITION',s.parent_tuition_paid),('PARENT_OTHER',s.other_charges_paid)) v(source_type,amount)
 where v.amount<>0
), govt as materialized (
 select g.*,d.allocation_unit_id,case when g.source_system='welfare_reports' then 'WELFARE' when lower(g.source_system) in ('tama_government_funding','tamat_reports') then 'TAMAT' else 'GOVERNMENT_OTHER' end src,
 case when g.source_system='welfare_reports' then coalesce(nullif(g.source_payload->>'report_processing_month','')::date,g.funding_month) else g.funding_month end cash_mo
 from public.government_funding_records g left join public.daycares d on d.daycare_id=g.daycare_id where g.financial_posting_status='POSTED'
), normal as materialized (
 select g.government_funding_record_id gid,coalesce(a.entitlement_month,g.funding_month) mo,coalesce(d.allocation_unit_id,g.allocation_unit_id) unit,a.adjustment_amount amt,case when a.entitlement_month is null or a.daycare_id is null then 'MISSING_COMPONENT_ATTRIBUTION' else 'NORMALIZED_ENTITLEMENT' end status
 from govt g join public.government_funding_allocations a using(government_funding_record_id) left join public.daycares d on d.daycare_id=a.daycare_id where g.src<>'WELFARE'
), legacy as materialized (
 select g.government_funding_record_id gid,coalesce(nullif(e->>'entitlement_month','')::date,g.funding_month) mo,g.allocation_unit_id unit,coalesce(e->>'adjustment_amount',e->>'entitlement_amount')::numeric amt,case when nullif(e->>'entitlement_month','') is null then 'MISSING_COMPONENT_ATTRIBUTION' else 'LEGACY_ENTITLEMENT_DETAIL' end status
 from govt g cross join lateral jsonb_array_elements(case when jsonb_typeof(g.source_payload->'entitlement_details')='array' then g.source_payload->'entitlement_details' else '[]'::jsonb end) e
 where g.src<>'WELFARE' and not exists(select 1 from normal n where n.gid=g.government_funding_record_id)
), components as materialized (
 select * from normal union all select * from legacy
 union all select g.government_funding_record_id,coalesce(nullif(g.source_payload->>'entitlement_month','')::date,g.funding_month),g.allocation_unit_id,g.amount,case when g.src='WELFARE' then 'WELFARE_REPORTING_MONTH' when nullif(g.source_payload->>'entitlement_month','') is null then 'MISSING_ENTITLEMENT_MONTH' else 'SINGLE_ENTITLEMENT' end
 from govt g where not exists(select 1 from normal n where n.gid=g.government_funding_record_id) and not exists(select 1 from legacy l where l.gid=g.government_funding_record_id)
), residual as (
 select g.government_funding_record_id gid,g.funding_month mo,g.allocation_unit_id unit,g.amount-coalesce(sum(c.amt),0) amt,'UNRECONCILED_ENTITLEMENT_RESIDUAL'::text status
 from govt g left join components c on c.gid=g.government_funding_record_id group by g.government_funding_record_id,g.funding_month,g.allocation_unit_id,g.amount having g.amount<>coalesce(sum(c.amt),0)
), gov_out as (
 select c.mo,g.cash_mo,c.unit,g.src,c.amt,g.government_funding_record_id::text,c.status from (select * from components union all select * from residual) c join govt g on g.government_funding_record_id=c.gid
), adj as (
 select coalesce(a.related_month,m.account_month,a.posting_month),a.posting_month,d.allocation_unit_id,'CHILD_ADJUSTMENT',a.amount,a.child_financial_adjustment_id::text,case when a.posting_month is null then 'MISSING_ADJUSTMENT_PAYMENT_MONTH' else 'CHILD_LEDGER_ADJUSTMENT' end
 from public.child_financial_adjustments a left join public.child_month_accounts m using(child_month_account_id) left join public.daycares d on d.daycare_id=coalesce(a.daycare_id,m.daycare_id)
)
select * from parent union all select * from gov_out union all select * from adj
$function$;
DROP TRIGGER trg_sync_government_funding_posting_account ON public.government_funding_records;
CREATE TRIGGER trg_sync_government_funding_posting_account BEFORE INSERT OR UPDATE OF child_id,daycare_id,funding_month,financial_posting_status,amount,source_payload,source_system,source_record_id,government_funding_report_id ON public.government_funding_records FOR EACH ROW EXECUTE FUNCTION private.sync_government_funding_posting_account();
DROP TRIGGER trg_sync_government_funding_allocations ON public.government_funding_records;
CREATE TRIGGER trg_sync_government_funding_allocations AFTER INSERT OR UPDATE OF child_id,daycare_id,source_payload,funding_month,amount,financial_posting_status,source_system,source_record_id,government_funding_report_id ON public.government_funding_records FOR EACH ROW EXECUTE FUNCTION private.sync_government_funding_allocations();
CREATE OR REPLACE FUNCTION private.portal_rule72_guard_component_write_v1() RETURNS trigger LANGUAGE plpgsql SET search_path TO pg_catalog,public,private,pg_temp AS $f$
begin
 if pg_trigger_depth()<2 and exists(select 1 from public.government_funding_records g where g.government_funding_record_id=case when tg_op='DELETE' then old.government_funding_record_id else new.government_funding_record_id end and lower(g.source_system) in ('tama_government_funding','tamat_reports')) then raise exception 'Rule 72: correct entitlement detail on source receipt, not derived component' using errcode='22023';end if;
 if tg_op='DELETE' then return old;end if;return new;
end $f$;
REVOKE ALL ON FUNCTION private.portal_rule72_guard_component_write_v1() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER trg_rule72_guard_component_write BEFORE INSERT OR UPDATE OR DELETE ON public.government_funding_allocations FOR EACH ROW EXECUTE FUNCTION private.portal_rule72_guard_component_write_v1();
CREATE OR REPLACE FUNCTION private.portal_rule72_guard_report_month_v1() RETURNS trigger LANGUAGE plpgsql SET search_path TO pg_catalog,public,private,pg_temp AS $f$
begin if new.report_month is distinct from old.report_month and exists(select 1 from public.government_funding_records g where g.government_funding_report_id=old.government_funding_report_id and lower(g.source_system) in ('tama_government_funding','tamat_reports') and g.financial_posting_status='POSTED') then raise exception 'Rule 72: report month cannot change while posted receipts exist' using errcode='22023';end if;return new;end $f$;
REVOKE ALL ON FUNCTION private.portal_rule72_guard_report_month_v1() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER trg_rule72_guard_report_month BEFORE UPDATE OF report_month ON public.government_funding_reports FOR EACH ROW EXECUTE FUNCTION private.portal_rule72_guard_report_month_v1();