```sql
CREATE OR REPLACE FUNCTION public.unit_value_data_source_ids(legal_unit_id integer, establishment_id integer, valid_from date, valid_until date)
 RETURNS integer[]
 LANGUAGE sql
 STABLE
AS $function$
    SELECT array_agg(DISTINCT v.data_source_id ORDER BY v.data_source_id)
    FROM (
        SELECT lu.data_source_id FROM public.legal_unit AS lu
         WHERE lu.id = unit_value_data_source_ids.legal_unit_id
           AND public.from_until_overlaps(unit_value_data_source_ids.valid_from, unit_value_data_source_ids.valid_until, lu.valid_from, lu.valid_until)
        UNION ALL
        SELECT es.data_source_id FROM public.establishment AS es
         WHERE es.id = unit_value_data_source_ids.establishment_id
           AND public.from_until_overlaps(unit_value_data_source_ids.valid_from, unit_value_data_source_ids.valid_until, es.valid_from, es.valid_until)
        UNION ALL
        SELECT a.data_source_id FROM public.activity AS a
         WHERE (a.legal_unit_id = unit_value_data_source_ids.legal_unit_id OR a.establishment_id = unit_value_data_source_ids.establishment_id)
           AND a.type IN ('primary', 'secondary')
           AND public.from_until_overlaps(unit_value_data_source_ids.valid_from, unit_value_data_source_ids.valid_until, a.valid_from, a.valid_until)
        UNION ALL
        SELECT l.data_source_id FROM public.location AS l
         WHERE (l.legal_unit_id = unit_value_data_source_ids.legal_unit_id OR l.establishment_id = unit_value_data_source_ids.establishment_id)
           AND public.from_until_overlaps(unit_value_data_source_ids.valid_from, unit_value_data_source_ids.valid_until, l.valid_from, l.valid_until)
        UNION ALL
        SELECT c.data_source_id FROM public.contact AS c
         WHERE (c.legal_unit_id = unit_value_data_source_ids.legal_unit_id OR c.establishment_id = unit_value_data_source_ids.establishment_id)
           AND public.from_until_overlaps(unit_value_data_source_ids.valid_from, unit_value_data_source_ids.valid_until, c.valid_from, c.valid_until)
    ) AS v
    WHERE v.data_source_id IS NOT NULL
$function$
```
