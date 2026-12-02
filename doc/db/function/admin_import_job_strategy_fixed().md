```sql
CREATE OR REPLACE FUNCTION admin.import_job_strategy_fixed()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
    IF NEW.strategy IS DISTINCT FROM OLD.strategy AND OLD.state <> 'waiting_for_upload' THEN
        RAISE EXCEPTION 'Job % has its file: which units it may touch can no longer change (it was %).', OLD.slug, OLD.strategy
            USING ERRCODE = 'check_violation',
                  HINT = 'Clone the job''s settings, choose again, and upload the file to the clone.';
    END IF;
    RETURN NEW;
END;
$function$
```
