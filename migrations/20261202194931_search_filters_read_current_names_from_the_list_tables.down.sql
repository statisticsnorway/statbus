BEGIN;

-- data_source
DROP VIEW public.data_source_used;
ALTER TABLE public.data_source_used_row DROP CONSTRAINT data_source_used_row_pkey;
ALTER TABLE public.data_source_used_row ALTER COLUMN id DROP NOT NULL;
ALTER TABLE public.data_source_used_row RENAME TO data_source_used;
ALTER TABLE public.data_source_used ADD COLUMN code text;
ALTER TABLE public.data_source_used ADD COLUMN name text;
CREATE UNIQUE INDEX data_source_used_key ON public.data_source_used (code);
COMMENT ON TABLE public.data_source_used IS NULL;
DELETE FROM public.data_source_used WHERE true; -- every row: refilled by the original derive below
CREATE OR REPLACE FUNCTION public.data_source_used_derive()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    RAISE DEBUG 'Running data_source_used_derive()';
    MERGE INTO public.data_source_used AS target
    USING public.data_source_used_def AS source
    ON target.code = source.code
    WHEN MATCHED AND (
        target.id IS DISTINCT FROM source.id
        OR target.name IS DISTINCT FROM source.name
    ) THEN UPDATE SET
        id = source.id,
        name = source.name
    WHEN NOT MATCHED BY TARGET THEN INSERT
        (id, code, name)
        VALUES (source.id, source.code, source.name)
    WHEN NOT MATCHED BY SOURCE THEN DELETE;
END;
$function$;
SELECT public.data_source_used_derive();

-- legal_form
DROP VIEW public.legal_form_used;
ALTER TABLE public.legal_form_used_row DROP CONSTRAINT legal_form_used_row_pkey;
ALTER TABLE public.legal_form_used_row ALTER COLUMN id DROP NOT NULL;
ALTER TABLE public.legal_form_used_row RENAME TO legal_form_used;
ALTER TABLE public.legal_form_used ADD COLUMN code text;
ALTER TABLE public.legal_form_used ADD COLUMN name text;
CREATE UNIQUE INDEX legal_form_used_key ON public.legal_form_used (code);
COMMENT ON TABLE public.legal_form_used IS NULL;
DELETE FROM public.legal_form_used WHERE true; -- every row: refilled by the original derive below
CREATE OR REPLACE FUNCTION public.legal_form_used_derive()
 RETURNS void
 LANGUAGE plpgsql
AS $function$
BEGIN
    RAISE DEBUG 'Running legal_form_used_derive()';
    MERGE INTO public.legal_form_used AS target
    USING public.legal_form_used_def AS source
    ON target.code = source.code
    WHEN MATCHED AND (
        target.id IS DISTINCT FROM source.id
        OR target.name IS DISTINCT FROM source.name
    ) THEN UPDATE SET
        id = source.id,
        name = source.name
    WHEN NOT MATCHED BY TARGET THEN INSERT
        (id, code, name)
        VALUES (source.id, source.code, source.name)
    WHEN NOT MATCHED BY SOURCE THEN DELETE;
END;
$function$;
SELECT public.legal_form_used_derive();

-- country
DROP VIEW public.country_used;
ALTER TABLE public.country_used_row DROP CONSTRAINT country_used_row_pkey;
ALTER TABLE public.country_used_row ALTER COLUMN id DROP NOT NULL;
ALTER TABLE public.country_used_row RENAME TO country_used;
ALTER TABLE public.country_used ADD COLUMN iso_2 text;
ALTER TABLE public.country_used ADD COLUMN name text;
CREATE UNIQUE INDEX country_used_key ON public.country_used (iso_2);
COMMENT ON TABLE public.country_used IS NULL;
DELETE FROM public.country_used WHERE true; -- every row: refilled by the original derive below
CREATE OR REPLACE FUNCTION public.country_used_derive()
 RETURNS void
 LANGUAGE plpgsql
AS $function$
BEGIN
    RAISE DEBUG 'Running country_used_derive()';
    MERGE INTO public.country_used AS target
    USING public.country_used_def AS source
    ON target.iso_2 = source.iso_2
    WHEN MATCHED AND (
        target.id IS DISTINCT FROM source.id
        OR target.name IS DISTINCT FROM source.name
    ) THEN UPDATE SET
        id = source.id,
        name = source.name
    WHEN NOT MATCHED BY TARGET THEN INSERT
        (id, iso_2, name)
        VALUES (source.id, source.iso_2, source.name)
    WHEN NOT MATCHED BY SOURCE THEN DELETE;
END;
$function$;
SELECT public.country_used_derive();

-- sector
DROP VIEW public.sector_used;
ALTER TABLE public.sector_used_row DROP CONSTRAINT sector_used_row_pkey;
ALTER TABLE public.sector_used_row ALTER COLUMN id DROP NOT NULL;
ALTER TABLE public.sector_used_row RENAME TO sector_used;
ALTER TABLE public.sector_used ADD COLUMN path ltree;
ALTER TABLE public.sector_used ADD COLUMN label character varying;
ALTER TABLE public.sector_used ADD COLUMN code character varying;
ALTER TABLE public.sector_used ADD COLUMN name text;
CREATE UNIQUE INDEX sector_used_key ON public.sector_used (path);
COMMENT ON TABLE public.sector_used IS NULL;
DELETE FROM public.sector_used WHERE true; -- every row: refilled by the original derive below
CREATE OR REPLACE FUNCTION public.sector_used_derive()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    RAISE DEBUG 'Running sector_used_derive()';
    MERGE INTO public.sector_used AS target
    USING public.sector_used_def AS source
    ON target.path = source.path
    WHEN MATCHED AND (
        target.id IS DISTINCT FROM source.id
        OR target.label IS DISTINCT FROM source.label
        OR target.code IS DISTINCT FROM source.code
        OR target.name IS DISTINCT FROM source.name
    ) THEN UPDATE SET
        id = source.id,
        label = source.label,
        code = source.code,
        name = source.name
    WHEN NOT MATCHED BY TARGET THEN INSERT
        (id, path, label, code, name)
        VALUES (source.id, source.path, source.label, source.code, source.name)
    WHEN NOT MATCHED BY SOURCE THEN DELETE;
