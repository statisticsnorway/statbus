```sql
CREATE OR REPLACE FUNCTION admin.import_job_deleted_release_queued()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
    IF OLD.state = 'waiting_for_review' THEN
        PERFORM admin.import_job_release_queued(OLD.id);
    END IF;
    RETURN NULL;
END;
$function$
```
