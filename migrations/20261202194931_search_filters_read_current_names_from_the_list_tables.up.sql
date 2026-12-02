-- me90tg: a name is defined in its list table and every screen reads it from there. The search filters read
-- public.<list>_used; it was a table holding a copy of each used row's name and code, refreshed only when the
-- worker re-derived after statistical units changed, so a renamed or disabled row showed its old name. Now
-- <list>_used_row holds which rows units use (the worker's part), and <list>_used is a view that joins those
-- ids to the list table, so names, codes and enabled are read at query time. The used-row tables hold tens to
-- thousands of ids; joining them to the list by primary key keeps the filter query as cheap as reading the
-- copy did, with no trigger on six list tables to keep a copy in step.
BEGIN;

-- data_source
ALTER TABLE public.data_source_used RENAME TO data_source_used_row;
ALTER TABLE public.data_source_used_row DROP COLUMN code;
ALTER TABLE public.data_source_used_row DROP COLUMN name;
DELETE FROM public.data_source_used_row WHERE id IS NULL;
ALTER TABLE public.data_source_used_row ALTER COLUMN id SET NOT NULL;
ALTER TABLE public.data_source_used_row ADD CONSTRAINT data_source_used_row_pkey PRIMARY KEY (id);
COMMENT ON TABLE public.data_source_used_row IS 'The data_source rows statistical units use (with their ancestors where the list is a tree), as of the worker''s last derive (data_source_used_derive from data_source_used_def). Names and codes live in public.data_source; public.data_source_used reads them from there.';

CREATE VIEW public.data_source_used WITH (security_invoker = on) AS
 SELECT s.id, s.code, s.name
   FROM public.data_source AS s JOIN public.data_source_used_row AS u ON u.id = s.id
  WHERE s.enabled
  ORDER BY s.code;
COMMENT ON VIEW public.data_source_used IS 'The data_source rows units use, with their current names and codes from public.data_source: what the search filter lists. Which rows are used is public.data_source_used_row.';
GRANT SELECT ON public.data_source_used TO authenticated, regular_user, admin_user;

CREATE OR REPLACE FUNCTION public.data_source_used_derive()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    RAISE DEBUG 'Running data_source_used_derive()';
    MERGE INTO public.data_source_used_row AS target
    USING (SELECT DISTINCT id FROM public.data_source_used_def) AS source
    ON target.id = source.id
    WHEN NOT MATCHED BY TARGET THEN INSERT (id) VALUES (source.id)
    WHEN NOT MATCHED BY SOURCE THEN DELETE;
END;
$function$;

-- legal_form
ALTER TABLE public.legal_form_used RENAME TO legal_form_used_row;
ALTER TABLE public.legal_form_used_row DROP COLUMN code;
ALTER TABLE public.legal_form_used_row DROP COLUMN name;
DELETE FROM public.legal_form_used_row WHERE id IS NULL;
ALTER TABLE public.legal_form_used_row ALTER COLUMN id SET NOT NULL;
ALTER TABLE public.legal_form_used_row ADD CONSTRAINT legal_form_used_row_pkey PRIMARY KEY (id);
COMMENT ON TABLE public.legal_form_used_row IS 'The legal_form rows statistical units use (with their ancestors where the list is a tree), as of the worker''s last derive (legal_form_used_derive from legal_form_used_def). Names and codes live in public.legal_form; public.legal_form_used reads them from there.';

CREATE VIEW public.legal_form_used WITH (security_invoker = on) AS
 SELECT lf.id, lf.code, lf.name
   FROM public.legal_form AS lf JOIN public.legal_form_used_row AS u ON u.id = lf.id
  WHERE lf.enabled
  ORDER BY lf.id;
COMMENT ON VIEW public.legal_form_used IS 'The legal_form rows units use, with their current names and codes from public.legal_form: what the search filter lists. Which rows are used is public.legal_form_used_row.';
GRANT SELECT ON public.legal_form_used TO authenticated, regular_user, admin_user;

CREATE OR REPLACE FUNCTION public.legal_form_used_derive()
 RETURNS void
 LANGUAGE plpgsql
AS $function$
BEGIN
    RAISE DEBUG 'Running legal_form_used_derive()';
    MERGE INTO public.legal_form_used_row AS target
    USING (SELECT DISTINCT id FROM public.legal_form_used_def) AS source
    ON target.id = source.id
    WHEN NOT MATCHED BY TARGET THEN INSERT (id) VALUES (source.id)
    WHEN NOT MATCHED BY SOURCE THEN DELETE;
END;
$function$;

-- country
ALTER TABLE public.country_used RENAME TO country_used_row;
ALTER TABLE public.country_used_row DROP COLUMN iso_2;
ALTER TABLE public.country_used_row DROP COLUMN name;
DELETE FROM public.country_used_row WHERE id IS NULL;
ALTER TABLE public.country_used_row ALTER COLUMN id SET NOT NULL;
ALTER TABLE public.country_used_row ADD CONSTRAINT country_used_row_pkey PRIMARY KEY (id);
COMMENT ON TABLE public.country_used_row IS 'The country rows statistical units use (with their ancestors where the list is a tree), as of the worker''s last derive (country_used_derive from country_used_def). Names and codes live in public.country; public.country_used reads them from there.';

CREATE VIEW public.country_used WITH (security_invoker = on) AS
 SELECT c.id, c.iso_2, c.name
   FROM public.country AS c JOIN public.country_used_row AS u ON u.id = c.id
  WHERE c.enabled
  ORDER BY c.id;
COMMENT ON VIEW public.country_used IS 'The country rows units use, with their current names and codes from public.country: what the search filter lists. Which rows are used is public.country_used_row.';
GRANT SELECT ON public.country_used TO authenticated, regular_user, admin_user;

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
$function$;

-- sector
ALTER TABLE public.sector_used RENAME TO sector_used_row;
ALTER TABLE public.sector_used_row DROP COLUMN path;
ALTER TABLE public.sector_used_row DROP COLUMN label;
ALTER TABLE public.sector_used_row DROP COLUMN code;
ALTER TABLE public.sector_used_row DROP COLUMN name;
DELETE FROM public.sector_used_row WHERE id IS NULL;
ALTER TABLE public.sector_used_row ALTER COLUMN id SET NOT NULL;
ALTER TABLE public.sector_used_row ADD CONSTRAINT sector_used_row_pkey PRIMARY KEY (id);
COMMENT ON TABLE public.sector_used_row IS 'The sector rows statistical units use (with their ancestors where the list is a tree), as of the worker''s last derive (sector_used_derive from sector_used_def). Names and codes live in public.sector; public.sector_used reads them from there.';

CREATE VIEW public.sector_used WITH (security_invoker = on) AS
 SELECT s.id, s.path, s.label, s.code, s.name
   FROM public.sector AS s JOIN public.sector_used_row AS u ON u.id = s.id
  WHERE s.enabled
  ORDER BY s.path;
COMMENT ON VIEW public.sector_used IS 'The sector rows units use, with their current names and codes from public.sector: what the search filter lists. Which rows are used is public.sector_used_row.';
GRANT SELECT ON public.sector_used TO authenticated, regular_user, admin_user;

CREATE OR REPLACE FUNCTION public.sector_used_derive()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    RAISE DEBUG 'Running sector_used_derive()';
    MERGE INTO public.sector_used_row AS target
    USING (SELECT DISTINCT id FROM public.sector_used_def) AS source
    ON target.id = source.id
    WHEN NOT MATCHED BY TARGET THEN INSERT (id) VALUES (source.id)
    WHEN NOT MATCHED BY SOURCE THEN DELETE;
END;
$function$;

-- region
ALTER TABLE public.region_used RENAME TO region_used_row;
ALTER TABLE public.region_used_row DROP COLUMN path;
ALTER TABLE public.region_used_row DROP COLUMN level;
ALTER TABLE public.region_used_row DROP COLUMN label;
ALTER TABLE public.region_used_row DROP COLUMN code;
ALTER TABLE public.region_used_row DROP COLUMN name;
DELETE FROM public.region_used_row WHERE id IS NULL;
ALTER TABLE public.region_used_row ALTER COLUMN id SET NOT NULL;
ALTER TABLE public.region_used_row ADD CONSTRAINT region_used_row_pkey PRIMARY KEY (id);
COMMENT ON TABLE public.region_used_row IS 'The region rows statistical units use (with their ancestors where the list is a tree), as of the worker''s last derive (region_used_derive from region_used_def). Names and codes live in public.region; public.region_used reads them from there.';

CREATE VIEW public.region_used WITH (security_invoker = on) AS
 SELECT r.id, r.path, r.level, r.label, r.code, r.name
   FROM public.region AS r JOIN public.region_used_row AS u ON u.id = r.id
  ORDER BY nlevel(r.path), r.path;
COMMENT ON VIEW public.region_used IS 'The region rows units use, with their current names and codes from public.region: what the search filter lists. Which rows are used is public.region_used_row.';
GRANT SELECT ON public.region_used TO authenticated, regular_user, admin_user;

CREATE OR REPLACE FUNCTION public.region_used_derive()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    RAISE DEBUG 'Running region_used_derive()';
    MERGE INTO public.region_used_row AS target
    USING (SELECT DISTINCT id FROM public.region_used_def) AS source
    ON target.id = source.id
    WHEN NOT MATCHED BY TARGET THEN INSERT (id) VALUES (source.id)
    WHEN NOT MATCHED BY SOURCE THEN DELETE;
END;
$function$;

-- activity_category
ALTER TABLE public.activity_category_used RENAME TO activity_category_used_row;
ALTER TABLE public.activity_category_used_row DROP COLUMN standard_code;
ALTER TABLE public.activity_category_used_row DROP COLUMN path;
ALTER TABLE public.activity_category_used_row DROP COLUMN parent_path;
ALTER TABLE public.activity_category_used_row DROP COLUMN code;
ALTER TABLE public.activity_category_used_row DROP COLUMN label;
ALTER TABLE public.activity_category_used_row DROP COLUMN name;
ALTER TABLE public.activity_category_used_row DROP COLUMN description;
DELETE FROM public.activity_category_used_row WHERE id IS NULL;
ALTER TABLE public.activity_category_used_row ALTER COLUMN id SET NOT NULL;
ALTER TABLE public.activity_category_used_row ADD CONSTRAINT activity_category_used_row_pkey PRIMARY KEY (id);
COMMENT ON TABLE public.activity_category_used_row IS 'The activity_category rows statistical units use (with their ancestors where the list is a tree), as of the worker''s last derive (activity_category_used_derive from activity_category_used_def). Names and codes live in public.activity_category; public.activity_category_used reads them from there.';

CREATE VIEW public.activity_category_used WITH (security_invoker = on) AS
 SELECT acs.code AS standard_code, ac.id, ac.path, acp.path AS parent_path, ac.code, ac.label, ac.name, ac.description
   FROM public.activity_category AS ac
     JOIN public.activity_category_used_row AS u ON u.id = ac.id
     JOIN public.activity_category_standard AS acs ON ac.standard_id = acs.id
     LEFT JOIN public.activity_category AS acp ON ac.parent_id = acp.id
  WHERE acs.id = (SELECT settings.activity_category_standard_id FROM public.settings) AND ac.enabled
  ORDER BY ac.path;
COMMENT ON VIEW public.activity_category_used IS 'The activity_category rows units use, with their current names and codes from public.activity_category: what the search filter lists. Which rows are used is public.activity_category_used_row.';
GRANT SELECT ON public.activity_category_used TO authenticated, regular_user, admin_user;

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
$function$;

CREATE OR REPLACE FUNCTION worker.log_region_change()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_est_ids int4multirange;
    v_lu_ids int4multirange;
    v_valid_ranges datemultirange;
    v_source TEXT;
BEGIN
    -- Build source query based on operation. An UPDATE reaches the units only through a region
    -- whose path changed: units carry the region's path and code (code is generated from path),
    -- not its name or centre. region_used reads the current name from public.region.
    CASE TG_OP
        WHEN 'INSERT' THEN v_source := 'SELECT * FROM new_rows';
        WHEN 'DELETE' THEN v_source := 'SELECT * FROM old_rows';
        WHEN 'UPDATE' THEN
            v_source := 'SELECT o.* FROM old_rows AS o JOIN new_rows AS n ON n.id = o.id'
                     || ' WHERE n.path OPERATOR(public.<>) o.path';
        ELSE RAISE EXCEPTION 'log_region_change: unsupported operation %', TG_OP;
    END CASE;

    -- Find affected units by joining region → location
    EXECUTE format(
        $SQL$
        SELECT
            COALESCE(range_agg(int4range(l.establishment_id, l.establishment_id, '[]')) FILTER (WHERE l.establishment_id IS NOT NULL), '{}'::int4multirange),
            COALESCE(range_agg(int4range(l.legal_unit_id, l.legal_unit_id, '[]')) FILTER (WHERE l.legal_unit_id IS NOT NULL), '{}'::int4multirange),
            COALESCE(range_agg(l.valid_range) FILTER (WHERE l.valid_range IS NOT NULL), '{}'::datemultirange)
        FROM (%s) AS affected_regions
        JOIN public.location AS l ON l.region_id = affected_regions.id
        $SQL$,
        v_source
    ) INTO v_est_ids, v_lu_ids, v_valid_ranges;

    IF v_est_ids != '{}'::int4multirange
       OR v_lu_ids != '{}'::int4multirange THEN
        INSERT INTO worker.base_change_log (establishment_ids, legal_unit_ids, enterprise_ids, power_group_ids, valid_ranges)
        VALUES (v_est_ids, v_lu_ids, '{}'::int4multirange, '{}'::int4multirange, v_valid_ranges);

        PERFORM worker.publish_base_change_wakeup();
    END IF;

    RETURN NULL;
END;
$function$;

END;
