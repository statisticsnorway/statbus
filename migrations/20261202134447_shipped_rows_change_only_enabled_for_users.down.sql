BEGIN;

DROP TRIGGER shipped_import_definition_part_guard ON public.import_mapping;
DROP TRIGGER shipped_import_definition_part_guard ON public.import_source_column;
DROP TRIGGER shipped_import_definition_part_guard ON public.import_definition_step;

DROP TRIGGER shipped_row_guard ON public.import_definition;
DROP TRIGGER shipped_row_guard ON public.data_source;
DROP TRIGGER shipped_row_guard ON public.tag;
DROP TRIGGER shipped_row_guard ON public.person_role;
DROP TRIGGER shipped_row_guard ON public.power_group_type;
DROP TRIGGER shipped_row_guard ON public.legal_reorg_type;
DROP TRIGGER shipped_row_guard ON public.legal_rel_type;
DROP TRIGGER shipped_row_guard ON public.foreign_participation;
DROP TRIGGER shipped_row_guard ON public.country;
DROP TRIGGER shipped_row_guard ON public.region_version;
DROP TRIGGER shipped_row_guard ON public.unit_size;
DROP TRIGGER shipped_row_guard ON public.status;
DROP TRIGGER shipped_row_guard ON public.legal_form;
DROP TRIGGER shipped_row_guard ON public.sector;
DROP TRIGGER shipped_row_guard ON public.activity_category;

DROP FUNCTION admin.shipped_import_definition_part_guard();
DROP FUNCTION admin.shipped_row_guard();

END;
