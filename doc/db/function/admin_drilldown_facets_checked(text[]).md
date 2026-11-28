```sql
CREATE OR REPLACE FUNCTION admin.drilldown_facets_checked(facets text[])
 RETURNS text[]
 LANGUAGE plpgsql
 IMMUTABLE
AS $function$
DECLARE
    v_unknown text[];
BEGIN
    SELECT array_agg(f.name ORDER BY f.ordinality) INTO v_unknown
    FROM unnest(facets) WITH ORDINALITY AS f(name, ordinality)
    WHERE f.name IS NULL OR f.name <> ALL (ARRAY['region', 'activity_category', 'sector', 'status', 'legal_form', 'country']);
    IF v_unknown IS NOT NULL THEN
        RAISE EXCEPTION 'statistical_unit_facet_drilldown: unknown facet %; the facets are region, activity_category, sector, status, legal_form, country', v_unknown
            USING ERRCODE = 'invalid_parameter_value';
    END IF;
    RETURN facets;
END;
$function$
```
