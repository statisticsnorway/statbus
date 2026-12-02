```sql
                                                             Table "public.legal_form"
   Column   |           Type           | Collation | Nullable |           Default            | Storage  | Compression | Stats target | Description 
------------+--------------------------+-----------+----------+------------------------------+----------+-------------+--------------+-------------
 id         | integer                  |           | not null | generated always as identity | plain    |             |              | 
 code       | text                     |           | not null |                              | extended |             |              | 
 name       | text                     |           | not null |                              | extended |             |              | 
 enabled    | boolean                  |           | not null |                              | plain    |             |              | 
 custom     | boolean                  |           | not null |                              | plain    |             |              | 
 created_at | timestamp with time zone |           | not null | statement_timestamp()        | plain    |             |              | 
 updated_at | timestamp with time zone |           | not null | statement_timestamp()        | plain    |             |              | 
Indexes:
    "legal_form_pkey" PRIMARY KEY, btree (id)
    "ix_legal_form_code" UNIQUE, btree (code) WHERE enabled
    "ix_legal_form_enabled" btree (enabled)
    "ix_legal_form_enabled_code" UNIQUE, btree (enabled, code)
    "legal_form_code_custom_key" UNIQUE CONSTRAINT, btree (code, custom)
    "legal_form_code_enabled_custom_key" UNIQUE CONSTRAINT, btree (code, enabled, custom)
Referenced by:
    TABLE "legal_unit" CONSTRAINT "legal_unit_legal_form_id_fkey" FOREIGN KEY (legal_form_id) REFERENCES legal_form(id)
Policies:
    POLICY "legal_form_admin_user_manage"
      TO admin_user
      USING (true)
      WITH CHECK (true)
    POLICY "legal_form_authenticated_read" FOR SELECT
      TO authenticated
      USING (true)
    POLICY "legal_form_regular_user_read" FOR SELECT
      TO regular_user
      USING (true)
Not-null constraints:
    "legal_form_id_not_null" NOT NULL "id"
    "legal_form_code_not_null" NOT NULL "code"
    "legal_form_name_not_null" NOT NULL "name"
    "legal_form_enabled_not_null" NOT NULL "enabled"
    "legal_form_custom_not_null" NOT NULL "custom"
    "legal_form_created_at_not_null" NOT NULL "created_at"
    "legal_form_updated_at_not_null" NOT NULL "updated_at"
Triggers:
    shipped_row_guard BEFORE INSERT OR DELETE OR UPDATE ON legal_form FOR EACH ROW EXECUTE FUNCTION admin.shipped_row_guard()
    trigger_prevent_legal_form_id_update BEFORE UPDATE OF id ON legal_form FOR EACH ROW EXECUTE FUNCTION admin.prevent_id_update()
Access method: heap

```
