#!/bin/bash
# Sourced by the sample loaders. An import job states the columns its file carries before its
# rows arrive (public.import_job.upload_columns); the upload table refuses rows until then.
#
#   state_upload_columns SLUG "col1,col2,..."   the column list a \copy names
#   state_upload_columns_of_table SLUG          the file carries every file column of the upload
#                                               table; prints them as a comma list for the \copy
#
# The upload table's row_id is not a file column: it numbers each line as COPY reads it
# (admin.import_job_generate), so a \copy names the file's columns and leaves row_id to COPY.
#
# Both run the caller's sb_psql when it defines one (it carries the target database), else
# ./sb psql from $WORKSPACE (default the current directory).

upload_columns_psql() {
    if declare -F sb_psql > /dev/null; then sb_psql "$@"; else "${WORKSPACE:-.}/sb" psql -v ON_ERROR_STOP=1 "$@"; fi
}

state_upload_columns() {
    local slug="$1" columns="$2"
    upload_columns_psql -c "UPDATE public.import_job SET upload_columns = string_to_array('${columns}', ',') WHERE slug = '${slug}';" > /dev/null
}

state_upload_columns_of_table() {
    local slug="$1"
    upload_columns_psql -At -c "UPDATE public.import_job AS j
           SET upload_columns = ARRAY(SELECT a.attname::text FROM pg_catalog.pg_attribute AS a
                                       WHERE a.attrelid = format('public.%I', j.upload_table_name)::regclass
                                         AND a.attnum > 0 AND NOT a.attisdropped AND a.attname <> 'row_id'
                                       ORDER BY a.attnum)
         WHERE j.slug = '${slug}'
         RETURNING (SELECT string_agg(quote_ident(c), ',' ORDER BY o) FROM unnest(upload_columns) WITH ORDINALITY AS u(c, o));" | head -1
}
