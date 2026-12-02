```sql
CREATE OR REPLACE FUNCTION public.country_used_derive()
 RETURNS void
 LANGUAGE plpgsql
AS $function$
BEGIN
    RAISE DEBUG 'Running country_used_derive()';
    MERGE INTO public.country_used_row AS target
    USING (SELECT DISTINCT id FROM public.country_used_def) AS source
    ON target.id = source.id
    WHEN NOT MATCHED BY TARGET THEN INSERT (id) VALUES (source.id)
    WHEN NOT MATCHED BY SOURCE THEN DELETE;
END;
$function$
```
