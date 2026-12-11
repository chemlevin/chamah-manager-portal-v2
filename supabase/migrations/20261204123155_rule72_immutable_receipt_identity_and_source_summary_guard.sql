CREATE OR REPLACE FUNCTION private.portal_rule72_posting_v1(p_new government_funding_records)
 RETURNS government_funding_records
 LANGUAGE plpgsql
 SET search_path TO 'pg_catalog', 'public', 'private', 'pg_temp'
AS $function$
declare r public.government_funding_reports; authoritative text; comps jsonb; nid text; cid uuid; n int; place uuid; fallback uuid; report_name text; reason text; aid uuid; account_daycare uuid; bid text; b_uuid uuid; ekey text; eid uuid;
begin
 select * into r from public.government_funding_reports where government_funding_report_id=p_new.government_funding_report_id;
 if not found or p_new.funding_month is distinct from r.report_month or p_new.funding_month<>date_trunc('month',p_new.funding_month)::date then raise exception 'Rule 72: funding month must equal original report month' using errcode='22023';end if;
 if p_new.source_payload->>'report_month' is not null and (p_new.source_payload->>'report_month')::date is distinct from p_new.funding_month then raise exception 'Rule 72: source report month mismatch' using errcode='22023';end if;
 if p_new.source_payload->>'report_payment_month' is not null and (p_new.source_payload->>'report_payment_month')::date is distinct from p_new.funding_month then raise exception 'Rule 72: source payment month mismatch' using errcode='22023';end if;
 if p_new.source_payload->>'posting_month' is not null and (p_new.source_payload->>'posting_month')::date is distinct from p_new.funding_month then raise exception 'Rule 72: receipt cannot move to entitlement month' using errcode='22023';end if;
 if p_new.child_id is null and nullif(trim(p_new.source_payload->>'national_id'),'') is null and p_new.child_count is not null and p_new.source_payload->>'posting_status_reason'='REPORT_SUMMARY_EVIDENCE_NOT_CHILD_FINANCIAL_MOVEMENT' then
   p_new.financial_posting_status:='EVIDENCE_ONLY';p_new.posting_status_reason:='REPORT_SUMMARY_EVIDENCE_NOT_CHILD_FINANCIAL_MOVEMENT';p_new.child_month_account_id:=null;return p_new;
 end if;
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
end $function$;
CREATE OR REPLACE FUNCTION private.portal_mcp_apply_generic_before_bank_context_resolution_v1(p_row jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'private', 'pg_temp'
AS $function$
declare
 e text:=p_row->>'entity'; v jsonb:=p_row->'values';
 rid uuid:=nullif(p_row->>'record_id','')::uuid;
 payload jsonb; authoritative numeric; proposed numeric;
begin
 -- TAMAT authority is checked centrally by the receipt trigger against source evidence, including new normalized payloads.
 if e='government_funding_records' and v ? 'amount' and lower(coalesce(v->>'source_system',(select source_system from public.government_funding_records where government_funding_record_id=rid),'')) not in ('tama_government_funding','tamat_reports') then
   payload:=v->'source_payload';
   if payload is null and rid is not null then
     select source_payload into payload from public.government_funding_records
      where government_funding_record_id=rid;
   end if;
   authoritative:=nullif(payload#>>'{original_values,0,numeric_values,ministry_with_refund,value}','')::numeric;
   proposed:=nullif(v->>'amount','')::numeric;
   if proposed is distinct from authoritative then
     if proposed=0 and authoritative is null then null;
     elsif rid is null
       and payload->>'authoritative_amount_field'='ministry_with_refund'
       and payload->>'report_scope'='REPORT_1_ONLY'
       and replace(coalesce(payload->>'raw_text',''),',','') ~ ('(^|[^0-9])'||proposed::text||'([^0-9]|$)')
     then null;
     else
       raise exception 'amount must equal source_payload original ministry_with_refund value' using errcode='22023';
     end if;
   end if;
 end if;
 return private.portal_mcp_apply_generic_before_tamat_governance_v1(p_row);
end
$function$;
CREATE OR REPLACE FUNCTION private.portal_rule72_guard_report_month_v1()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'pg_catalog', 'public', 'private', 'pg_temp'
AS $function$
begin if (new.report_month is distinct from old.report_month or new.report_identity is distinct from old.report_identity or new.institution_symbol is distinct from old.institution_symbol) and exists(select 1 from public.government_funding_records g where g.government_funding_report_id=old.government_funding_report_id and lower(g.source_system) in ('tama_government_funding','tamat_reports') and g.financial_posting_status='POSTED') then raise exception 'Rule 72: report month cannot change while posted receipts exist' using errcode='22023';end if;return new;end $function$;
CREATE OR REPLACE FUNCTION private.portal_rule72_guard_receipt_identity_v1() RETURNS trigger LANGUAGE plpgsql SET search_path TO pg_catalog,public,private,pg_temp AS $f$
begin
 if lower(coalesce(old.source_system,'')) in ('tama_government_funding','tamat_reports') and old.financial_posting_status='POSTED' and (new.funding_month is distinct from old.funding_month or new.government_funding_report_id is distinct from old.government_funding_report_id or new.source_system is distinct from old.source_system or new.source_record_id is distinct from old.source_record_id) then raise exception 'Rule 72: original posted receipt identity and month are immutable; use governed supersession for a source replacement' using errcode='22023';end if;
 return new;
end $f$;
REVOKE ALL ON FUNCTION private.portal_rule72_guard_receipt_identity_v1() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER trg_rule72_guard_receipt_identity BEFORE UPDATE ON public.government_funding_records FOR EACH ROW EXECUTE FUNCTION private.portal_rule72_guard_receipt_identity_v1();
DROP TRIGGER trg_sync_government_funding_posting_account ON public.government_funding_records;
CREATE TRIGGER trg_sync_government_funding_posting_account BEFORE INSERT OR UPDATE OF child_id,daycare_id,funding_month,financial_posting_status ON public.government_funding_records FOR EACH ROW WHEN (lower(coalesce(new.source_system,'')) NOT IN ('tama_government_funding','tamat_reports')) EXECUTE FUNCTION private.sync_government_funding_posting_account();
CREATE TRIGGER trg_rule72_posting_account BEFORE INSERT OR UPDATE OF child_id,daycare_id,funding_month,financial_posting_status,amount,source_payload,source_system,source_record_id,government_funding_report_id,child_month_account_id ON public.government_funding_records FOR EACH ROW WHEN (lower(coalesce(new.source_system,'')) IN ('tama_government_funding','tamat_reports')) EXECUTE FUNCTION private.sync_government_funding_posting_account();
DROP TRIGGER trg_sync_government_funding_allocations ON public.government_funding_records;
CREATE TRIGGER trg_sync_government_funding_allocations AFTER INSERT OR UPDATE OF child_id,daycare_id,source_payload ON public.government_funding_records FOR EACH ROW WHEN (lower(coalesce(new.source_system,'')) NOT IN ('tama_government_funding','tamat_reports')) EXECUTE FUNCTION private.sync_government_funding_allocations();
CREATE TRIGGER trg_rule72_sync_allocations AFTER INSERT OR UPDATE OF child_id,daycare_id,source_payload,funding_month,amount,financial_posting_status,source_system,source_record_id,government_funding_report_id,child_month_account_id ON public.government_funding_records FOR EACH ROW WHEN (lower(coalesce(new.source_system,'')) IN ('tama_government_funding','tamat_reports')) EXECUTE FUNCTION private.sync_government_funding_allocations();
DROP TRIGGER trg_rule72_guard_report_month ON public.government_funding_reports;
CREATE TRIGGER trg_rule72_guard_report_month BEFORE UPDATE OF report_month,report_identity,institution_symbol ON public.government_funding_reports FOR EACH ROW EXECUTE FUNCTION private.portal_rule72_guard_report_month_v1();