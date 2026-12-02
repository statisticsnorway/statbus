```sql
CREATE OR REPLACE FUNCTION ident_check.mod97_divisible(value text)
 RETURNS ident_check_result
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
AS $function$
    SELECT CASE
        WHEN value !~ '^[0-9]{3,}$' THEN 'must be digits only, at least 3'
        WHEN value::numeric % 97 <> 0 OR right(value, 2) = '00'
            THEN 'the last two digits are not a valid mod 97 key'
    END
$function$
```
