```sql
CREATE OR REPLACE FUNCTION public.value_error(external_ident external_ident)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
    SELECT public.external_ident_value_error(t, external_ident.ident)
      FROM public.external_ident_type AS t
     WHERE t.id = external_ident.type_id
$function$
```