END;
$function$;
SELECT public.sector_used_derive();

-- region
DROP VIEW public.region_used;
ALTER TABLE public.region_used_row DROP CONSTRAINT region_used_row_pkey;
ALTER TABLE public.region_used_row ALTER COLUMN id DROP NOT NULL;
ALTER TABLE public.region_used_row RENAME TO region_used;
ALTER TABLE public.region_used ADD COLUMN path ltree;
ALTER TABLE public.region_used ADD COLUMN level integer;
ALTER TABLE public.region_used ADD COLUMN label character varying;
ALTER TABLE public.region_used ADD COLUMN code character varying;
ALTER TABLE public.region_used ADD COLUMN name text;
CREATE UNIQUE INDEX region_used_key ON public.region_used (path);
COMMENT ON TABLE public.region_used IS NULL;
DELETE FROM public.region_used WHERE true; -- every row: refilled by the original derive below
CREATE OR REPLACE FUNCTION public.region_used_derive()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    RAISE DEBUG 'Running region_used_derive()';
    MERGE INTO public.region_used AS target
    USING public.region_used_def AS source
    ON target.path = source.path
    WHEN MATCHED AND (
        target.id IS DISTINCT FROM source.id
        OR target.level IS DISTINCT FROM source.level
        OR target.label IS DISTINCT FROM source.label
        OR target.code IS DISTINCT FROM source.code
        OR target.name IS DISTINCT FROM source.name
    ) THEN UPDATE SET
        id = source.id,
        level = source.level,
        label = source.label,
        code = source.code,
        name = source.name
    WHEN NOT MATCHED BY TARGET THEN INSERT
        (id, path, level, label, code, name)
        VALUES (source.id, source.path, source.level, source.label,
                source.code, source.name)
    WHEN NOT MATCHED BY SOURCE THEN DELETE;
END;
$function$;
SELECT public.region_used_derive();

-- activity_category
DROP VIEW public.activity_category_used;
ALTER TABLE public.activity_category_used_row DROP CONSTRAINT activity_category_used_row_pkey;
ALTER TABLE public.activity_category_used_row ALTER COLUMN id DROP NOT NULL;
ALTER TABLE public.activity_category_used_row RENAME TO activity_category_used;
ALTER TABLE public.activity_category_used ADD COLUMN standard_code character varying(16);
ALTER TABLE public.activity_category_used ADD COLUMN path ltree;
ALTER TABLE public.activity_category_used ADD COLUMN parent_path ltree;
ALTER TABLE public.activity_category_used ADD COLUMN code character varying;
ALTER TABLE public.activity_category_used ADD COLUMN label character varying;
ALTER TABLE public.activity_category_used ADD COLUMN name character varying(512);
ALTER TABLE public.activity_category_used ADD COLUMN description text;
CREATE UNIQUE INDEX activity_category_used_key ON public.activity_category_used (path);
COMMENT ON TABLE public.activity_category_used IS NULL;
DELETE FROM public.activity_category_used WHERE true; -- every row: refilled by the original derive below
CREATE OR REPLACE FUNCTION public.activity_category_used_derive()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
    RAISE DEBUG 'Running activity_category_used_derive()';
    MERGE INTO public.activity_category_used AS target
    USING public.activity_category_used_def AS source
    ON target.path = source.path
    WHEN MATCHED AND (
        target.standard_code IS DISTINCT FROM source.standard_code
        OR target.id IS DISTINCT FROM source.id
        OR target.parent_path IS DISTINCT FROM source.parent_path
        OR target.code IS DISTINCT FROM source.code
        OR target.label IS DISTINCT FROM source.label
        OR target.name IS DISTINCT FROM source.name
        OR target.description IS DISTINCT FROM source.description
    ) THEN UPDATE SET
        standard_code = source.standard_code,
        id = source.id,
        parent_path = source.parent_path,
        code = source.code,
        label = source.label,
        name = source.name,
        description = source.description
    WHEN NOT MATCHED BY TARGET THEN INSERT
        (standard_code, id, path, parent_path, code, label, name, description)
        VALUES (source.standard_code, source.id, source.path, source.parent_path,
                source.code, source.label, source.name, source.description)
    WHEN NOT MATCHED BY SOURCE THEN DELETE;
END;
$function$;
SELECT public.activity_category_used_derive();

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
    -- not its name or centre. A changed name is set in region_used here.
    CASE TG_OP
        WHEN 'INSERT' THEN v_source := 'SELECT * FROM new_rows';
        WHEN 'DELETE' THEN v_source := 'SELECT * FROM old_rows';
        WHEN 'UPDATE' THEN
            v_source := 'SELECT o.* FROM old_rows AS o JOIN new_rows AS n ON n.id = o.id'
                     || ' WHERE n.path OPERATOR(public.<>) o.path';
            -- A renamed region's name in region_used, in place: only the renamed rows.
            UPDATE public.region_used AS ru
               SET name = n.name
              FROM new_rows AS n
             WHERE ru.id = n.id
               AND ru.name IS DISTINCT FROM n.name;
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
