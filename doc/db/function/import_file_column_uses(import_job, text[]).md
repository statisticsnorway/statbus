```sql
CREATE OR REPLACE FUNCTION import.file_column_uses(job import_job, column_names text[])
 RETURNS TABLE(ordinal integer, column_name text, use import_job_column_use, data_column text, reason text)
 LANGUAGE sql
 STABLE
AS $function$
    WITH file AS (
        SELECT row_number() OVER (ORDER BY f.ordinality)::integer AS ordinal, trim(f.name) AS column_name
          FROM unnest(file_column_uses.column_names) WITH ORDINALITY AS f(name, ordinality)
         WHERE trim(f.name) <> ''
    ), source AS (
        SELECT sc->>'column_name' AS column_name, (sc->>'id')::integer AS id
          FROM jsonb_array_elements(COALESCE(job.definition_snapshot->'import_source_column_list', '[]'::jsonb)) AS sc
    ), mapping AS (
        SELECT (item.mapping->>'source_column_id')::integer AS source_column_id,
               item.target_data_column->>'column_name' AS data_column,
               (item.target_data_column->>'step_id')::integer AS step_id
          FROM jsonb_to_recordset(COALESCE(job.definition_snapshot->'import_mapping_list', '[]'::jsonb))
               AS item(mapping jsonb, source_column jsonb, target_data_column jsonb)
         WHERE item.target_data_column->>'purpose' = 'source_input'
    ), job_filled AS (
        -- A data column the job fills itself, from a fixed value or the job's own default.
        SELECT m.data_column, st->>'code' AS step_code
          FROM mapping AS m
          LEFT JOIN jsonb_array_elements(COALESCE(job.definition_snapshot->'import_step_list', '[]'::jsonb)) AS st
                 ON (st->>'id')::integer = m.step_id
         WHERE m.source_column_id IS NULL
    )
    SELECT f.ordinal,
           f.column_name,
           CASE WHEN m.data_column IS NOT NULL THEN 'used'
                WHEN s.id IS NOT NULL THEN 'ignored'
                WHEN jf.data_column IS NOT NULL THEN 'filled_by_job'
                ELSE 'unknown'
           END::public.import_job_column_use,
           m.data_column,
           CASE WHEN m.data_column IS NOT NULL OR s.id IS NOT NULL THEN NULL
                -- A data column is named <column>_raw after the file column that fills it.
                WHEN jf.data_column IS NOT NULL THEN
                    -- The frame as the job froze it (definition_snapshot->'time_frame'); an older job's
                    -- snapshot holds the relative_period shape, named by name_when_input.
                    CASE WHEN jf.step_code = 'valid_time' AND job.time_frame_ident IS NOT NULL
                             THEN format('The job takes its dates from its time frame %s, %s to %s',
                                         COALESCE(job.definition_snapshot->'time_frame'->>'name',
                                                  job.definition_snapshot->'time_frame'->>'name_when_input',
                                                  job.time_frame_ident),
                                         COALESCE(job.default_valid_from::text, job.definition_snapshot->'time_frame'->>'valid_from'),
                                         COALESCE(job.default_valid_to::text, job.definition_snapshot->'time_frame'->>'valid_to'))
                         WHEN jf.step_code = 'valid_time' AND job.default_valid_from IS NOT NULL
                             THEN format('The job gives its dates itself, %s to %s', job.default_valid_from, job.default_valid_to)
                         WHEN jf.step_code = 'valid_time'
                             THEN 'The job gives its dates itself'
                         ELSE 'The job gives this value itself'
                    END
                WHEN EXISTS (SELECT 1 FROM public.stat_definition AS sd WHERE sd.code = f.column_name AND NOT sd.enabled)
                    THEN format('Statistical variable %s is disabled', f.column_name)
                ELSE (
                    -- An identifier column is <code> or <prefix>_<code>, e.g. tax_ident and
                    -- legal_unit_tax_ident for the type tax_ident.
                    SELECT format('Identifier type %s is disabled', eit.code)
                      FROM public.external_ident_type AS eit
                     WHERE NOT eit.enabled AND f.column_name ~ ('(^|_)' || eit.code || '$')
                     ORDER BY length(eit.code) DESC
                     LIMIT 1)
           END
      FROM file AS f
      LEFT JOIN source AS s ON s.column_name = f.column_name
      LEFT JOIN mapping AS m ON m.source_column_id = s.id
      LEFT JOIN job_filled AS jf ON s.id IS NULL AND jf.data_column = f.column_name || '_raw'
     ORDER BY f.ordinal;
$function$
```
