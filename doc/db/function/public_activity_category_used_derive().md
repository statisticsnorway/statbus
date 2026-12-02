```sql
CREATE OR REPLACE FUNCTION public.activity_category_used_derive()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    RAISE DEBUG 'Running activity_category_used_derive()';
    MERGE INTO public.activity_category_used_row AS target
    USING (SELECT DISTINCT id FROM public.activity_category_used_def) AS source
    ON target.id = source.id
    WHEN NOT MATCHED BY TARGET THEN INSERT (id) VALUES (source.id)
    WHEN NOT MATCHED BY SOURCE THEN DELETE;
END;
$function$
```
