```sql
                                                                                                                                                                                                                                                                                         Table "public.external_ident_type"
      Column      |           Type           | Collation | Nullable |             Default             | Storage  | Compression | Stats target |                                                                                                                                                                                                                             Description                                                                                                                                                                                                                              
------------------+--------------------------+-----------+----------+---------------------------------+----------+-------------+--------------+----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
 id               | integer                  |           | not null | generated always as identity    | plain    |             |              | 
 code             | character varying(128)   |           | not null |                                 | extended |             |              | 
 name             | character varying(50)    |           |          |                                 | extended |             |              | 
 shape            | external_ident_shape     |           | not null | 'regular'::external_ident_shape | plain    |             |              | 
 labels           | ltree                    |           |          |                                 | extended |             |              | 
 description      | text                     |           |          |                                 | extended |             |              | 
 priority         | integer                  |           |          |                                 | plain    |             |              | 
 enabled          | boolean                  |           | not null | true                            | plain    |             |              | 
 value_expression | text                     |           |          |                                 | extended |             |              | The rule every value of this type must pass: a PostgreSQL regular expression (the ~ operator), stored as written. NULL: any value is accepted. The admin page writes simple forms such as ^[0-9]{9}$ (digits exactly 9) and ^[0-9]{5,9}$ (digits 5 to 9) and shows anything else as a custom expression. Decided by public.external_ident_value_error. Regular types only for now. Set through public.external_ident_type_rule_apply when stored values may fail it.
 rule_message     | text                     |           |          |                                 | extended |             |              | The error shown for a value that fails value_expression. NULL: generated from the code and the expression, see public.external_ident_value_error.
 rule_since       | timestamp with time zone |           |          |                                 | plain    |             |              | When value_expression or check_function last changed, set by admin.external_ident_type_rule_guard.
 check_function   | text                     |           |          |                                 | extended |             |              | The check function every value of this type must also pass, after value_expression: the schema-qualified name of a function (value text) RETURNS public.ident_check_result, listed by public.ident_check_function. Stored by name, so a dropped function gives a clear error naming it. NULL: no check function runs.
Indexes:
    "external_ident_type_pkey" PRIMARY KEY, btree (id)
    "external_ident_type_code_key" UNIQUE CONSTRAINT, btree (code)
    "external_ident_type_enabled_priority_key" UNIQUE, btree (priority) WHERE enabled
Check constraints:
    "external_ident_type_code_is_csv_column_name" CHECK (code::text ~ '^[a-z0-9_]+$'::text)
    "external_ident_type_rule_regular_only" CHECK (value_expression IS NULL AND check_function IS NULL OR shape = 'regular'::external_ident_shape)
    "external_ident_type_rule_since_with_rule" CHECK ((value_expression IS NULL AND check_function IS NULL) = (rule_since IS NULL))
    "shape_labels_consistency" CHECK (shape = 'regular'::external_ident_shape AND labels IS NULL OR shape = 'hierarchical'::external_ident_shape AND labels IS NOT NULL)
Referenced by:
    TABLE "external_ident_exemption" CONSTRAINT "external_ident_exemption_type_id_fkey" FOREIGN KEY (type_id) REFERENCES external_ident_type(id) ON DELETE CASCADE
    TABLE "external_ident" CONSTRAINT "external_ident_type_id_fkey" FOREIGN KEY (type_id) REFERENCES external_ident_type(id) ON DELETE RESTRICT
Policies:
    POLICY "external_ident_type_admin_user_manage"
      TO admin_user
      USING (true)
      WITH CHECK (true)
    POLICY "external_ident_type_authenticated_read" FOR SELECT
      TO authenticated
      USING (true)
    POLICY "external_ident_type_regular_user_read" FOR SELECT
      TO regular_user
      USING (true)
Not-null constraints:
    "external_ident_type_id_not_null" NOT NULL "id"
    "external_ident_type_code_not_null" NOT NULL "code"
    "external_ident_type_shape_not_null" NOT NULL "shape"
    "external_ident_type_enabled_not_null" NOT NULL "enabled"
Triggers:
    external_ident_type_lifecycle_callbacks_after_delete AFTER DELETE ON external_ident_type FOR EACH STATEMENT EXECUTE FUNCTION lifecycle_callbacks.cleanup_and_generate()
    external_ident_type_lifecycle_callbacks_after_insert AFTER INSERT ON external_ident_type FOR EACH STATEMENT EXECUTE FUNCTION lifecycle_callbacks.cleanup_and_generate()
    external_ident_type_lifecycle_callbacks_after_update AFTER UPDATE ON external_ident_type FOR EACH STATEMENT EXECUTE FUNCTION lifecycle_callbacks.cleanup_and_generate()
    external_ident_type_rule_guard BEFORE INSERT OR UPDATE OF value_expression, rule_message, check_function ON external_ident_type FOR EACH ROW EXECUTE FUNCTION admin.external_ident_type_rule_guard()
    trigger_prevent_external_ident_type_id_update BEFORE UPDATE OF id ON external_ident_type FOR EACH ROW EXECUTE FUNCTION admin.prevent_id_update()
Access method: heap

```

**Comment:** Defines the types of external identifiers used by source systems (e.g., tax_ident, stat_ident). Types can be regular (simple text) or hierarchical (ltree structure).
