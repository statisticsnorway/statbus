```sql
CREATE OR REPLACE FUNCTION public.stat_data_source_ids(legal_unit_ids integer[], establishment_ids integer[], valid_from date, valid_until date)
 RETURNS integer[]
 LANGUAGE sql
 STABLE
AS $function$
    SELECT array_agg(DISTINCT sfu.data_source_id ORDER BY sfu.data_source_id)
    FROM public.stat_for_unit AS sfu
    WHERE (sfu.legal_unit_id = ANY (stat_data_source_ids.legal_unit_ids) OR sfu.establishment_id = ANY (stat_data_source_ids.establishment_ids))
      AND sfu.data_source_id IS NOT NULL
      AND public.from_until_overlaps(stat_data_source_ids.valid_from, stat_data_source_ids.valid_until, sfu.valid_from, sfu.valid_until)
$function$
```
