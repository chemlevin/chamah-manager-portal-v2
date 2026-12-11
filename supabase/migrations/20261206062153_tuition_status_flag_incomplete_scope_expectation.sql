CREATE OR REPLACE FUNCTION public.portal_mcp_tuition_collection_status(p_from_month date, p_to_month date, p_daycare_id uuid DEFAULT NULL::uuid, p_child_id uuid DEFAULT NULL::uuid, p_classroom_id uuid DEFAULT NULL::uuid, p_mode text DEFAULT 'summary'::text, p_limit integer DEFAULT 50, p_offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public', 'private', 'pg_temp'
AS $function$
DECLARE result jsonb;
BEGIN
 PERFORM private.portal_require_action('DATA.READ');
 IF NOT EXISTS(SELECT 1 FROM public.portal_role_assignments ra JOIN public.portal_roles r USING(role_code) WHERE ra.user_id=auth.uid() AND ra.role_code='DIRECTOR' AND r.is_active AND ra.revoked_at IS NULL AND ra.valid_from<=now() AND (ra.valid_until IS NULL OR ra.valid_until>now())) THEN RAISE EXCEPTION 'Director authorization required' USING ERRCODE='42501';END IF;
 IF p_from_month IS NULL OR p_to_month IS NULL OR p_from_month<>date_trunc('month',p_from_month)::date OR p_to_month<>date_trunc('month',p_to_month)::date OR p_from_month>p_to_month OR p_to_month>p_from_month+interval '12 months' OR p_mode IS NULL OR p_mode NOT IN ('summary','gaps','missing','detail','classes') OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 OR p_offset IS NULL OR p_offset<0 OR (p_mode='detail' AND p_child_id IS NULL) THEN RAISE EXCEPTION 'Invalid tuition status scope, month range or mode' USING ERRCODE='22023';END IF;
 IF p_child_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.children c WHERE c.child_id=p_child_id) THEN RAISE EXCEPTION 'Unknown child' USING ERRCODE='22023';END IF;
 IF p_daycare_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.daycares d WHERE d.daycare_id=p_daycare_id) THEN RAISE EXCEPTION 'Unknown daycare' USING ERRCODE='22023';END IF;
 IF p_classroom_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.classrooms c WHERE c.classroom_id=p_classroom_id AND (p_daycare_id IS NULL OR c.daycare_id=p_daycare_id)) THEN RAISE EXCEPTION 'Unknown classroom or classroom outside daycare scope' USING ERRCODE='22023';END IF;
 WITH rows AS MATERIALIZED(
 SELECT x.* FROM private.portal_tuition_child_month_v1(p_from_month,p_to_month)x
 WHERE (p_child_id IS NULL OR x.child_id=p_child_id) AND (p_daycare_id IS NULL OR x.daycare_id=p_daycare_id) AND (p_classroom_id IS NULL OR x.classroom_id=p_classroom_id)
 ), child_totals AS MATERIALIZED(
 SELECT x.child_id,count(*) months,bool_and(x.complete) complete,bool_and(x.tariff IS NOT NULL) tariff_complete,
 sum(x.tariff) known_expected,sum(x.parent_due) known_parent_due,bool_and(x.parent_due_verified) parent_due_complete,
 sum(x.parent_matched) parent_matched,sum(x.parent_refunds) parent_refunds,sum(x.tamat) tamat,sum(x.welfare) welfare,sum(x.known_net) known_net,
 CASE WHEN bool_and(x.complete) THEN sum(x.tariff-x.known_net) END gap,
 CASE WHEN bool_and(x.parent_due_verified) THEN greatest(sum(x.parent_due-x.parent_matched+x.parent_refunds),0) END verified_parent_payment_gap,
 count(*) FILTER(WHERE NOT x.complete) incomplete_months
 FROM rows x GROUP BY 1
 ), child_gaps AS MATERIALIZED(
 SELECT ct.*,CASE WHEN ct.complete THEN greatest(ct.gap,0) END shortfall,CASE WHEN ct.complete THEN greatest(-ct.gap,0) END surplus,
 CASE WHEN ct.complete AND ct.parent_due_complete THEN least(greatest(ct.gap,0),ct.verified_parent_payment_gap) END explained_parent_gap,
 CASE WHEN ct.complete THEN greatest(ct.gap,0)-coalesce(CASE WHEN ct.parent_due_complete THEN least(greatest(ct.gap,0),ct.verified_parent_payment_gap) END,0) END unexplained_gap
 FROM child_totals ct
 ), orphan AS(
 SELECT coalesce(sum(g.amount) FILTER(WHERE lower(g.source_system) IN('tama_government_funding','tamat_reports')),0) tamat,
 coalesce(sum(g.amount) FILTER(WHERE lower(g.source_system)='welfare_reports'),0) welfare,count(*) n
 FROM public.government_funding_records g WHERE g.financial_posting_status='POSTED' AND g.child_id IS NULL AND g.funding_month BETWEEN p_from_month AND p_to_month AND (p_daycare_id IS NULL OR g.daycare_id=p_daycare_id) AND p_child_id IS NULL AND p_classroom_id IS NULL
 ), totals AS(
 SELECT jsonb_build_object('children',count(*),'complete_children',count(*) FILTER(WHERE complete),'incomplete_children',count(*) FILTER(WHERE NOT complete),
 'child_months',coalesce(sum(months),0),'incomplete_child_months',coalesce(sum(incomplete_months),0),
 'known_expected',sum(known_expected),'expected',CASE WHEN count(*)>0 AND bool_and(tariff_complete) THEN sum(known_expected) END,
 'known_parent_due',sum(known_parent_due),'parent_due',CASE WHEN count(*)>0 AND bool_and(parent_due_complete) THEN sum(known_parent_due) END,
 'parent_matched',coalesce(sum(parent_matched),0),'parent_refunds',coalesce(sum(parent_refunds),0),'tamat',coalesce(sum(tamat),0)+(SELECT tamat FROM orphan),'welfare',coalesce(sum(welfare),0)+(SELECT welfare FROM orphan),
 'known_net',coalesce(sum(known_net),0)+(SELECT tamat+welfare FROM orphan),
 'known_shortfall_complete_children',coalesce(sum(shortfall),0),'known_surplus_complete_children',coalesce(sum(surplus),0),
 'known_parent_gap',coalesce(sum(explained_parent_gap),0),'unexplained_gap',coalesce(sum(unexplained_gap),0),
 'tamat_gap',NULL,'welfare_gap',NULL,
 'unlinked_government_receipts',(SELECT n FROM orphan),'unlinked_tamat',(SELECT tamat FROM orphan),'unlinked_welfare',(SELECT welfare FROM orphan),
 'incomplete_child_known_net',coalesce(sum(known_net) FILTER(WHERE NOT complete),0),
 'incomplete_child_known_expected',sum(known_expected) FILTER(WHERE NOT complete)) value FROM child_gaps
 ), period_presence AS(
 SELECT count(*) FILTER(WHERE NOT EXISTS(SELECT 1 FROM rows x WHERE x.reporting_month=mo::date)) empty_months FROM generate_series(p_from_month,p_to_month,interval '1 month') mo
 ), occupancy_by_class AS (
 SELECT e.reporting_month,e.classroom_id,cl.daycare_id,sum(e.children_count) approved_count FROM public.monthly_enrollment e JOIN public.classrooms cl USING(classroom_id) WHERE e.reporting_month BETWEEN p_from_month AND p_to_month AND p_child_id IS NULL AND (p_daycare_id IS NULL OR cl.daycare_id=p_daycare_id) AND (p_classroom_id IS NULL OR cl.classroom_id=p_classroom_id) GROUP BY 1,2,3
 ), named_by_class AS (
 SELECT x.reporting_month,x.classroom_id,x.daycare_id,count(*) named_count FROM rows x WHERE x.classroom_id IS NOT NULL GROUP BY 1,2,3
 ), occupancy_comparison AS (
 SELECT coalesce(sum(o.approved_count),0) approved_count,coalesce(sum(n.named_count),0) named_count,coalesce(sum(greatest(coalesce(o.approved_count,0)-coalesce(n.named_count,0),0)),0) unnamed_count,coalesce(sum(greatest(coalesce(n.named_count,0)-coalesce(o.approved_count,0),0)),0) excess_named_count,count(*) FILTER(WHERE o.approved_count IS NULL OR n.named_count IS NULL OR o.approved_count<>n.named_count) mismatches FROM occupancy_by_class o FULL JOIN named_by_class n USING(reporting_month,classroom_id,daycare_id)
 ), quality AS(
 SELECT jsonb_build_object('approved_occupancy_child_months',CASE WHEN p_child_id IS NULL THEN (SELECT approved_count FROM occupancy_comparison) END,'named_placement_child_months',CASE WHEN p_child_id IS NULL THEN (SELECT named_count FROM occupancy_comparison) END,'unnamed_occupancy_child_months',CASE WHEN p_child_id IS NULL THEN (SELECT unnamed_count FROM occupancy_comparison) END,'excess_named_child_months',CASE WHEN p_child_id IS NULL THEN (SELECT excess_named_count FROM occupancy_comparison) END,'occupancy_class_month_mismatches',CASE WHEN p_child_id IS NULL THEN (SELECT mismatches FROM occupancy_comparison) END,'empty_scope_months',(SELECT empty_months FROM period_presence),'source_daycare_mismatch_child_months',count(*) FILTER(WHERE source_daycare_mismatch),'missing_age_child_months',count(*) FILTER(WHERE age_group_code IS NULL),'missing_tariff_child_months',count(*) FILTER(WHERE tariff IS NULL),'missing_or_unverified_parent_charge_months',count(*) FILTER(WHERE NOT parent_due_verified),'issue_counts',coalesce((SELECT jsonb_object_agg(q.issue,q.n) FROM (SELECT issue,count(*) n FROM rows x CROSS JOIN LATERAL unnest(x.issues) issue GROUP BY issue) q),'{}')) value FROM rows
 ), class_child AS(
 SELECT x.classroom_id,x.daycare_id,x.child_id,bool_and(x.complete) complete,sum(x.tariff) known_expected,sum(x.parent_matched) parent_matched,sum(x.parent_refunds) parent_refunds,sum(x.tamat) tamat,sum(x.welfare) welfare,sum(x.known_net) known_net,CASE WHEN bool_and(x.complete) THEN sum(x.tariff-x.known_net) END gap FROM rows x GROUP BY 1,2,3
 ), class_totals AS(
 SELECT cc.classroom_id,cc.daycare_id,count(*) children,count(*) FILTER(WHERE NOT cc.complete) incomplete_children,sum(cc.known_expected) known_expected,sum(cc.parent_matched) parent_matched,sum(cc.parent_refunds) parent_refunds,sum(cc.tamat) tamat,sum(cc.welfare) welfare,sum(cc.known_net) known_net,coalesce(sum(greatest(cc.gap,0)) FILTER(WHERE cc.complete),0) known_shortfall,coalesce(sum(greatest(-cc.gap,0)) FILTER(WHERE cc.complete),0) known_surplus FROM class_child cc GROUP BY 1,2
 )
 SELECT jsonb_build_object('report_version','TUITION_COLLECTION_STATUS_V1','mode',p_mode,'from_month',p_from_month,'to_month',p_to_month,'daycare_id',p_daycare_id,'child_id',p_child_id,'classroom_id',p_classroom_id,'totals',t.value,'quality',q.value,
 'semantics',jsonb_build_object('gap_basis','PER_CHILD_PERIOD_NET_THEN_SEPARATE_SHORTFALL_SURPLUS','tariff_basis','APPROVED_MONTHLY_TARIFF','parent_due_basis','VERIFIED_MONTHLY_SOURCE_CHARGE_ONLY_NO_EXTRAPOLATION','government_basis','POSTED_RECEIPT_MONTH_ONLY','government_coverage','NETWORK_MONTH_PRESENCE_NOT_FULL_RECONCILIATION','unknown_government_entitlement','NOT_ATTRIBUTED_AS_DEBT','placement_basis','COMMITTED_MONTHLY_PLACEMENT_ELSE_SOURCE_DAYCARE_FLAGGED','refund_basis','ONLY_EXPLICIT_TUITION_REFUND_NOT_ALREADY_NETTED','data_complete_is_provisional',true),
 'detail',CASE WHEN p_mode IN ('gaps','missing') THEN (SELECT coalesce(jsonb_agg(to_jsonb(z) ORDER BY z.incomplete_months DESC,abs(coalesce(z.gap,0)) DESC,z.child_id),'[]') FROM (SELECT cg.*,concat_ws(' ',c.first_name,c.last_name) child_name FROM child_gaps cg JOIN public.children c USING(child_id) WHERE (p_mode='gaps' AND cg.complete AND cg.gap<>0) OR (p_mode='missing' AND NOT cg.complete) ORDER BY cg.incomplete_months DESC,abs(coalesce(cg.gap,0)) DESC,cg.child_id LIMIT p_limit OFFSET p_offset)z)
 WHEN p_mode='detail' THEN (SELECT coalesce(jsonb_agg(to_jsonb(x)-'source_refs'||jsonb_build_object('source_refs',x.source_refs,'parent_installment_count',x.parent_installments,'known_parent_due_school_year_to_date',(SELECT sum(c.amount_charged) FROM public.child_charge_components c JOIN public.school_year_months ym ON ym.start_date=c.billing_month JOIN public.school_year_months rm ON rm.start_date=x.reporting_month AND rm.school_year_id=ym.school_year_id WHERE c.child_id=x.child_id AND c.component_type='TUITION' AND c.billing_month<=x.reporting_month AND c.source_system='clicktack_collection_details' AND CASE WHEN c.source_payload->>'charged' ~ '^-?[0-9]+([.][0-9]+)?$' THEN (c.source_payload->>'charged')::numeric=c.amount_charged ELSE false END),'parent_due_to_date_basis','KNOWN_VERIFIED_CHARGES_ONLY_NOT_ASSUMED_INSTALLMENT_SCHEDULE','daycare_name',d.display_name,'classroom_name',cl.display_name,'tamat_entitlement_detail',(SELECT coalesce(jsonb_agg(jsonb_build_object('receipt_id',g.government_funding_record_id,'receipt_amount',g.amount,'receipt_month',g.funding_month,'source_file',gr.source_file,'entitlement_details',coalesce(g.source_payload->'entitlement_month_allocations',g.source_payload->'entitlement_details',jsonb_build_array(jsonb_build_object('entitlement_month',g.source_payload->>'entitlement_month','grade',g.source_payload->>'grade','entitlement_amount',g.amount)))) ORDER BY g.government_funding_record_id),'[]') FROM public.government_funding_records g JOIN public.government_funding_reports gr USING(government_funding_report_id) WHERE g.child_id=x.child_id AND g.funding_month=x.reporting_month AND g.financial_posting_status='POSTED' AND lower(g.source_system) IN('tama_government_funding','tamat_reports'))) ORDER BY x.reporting_month),'[]') FROM rows x LEFT JOIN public.daycares d USING(daycare_id) LEFT JOIN public.classrooms cl USING(classroom_id))
 WHEN p_mode='classes' THEN (SELECT coalesce(jsonb_agg(to_jsonb(ct)||jsonb_build_object('classroom_name',cl.display_name,'daycare_name',d.display_name) ORDER BY d.display_name,cl.display_name),'[]') FROM class_totals ct LEFT JOIN public.classrooms cl ON cl.classroom_id=ct.classroom_id LEFT JOIN public.daycares d ON d.daycare_id=ct.daycare_id)
 ELSE NULL END,
 'pagination',CASE WHEN p_mode IN ('gaps','missing') THEN jsonb_build_object('limit',p_limit,'offset',p_offset,'total_rows',(SELECT count(*) FROM child_gaps WHERE (p_mode='gaps' AND complete AND gap<>0) OR (p_mode='missing' AND NOT complete))) ELSE NULL END
 ) INTO result FROM totals t CROSS JOIN quality q;
 IF p_child_id IS NULL AND (coalesce((result#>>'{quality,occupancy_class_month_mismatches}')::int,0)>0 OR coalesce((result#>>'{quality,empty_scope_months}')::int,0)>0) THEN
   result:=jsonb_set(result,'{totals,expected}','null'::jsonb,true);
   result:=jsonb_set(result,'{quality,scope_expected_complete}','false'::jsonb,true);
 ELSE
   result:=jsonb_set(result,'{quality,scope_expected_complete}',to_jsonb((result#>>'{totals,expected}') IS NOT NULL),true);
 END IF;
 result:=jsonb_set(result,'{quality,scope_gap_complete}',to_jsonb((result#>>'{quality,scope_expected_complete}')::boolean AND coalesce((result#>>'{totals,incomplete_children}')::int,0)=0 AND coalesce((result#>>'{totals,unlinked_government_receipts}')::int,0)=0),true);
 RETURN CASE WHEN p_mode='summary' THEN result-'detail'-'pagination' ELSE result END;
END $function$
;