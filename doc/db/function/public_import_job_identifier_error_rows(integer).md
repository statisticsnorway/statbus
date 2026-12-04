```sql
CREATE OR REPLACE FUNCTION public.import_job_identifier_error_rows(p_job_id integer)
 RETURNS integer[]
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    v_job public.import_job;
    v_rows integer[];
BEGIN
    SELECT * INTO v_job FROM public.import_job AS j WHERE j.id = p_job_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Import job % not found', p_job_id;
    END IF;
    IF v_job.data_table_name IS NULL OR to_regclass(format('public.%I', v_job.data_table_name)) IS NULL THEN
        RETURN ARRAY[]::integer[];
    END IF;
    EXECUTE format($$SELECT COALESCE(array_agg(dt.row_id ORDER BY dt.row_id), ARRAY[]::integer[])
                       FROM public.%I AS dt
                      WHERE dt.state = 'error' AND dt.errors ?| $1$$, v_job.data_table_name)
       INTO v_rows
      USING (SELECT array_agg(eit.code || '_raw') FROM public.external_ident_type AS eit);
    RETURN v_rows;
END;
$function$
```
