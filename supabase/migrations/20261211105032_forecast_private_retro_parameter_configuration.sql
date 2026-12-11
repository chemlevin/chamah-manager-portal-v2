-- Public schema-only replay variant. Exact executed migration and private data remain in the protected Production migration history. Do not reapply to Production.
CREATE TABLE IF NOT EXISTS private.financial_forecast_retro_parameters (
 school_year_start date PRIMARY KEY,
 amount_per_child_month numeric NOT NULL CHECK(amount_per_child_month>=0),
 source_reference text NOT NULL
);
ALTER TABLE private.financial_forecast_retro_parameters ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.financial_forecast_retro_parameters FROM PUBLIC,anon,authenticated,service_role;
-- Private production seed omitted from public source; restore through authorized private data process.

CREATE OR REPLACE FUNCTION private.portal_expanded_staffing_retro_info_v1(p_start date,p_as_of date,p_unit uuid)
RETURNS jsonb LANGUAGE sql STABLE SET search_path TO 'pg_catalog','public','private','pg_temp' AS $f$
WITH cfg AS (SELECT amount_per_child_month amount FROM private.financial_forecast_retro_parameters WHERE school_year_start=p_start),
counts AS (
 SELECT x.reporting_month,count(DISTINCT x.child_id) child_count
 FROM private.portal_tuition_child_month_v1(p_start,p_as_of) x JOIN public.daycares d USING(daycare_id)
 WHERE d.daycare_code IN ('DC-ASHKELON','DC-MAHANE','DC-MERKAZI','DC-NEOT','DC-SNIF')
 AND x.classroom_id IS NOT NULL AND NOT ('MISSING_OR_AMBIGUOUS_MONTHLY_PLACEMENT'=ANY(x.issues))
 AND (p_unit IS NULL OR private.portal_reporting_unit_v1(d.allocation_unit_id,x.reporting_month)=private.portal_reporting_unit_v1(p_unit,p_as_of))
 GROUP BY 1
)
SELECT jsonb_build_object('label','רטרו תקינה מורחבת','status',CASE WHEN (SELECT amount FROM cfg) IS NULL THEN 'INFORMATION_ONLY_ASSUMPTION_NOT_CONFIGURED' ELSE 'INFORMATION_ONLY_UNCONFIRMED_ESTIMATE' END,'audience','DIRECTOR_INTERNAL_ONLY','assumed_amount_per_child_month',(SELECT amount FROM cfg),'recognized_amount',0,'estimated_amount',coalesce(sum(child_count),0)*(SELECT amount FROM cfg),'affects_calculations',false,'excluded_daycare','DC-GANON','basis','DIRECTOR_PRIVATE_ASSUMPTION; KNOWN_UNAMBIGUOUS_CHILD_MONTH_PLACEMENTS; NOT_CONFIRMED_ENTITLEMENT; NO_FUTURE_MONTHS','months',coalesce(jsonb_agg(jsonb_build_object('month',reporting_month,'children',child_count,'estimated_amount',child_count*(SELECT amount FROM cfg)) ORDER BY reporting_month),'[]'::jsonb)) FROM counts;
$f$;
REVOKE ALL ON FUNCTION private.portal_expanded_staffing_retro_info_v1(date,date,uuid) FROM PUBLIC,anon,authenticated,service_role;
-- Private production data-specific verification omitted from public source; restore through authorized private data process.

