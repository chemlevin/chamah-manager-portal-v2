CREATE OR REPLACE FUNCTION private.portal_tuition_child_month_v1(p_from_month date, p_to_month date)
 RETURNS TABLE(child_id uuid, reporting_month date, daycare_id uuid, classroom_id uuid, age_group_code text, age_basis text, tariff numeric, tariff_rule integer, tariff_version integer, parent_installments integer, parent_due numeric, parent_matched numeric, parent_refunds numeric, tamat numeric, welfare numeric, known_net numeric, expected_gap numeric, parent_due_verified boolean, complete boolean, issues text[], source_daycare_mismatch boolean, source_refs jsonb)
 LANGUAGE sql
 STABLE
 SET search_path TO 'pg_catalog', 'public', 'private', 'pg_temp'
AS $function$
WITH placement AS MATERIALIZED (
 SELECT subject_id child_id,reporting_month mo,count(*) n,
 CASE WHEN count(distinct daycare_id)=1 THEN min(daycare_id::text)::uuid END daycare_id,
 CASE WHEN count(distinct classroom_id)=1 THEN min(classroom_id::text)::uuid END classroom_id,
 CASE WHEN count(distinct nullif(business_context->>'age_group',''))=1 THEN min(nullif(business_context->>'age_group','')) END age_override,
 jsonb_agg(relationship_fact_id ORDER BY relationship_fact_id) refs
 FROM public.operational_period_relationship_facts WHERE relationship_type='CHILD_ENROLLMENT' AND relationship_status='COMMITTED' AND reporting_month BETWEEN p_from_month AND p_to_month GROUP BY 1,2
), charges AS MATERIALIZED (
 SELECT child_id,billing_month mo,sum(amount_charged) due,sum(amount_matched) matched,
 count(*) n,CASE WHEN count(distinct daycare_id)=1 THEN min(daycare_id::text)::uuid END daycare_id,
 bool_and(source_system='clicktack_collection_details' AND CASE WHEN source_payload->>'charged' ~ '^-?[0-9]+([.][0-9]+)?$' THEN (source_payload->>'charged')::numeric=amount_charged ELSE false END AND CASE WHEN source_payload->>'matched' ~ '^-?[0-9]+([.][0-9]+)?$' THEN (source_payload->>'matched')::numeric=amount_matched ELSE false END) verified,
 jsonb_agg(child_charge_component_id ORDER BY child_charge_component_id) refs
 FROM public.child_charge_components WHERE component_type='TUITION' AND billing_month BETWEEN p_from_month AND p_to_month GROUP BY 1,2
), govt AS MATERIALIZED (
 SELECT child_id,funding_month mo,coalesce(sum(amount) FILTER(WHERE lower(source_system) IN('tama_government_funding','tamat_reports')),0) tamat,
 coalesce(sum(amount) FILTER(WHERE lower(source_system)='welfare_reports'),0) welfare,
 CASE WHEN count(distinct daycare_id)=1 THEN min(daycare_id::text)::uuid END daycare_id,
 count(*) FILTER(WHERE lower(coalesce(source_system,'')) NOT IN('tama_government_funding','tamat_reports','welfare_reports')) unsupported,
 jsonb_agg(government_funding_record_id ORDER BY government_funding_record_id) refs
 FROM public.government_funding_records WHERE financial_posting_status='POSTED' AND child_id IS NOT NULL AND funding_month BETWEEN p_from_month AND p_to_month GROUP BY 1,2
), coverage AS MATERIALIZED (
 SELECT funding_month mo,bool_or(lower(source_system) IN('tama_government_funding','tamat_reports')) tamat_present,bool_or(lower(source_system)='welfare_reports') welfare_present
 FROM public.government_funding_records WHERE financial_posting_status='POSTED' AND funding_month BETWEEN p_from_month AND p_to_month GROUP BY 1
), adj AS MATERIALIZED (
 SELECT child_id,posting_month mo,coalesce(sum(abs(amount)) FILTER(WHERE adjustment_type='REFUND' AND source_payload->>'tuition_only'='true' AND source_payload->>'already_in_matched'='false' AND amount<0),0) refunds,
 count(*) FILTER(WHERE (adjustment_type='REFUND' AND (source_payload->>'tuition_only'='false' OR (source_payload->>'tuition_only'='true' AND (source_payload->>'already_in_matched'='true' OR (source_payload->>'already_in_matched'='false' AND amount<0))))) IS DISTINCT FROM true) ambiguous,
 CASE WHEN count(distinct daycare_id)=1 THEN min(daycare_id::text)::uuid END daycare_id,
 jsonb_agg(child_financial_adjustment_id ORDER BY child_financial_adjustment_id) refs
 FROM public.child_financial_adjustments WHERE posting_month BETWEEN p_from_month AND p_to_month GROUP BY 1,2
), keys AS (
 SELECT child_id,mo FROM placement UNION SELECT child_id,mo FROM charges UNION SELECT child_id,mo FROM govt UNION SELECT child_id,mo FROM adj
), base AS (
 SELECT k.*,p.classroom_id,p.n placement_n,coalesce(p.daycare_id,c.daycare_id,g.daycare_id,a.daycare_id) daycare_id,
 p.age_override,ch.source_payload->>'age_group_source' contract_age,ch.age_group_id canonical_age_id,ch.source_system child_source_system,ch.source_version child_source_version,cl.is_mixed,
 c.due,c.matched,c.verified,c.n charge_n,coalesce(g.tamat,0) tamat,coalesce(g.welfare,0) welfare,coalesce(g.unsupported,0) unsupported,
 coalesce(a.refunds,0) refunds,coalesce(a.ambiguous,0) ambiguous,
 coalesce(v.tamat_present,false) tamat_present,coalesce(v.welfare_present,false) welfare_present,
 (p.daycare_id IS NOT NULL AND ((c.daycare_id IS NOT NULL AND c.daycare_id<>p.daycare_id) OR (g.daycare_id IS NOT NULL AND g.daycare_id<>p.daycare_id) OR (a.daycare_id IS NOT NULL AND a.daycare_id<>p.daycare_id))) source_mismatch,
 jsonb_build_object('placement_ids',coalesce(p.refs,'[]'),'charge_ids',coalesce(c.refs,'[]'),'government_receipt_ids',coalesce(g.refs,'[]'),'adjustment_ids',coalesce(a.refs,'[]')) refs
 FROM keys k JOIN public.children ch USING(child_id) LEFT JOIN placement p USING(child_id,mo) LEFT JOIN charges c USING(child_id,mo) LEFT JOIN govt g USING(child_id,mo) LEFT JOIN adj a USING(child_id,mo) LEFT JOIN public.classrooms cl ON cl.classroom_id=p.classroom_id LEFT JOIN coverage v ON v.mo=k.mo
), age_res AS (
 SELECT b.*,CASE
 WHEN b.age_override IN('INFANT','TODDLER','GRADUATE') THEN b.age_override
 WHEN ac.n=1 THEN ac.code
 WHEN b.is_mixed AND ev.same_school_year AND ca.age_group_code IS NOT NULL THEN ca.age_group_code
 WHEN b.is_mixed AND ev.same_school_year AND b.child_source_system='clicktack_contracts' THEN CASE b.contract_age WHEN 'תינוק' THEN 'INFANT' WHEN 'תינוקות' THEN 'INFANT' WHEN 'פעוט' THEN 'TODDLER' WHEN 'פעוטות' THEN 'TODDLER' WHEN 'בוגר' THEN 'GRADUATE' WHEN 'בוגרים' THEN 'GRADUATE' END END age_code,
 CASE WHEN b.age_override IN('INFANT','TODDLER','GRADUATE') THEN 'VERIFIED_MONTHLY_OVERRIDE' WHEN ac.n=1 THEN 'SINGLE_AGE_CLASSROOM' WHEN b.is_mixed AND ev.same_school_year AND ca.age_group_code IS NOT NULL THEN 'CANONICAL_CHILD_AGE_WITH_SCHOOL_YEAR_EVIDENCE' WHEN b.is_mixed AND ev.same_school_year AND b.child_source_system='clicktack_contracts' AND b.contract_age IN('תינוק','תינוקות','פעוט','פעוטות','בוגר','בוגרים') THEN 'SOURCE_CONTRACT_AGE' ELSE 'MISSING' END age_basis,
 d.daycare_code,s.tuition_payment_count installments,s.tuition_standard_type,s.tuition_calculation_mode,m.school_year_sequence
 FROM base b LEFT JOIN public.daycares d USING(daycare_id) LEFT JOIN public.school_year_months m ON m.start_date=b.mo
 LEFT JOIN public.daycare_school_years s ON s.school_year_id=m.school_year_id AND s.daycare_id=b.daycare_id AND s.is_operating AND s.lifecycle_status='ACTIVE'
 LEFT JOIN public.age_groups ca ON ca.age_group_id=b.canonical_age_id
 LEFT JOIN LATERAL(SELECT EXISTS(SELECT 1 FROM public.school_year_months sy WHERE sy.school_year_id=m.school_year_id AND CASE WHEN b.child_source_version ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' THEN b.child_source_version::date BETWEEN sy.start_date AND sy.end_date ELSE false END) same_school_year) ev ON true
 LEFT JOIN LATERAL(SELECT count(distinct ag.age_group_id) n,min(ag.age_group_code::text) code FROM public.classroom_age_groups cg JOIN public.age_groups ag USING(age_group_id) WHERE cg.classroom_id=b.classroom_id AND cg.effective_from<=b.mo+interval '1 month'-interval '1 day' AND coalesce(cg.effective_to,'infinity'::date)>=b.mo)ac ON true
), tariff_res AS (
 SELECT ar.*,r.rule_number,r.version,(r.definition->>'amount')::numeric tariff_amt
 FROM age_res ar LEFT JOIN LATERAL (
 SELECT r.rule_number,r.version,r.definition FROM public.calculation_rules r
 WHERE r.rule_number=CASE WHEN ar.placement_n<>1 OR ar.classroom_id IS NULL THEN NULL WHEN ar.daycare_code='DC-GANON' THEN 56 WHEN ar.tuition_calculation_mode='STANDARD' AND ar.tuition_standard_type='EXTENDED' THEN CASE ar.age_code WHEN 'INFANT' THEN 53 WHEN 'TODDLER' THEN 54 WHEN 'GRADUATE' THEN 55 END WHEN ar.tuition_calculation_mode='STANDARD' AND ar.tuition_standard_type='BASIC' THEN CASE ar.age_code WHEN 'INFANT' THEN 57 WHEN 'TODDLER' THEN 58 WHEN 'GRADUATE' THEN 59 END END
 AND ar.mo BETWEEN r.effective_from AND coalesce(r.effective_to,'infinity'::date) AND r.lifecycle_status IN('APPROVED','ACTIVE','REPLACED') AND r.implementation_status='IMPLEMENTED'
 ORDER BY r.effective_from DESC,r.version DESC LIMIT 1)r ON true
), scored AS (
 SELECT t.*,coalesce(t.matched,0)-t.refunds+t.tamat+t.welfare net,
 array_remove(ARRAY[
 CASE WHEN t.placement_n IS DISTINCT FROM 1 OR t.classroom_id IS NULL THEN 'MISSING_OR_AMBIGUOUS_MONTHLY_PLACEMENT' END,
 CASE WHEN t.age_code IS NULL THEN 'MISSING_AGE_GROUP' END,
 CASE WHEN t.tariff_amt IS NULL THEN 'MISSING_TARIFF' END,
 CASE WHEN t.charge_n IS NULL THEN 'MISSING_PARENT_TUITION_CHARGE' WHEN t.verified IS DISTINCT FROM true THEN 'UNVERIFIED_PARENT_SOURCE' END,
 CASE WHEN NOT t.tamat_present THEN 'TAMAT_MONTH_COVERAGE_MISSING' END,
 CASE WHEN NOT t.welfare_present THEN 'WELFARE_MONTH_COVERAGE_MISSING' END,
 CASE WHEN t.ambiguous>0 THEN 'UNRESOLVED_ADJUSTMENT_CLASSIFICATION' END,
 CASE WHEN t.unsupported>0 THEN 'UNCLASSIFIED_GOVERNMENT_SOURCE' END
 ]::text[],NULL) issue_list
 FROM tariff_res t
)
SELECT s.child_id,s.mo,s.daycare_id,s.classroom_id,s.age_code,s.age_basis,s.tariff_amt,s.rule_number,s.version,s.installments::int,
 CASE WHEN s.verified THEN s.due END,coalesce(s.matched,0),s.refunds,s.tamat,s.welfare,s.net,
 CASE WHEN cardinality(s.issue_list)=0 THEN s.tariff_amt-s.net END,coalesce(s.verified,false),cardinality(s.issue_list)=0,s.issue_list,s.source_mismatch,s.refs
FROM scored s;
$function$
;