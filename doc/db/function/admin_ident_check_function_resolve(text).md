```sql
CREATE OR REPLACE FUNCTION admin.ident_check_function_resolve(function_name text)
 RETURNS regprocedure
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    v_function regprocedure;
BEGIN
    v_function := to_regprocedure(function_name || '(text)');
    IF v_function IS NULL THEN
        RAISE EXCEPTION 'Check function % does not exist: a check function is (value text) RETURNS public.ident_check_result', function_name
            USING ERRCODE = 'undefined_function';
    END IF;
    IF (SELECT p.prorettype FROM pg_catalog.pg_proc AS p WHERE p.oid = v_function) <> 'public.ident_check_result'::regtype THEN
        RAISE EXCEPTION 'Function % is not a check function: it must return public.ident_check_result', function_name
            USING ERRCODE = 'wrong_object_type';
    END IF;
    RETURN v_function;
END;
$function$
```
