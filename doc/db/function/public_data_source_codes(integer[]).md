```sql
CREATE OR REPLACE FUNCTION public.data_source_codes(data_source_ids integer[])
 RETURNS text[]
 LANGUAGE sql
 STABLE
AS $function$
    SELECT array_agg(ds.code::text ORDER BY ds.code)
    FROM public.data_source AS ds
    WHERE ds.id = ANY (data_source_codes.data_source_ids)
$function$
```
