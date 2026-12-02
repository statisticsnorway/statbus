```sql
CREATE OR REPLACE FUNCTION public.data_source_used_derive()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    RAISE DEBUG 'Running data_source_used_derive()';
    MERGE INTO public.data_source_used_row AS target
    USING (SELECT DISTINCT id FROM public.data_source_used_def) AS source
    ON target.id = source.id
    WHEN NOT MATCHED BY TARGET THEN INSERT (id) VALUES (source.id)
    WHEN NOT MATCHED BY SOURCE THEN DELETE;
END;
$function$
```
